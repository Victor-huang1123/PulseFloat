import Metal
import PulseFloatCore

/// 與 MSL 的 `FluidUniforms` 逐位元相同；欄位說明見 `FluidShaders`。
struct FluidUniforms: BitwiseCopyable {
    var grid, space, bands, flow, light: SIMD4<Float>
    var color0, color1, color2: SIMD4<Float>
    var count: SIMD4<Float>
    /// 張力與爆點（見 `FluidDrop`）；平常全是 0，模擬走原本的 kernel。
    var isStaged: Bool { stage.x > 0 || stage.y > 0 || jet0.w > 0 }
    var stage = SIMD4<Float>(), orbit = SIMD4<Float>(), vortexInk = SIMD4<Float>(), jet0 = SIMD4<Float>(), jet1 = SIMD4<Float>(), jetInk0 = SIMD4<Float>(), jetInk1 = SIMD4<Float>()
}

/// 模擬的格子尺寸：速度格是正方形格子，染料比較細。只由像素尺寸與畫質決定。
struct FluidGrid: Equatable {
    let velocityWidth, velocityHeight, dyeWidth, dyeHeight: Int
    /// 壓力的紅黑掃描次數（一次＝紅＋黑）。
    let sweeps: Int

    init(width: Int, height: Int, quality: RenderQuality) {
        let aspect = Float(max(1, width)) / Float(max(1, height))
        let shape = min(8, max(0.25, aspect))
        let rows: Float, dyeRows: Float
        switch quality {
        case .low: rows = 96; dyeRows = 256; sweeps = 9
        case .medium: rows = 136; dyeRows = 400; sweeps = 12
        case .high: rows = 184; dyeRows = 560; sweeps = 16
        }
        // 極寬的視窗降低列數，總格數才有上限；縮圖不需要比像素更細的格子。
        let limit = min(1, (3.2 / shape).squareRoot())
        velocityHeight = max(24, Int(min(rows, Float(max(1, height))) * limit))
        velocityWidth = max(24, Int((Float(velocityHeight) * shape).rounded()))
        // 小視窗的染料比像素還細，拉長的細絲才不會糊掉。尺寸取 8 的倍數：拖曳縮放時不用每個像素都重建。
        dyeHeight = max(24, Int(min(dyeRows, Float(max(1, height)) * 1.6) * limit) / 8 * 8)
        dyeWidth = max(24, Int((Float(dyeHeight) * shape / 8).rounded()) * 8)
    }

    /// 畫面寬高比（x 座標的範圍）。
    var aspect: Float { Float(velocityWidth) / Float(velocityHeight) }
}

/// GPU 上的 2D 不可壓縮流體：速度、壓力、染料的貼圖與每一步的 compute 指令。
/// 只在主執行緒編碼；貼圖在尺寸或畫質改變時才重建，並把舊內容搬過去。
@MainActor
final class FluidSimulation {
    private let context: GPUContext
    private(set) var grid: FluidGrid?
    private var velocity: [any MTLTexture] = []
    private var dye: [any MTLTexture] = []
    private var drape: (any MTLTexture)?
    private var settled: (any MTLTexture)?
    private var rayTexture: (any MTLTexture)?
    private var rayColumns: (any MTLBuffer)?
    private var pressure: (any MTLBuffer)?
    private var rhs: (any MTLBuffer)?
    private var drapeIsStale = true

    init(context: GPUContext) { self.context = context }

    /// 目前的速度（畫面高／秒）。
    var velocityTexture: (any MTLTexture)? { velocity.first }
    /// 光簾貼圖；`rays(from:)` 之後有效。
    var rays: (any MTLTexture)? { rayTexture }

    /// 準備好 next 尺寸的貼圖。keepsContent 時把正在播放的模擬搬到新格子；失敗回傳 false。
    func prepare(_ next: FluidGrid, encoder: any MTLComputeCommandEncoder, keepsContent: Bool) -> Bool {
        if grid == next { return true }
        // 大場面的 kernel 先編譯好，張力升起的那一幀才不會停頓。
        _ = pipeline("fluid_forces_staged")
        _ = pipeline("fluid_advect_dye_staged")
        let oldVelocity = velocity.first, oldDye = dye.first
        let usage: MTLTextureUsage = [.shaderRead, .shaderWrite]
        func make(_ width: Int, _ height: Int, _ format: MTLPixelFormat, _ label: String) -> (any MTLTexture)? {
            context.texture(width: width, height: height, format: format, usage: usage, label: "fluid " + label)
        }
        let cells = next.velocityWidth * next.velocityHeight * MemoryLayout<Float>.stride
        guard let v0 = make(next.velocityWidth, next.velocityHeight, .rg16Float, "velocity"),
              let v1 = make(next.velocityWidth, next.velocityHeight, .rg16Float, "velocity"),
              let d0 = make(next.dyeWidth, next.dyeHeight, .rgba16Float, "dye"),
              let d1 = make(next.dyeWidth, next.dyeHeight, .rgba16Float, "dye"),
              let still = make(next.dyeWidth, next.dyeHeight, .rgba16Float, "drape"),
              let mixed = make(next.dyeWidth, next.dyeHeight, .rgba16Float, "settled"),
              let light = make(next.dyeWidth, min(192, max(8, next.dyeHeight / 3)), .rgba16Float, "rays"),
              let columns = context.device.makeBuffer(length: light.width * light.height * MemoryLayout<SIMD2<Float>>.stride, options: .storageModePrivate),
              let p = context.device.makeBuffer(length: cells, options: .storageModePrivate),
              let r = context.device.makeBuffer(length: cells, options: .storageModePrivate) else { return false }
        velocity = [v0, v1]
        dye = [d0, d1]
        drape = still
        settled = mixed
        rayTexture = light
        rayColumns = columns
        pressure = p
        rhs = r
        grid = next
        drapeIsStale = true
        clear(encoder, p)
        if keepsContent, let oldVelocity, let oldDye {
            resample(encoder, from: oldVelocity, to: v0)
            resample(encoder, from: oldDye, to: d0)
        }
        return true
    }

    /// 靜態極光；只在格子重建後算一次。calm 是靜止時的光帶。
    private func drapeTexture(_ encoder: any MTLComputeCommandEncoder, uniforms: FluidUniforms, calm: [SIMD4<Float>]) -> (any MTLTexture)? {
        guard let drape else { return nil }
        if drapeIsStale {
            run(encoder, "fluid_drape", width: drape.width, height: drape.height) { encoder in
                encoder.setTexture(drape, index: 0)
                encoder.setUniforms(uniforms, index: 0)
                calm.withUnsafeBytes { raw in
                    if let base = raw.baseAddress { encoder.setBytes(base, length: raw.count, index: 2) }
                }
            }
            drapeIsStale = false
        }
        return drape
    }

    /// 從靜止甦醒：靜態極光就是第一份染料，水是靜止的。
    func seed(_ encoder: any MTLComputeCommandEncoder, uniforms: FluidUniforms, calm: [SIMD4<Float>]) {
        guard let still = drapeTexture(encoder, uniforms: uniforms, calm: calm), let first = dye.first, let flow = velocity.first, let pressure else { return }
        resample(encoder, from: still, to: first)
        run(encoder, "fluid_still", width: flow.width, height: flow.height) { $0.setTexture(flow, index: 1) }
        clear(encoder, pressure)
    }

    /// 前進一步（uniforms.space.y 秒）。forcing 是光帶與墨柱的緩衝區，plumeOffset 是這一步的墨柱（bytes）。
    func step(_ encoder: any MTLComputeCommandEncoder, uniforms: FluidUniforms, forcing: any MTLBuffer, plumeOffset: Int) {
        guard let grid, velocity.count == 2, dye.count == 2, let pressure, let rhs else { return }
        let width = grid.velocityWidth, height = grid.velocityHeight
        encoder.setUniforms(uniforms, index: 0)
        run(encoder, "fluid_advect_velocity", width: width, height: height) {
            $0.setTexture(self.velocity[0], index: 0)
            $0.setTexture(self.velocity[1], index: 1)
        }
        run(encoder, uniforms.isStaged ? "fluid_forces_staged" : "fluid_forces", width: width, height: height) {
            $0.setTexture(self.velocity[1], index: 0)
            $0.setTexture(self.velocity[0], index: 1)
            $0.setTexture(self.dye[0], index: 2)
            $0.setBuffer(forcing, offset: 0, index: 2)
            $0.setBuffer(forcing, offset: plumeOffset, index: 3)
        }
        run(encoder, "fluid_divergence", width: width, height: height) {
            $0.setTexture(self.velocity[0], index: 0)
            $0.setBuffer(rhs, offset: 0, index: 1)
        }
        if let pipeline = pipeline("fluid_pressure") {
            encoder.setComputePipelineState(pipeline)
            encoder.setBuffer(pressure, offset: 0, index: 1)
            encoder.setBuffer(rhs, offset: 0, index: 2)
            var sweep = 0
            while sweep < grid.sweeps * 2 {
                encoder.setUniforms(UInt32(sweep & 1), index: 3)
                Self.dispatch(encoder, pipeline, width: (width + 1) / 2, height: height)
                sweep += 1
            }
        }
        run(encoder, "fluid_project", width: width, height: height) {
            $0.setTexture(self.velocity[0], index: 0)
            $0.setTexture(self.velocity[1], index: 1)
            $0.setBuffer(pressure, offset: 0, index: 1)
        }
        velocity.swapAt(0, 1)
        run(encoder, uniforms.isStaged ? "fluid_advect_dye_staged" : "fluid_advect_dye", width: grid.dyeWidth, height: grid.dyeHeight) {
            $0.setTexture(self.dye[0], index: 0)
            $0.setTexture(self.dye[1], index: 1)
            $0.setTexture(self.velocity[0], index: 2)
            $0.setBuffer(forcing, offset: 0, index: 2)
            $0.setBuffer(forcing, offset: plumeOffset, index: 3)
        }
        dye.swapAt(0, 1)
    }

    /// 這一幀要顯示的染料：live 為 0 是靜態極光、1 是模擬，中間是兩者的混合。
    func visibleDye(_ encoder: any MTLComputeCommandEncoder, uniforms: FluidUniforms, calm: [SIMD4<Float>]) -> (any MTLTexture)? {
        let live = uniforms.space.w
        if live >= 1 { return dye.first }
        guard let still = drapeTexture(encoder, uniforms: uniforms, calm: calm), live > 0, let moving = dye.first, let settled else { return drape }
        run(encoder, "fluid_settle", width: settled.width, height: settled.height) {
            $0.setTexture(moving, index: 0)
            $0.setTexture(still, index: 1)
            $0.setTexture(settled, index: 2)
            $0.setUniforms(uniforms, index: 0)
        }
        return settled
    }

    /// 由簾幕光源往上累積光簾；每一欄一個執行緒。
    func rays(_ encoder: any MTLComputeCommandEncoder, from dye: any MTLTexture, uniforms: FluidUniforms) {
        guard let rayTexture else { return }
        run(encoder, "fluid_rays", width: rayTexture.width, height: 1) {
            $0.setTexture(dye, index: 0)
            $0.setTexture(rayTexture, index: 1)
            $0.setBuffer(self.rayColumns, offset: 0, index: 1)
            $0.setUniforms(uniforms, index: 0)
        }
    }

    // MARK: - 指令

    private func resample(_ encoder: any MTLComputeCommandEncoder, from source: any MTLTexture, to target: any MTLTexture) {
        run(encoder, "fluid_resample", width: target.width, height: target.height) {
            $0.setTexture(source, index: 0)
            $0.setTexture(target, index: 1)
        }
    }

    private func clear(_ encoder: any MTLComputeCommandEncoder, _ buffer: any MTLBuffer) {
        run(encoder, "fluid_clear", width: buffer.length / MemoryLayout<Float>.stride, height: 1) { $0.setBuffer(buffer, offset: 0, index: 1) }
    }

    private func run(_ encoder: any MTLComputeCommandEncoder, _ name: String, width: Int, height: Int,
                     configure: (any MTLComputeCommandEncoder) -> Void) {
        guard let pipeline = pipeline(name) else { return }
        encoder.setComputePipelineState(pipeline)
        configure(encoder)
        Self.dispatch(encoder, pipeline, width: width, height: height)
    }

    private func pipeline(_ name: String) -> (any MTLComputePipelineState)? {
        context.computePipeline(FluidShaders.source, name)
    }

    private static func dispatch(_ encoder: any MTLComputeCommandEncoder, _ pipeline: any MTLComputePipelineState, width: Int, height: Int) {
        let group = pipeline.threadExecutionWidth
        let rows = height > 1 ? min(8, max(1, pipeline.maxTotalThreadsPerThreadgroup / group)) : 1
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: group, height: rows, depth: 1))
    }
}
