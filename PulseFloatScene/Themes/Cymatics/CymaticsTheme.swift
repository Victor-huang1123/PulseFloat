import Metal
import PulseFloatCore
import simd

/// 聲紋沙畫：數萬顆沙粒在振動的金屬板上排成克拉德尼圖形。大鼓從板子中央把沙子震得彈起來，再落回節線；
/// 小鼓在板面敲出由外往內的細紋，hi-hat 是沙粒的閃光；頻譜由中心（低）往外（高）點亮沙子，並決定圖形的疏密。
///
/// 每幀：振幅場 → 沙粒的物理（compute）→ 沙堆高度圖 → 板面 → 沙粒。沙粒的狀態留在 GPU，音樂停止後凍結。
@MainActor
final class CymaticsTheme: GPUTheme {
    /// MSL 的 `Grain`：兩個 float4。
    private static let grainStride = 32
    private static let heapFormat = MTLPixelFormat.rg16Float

    private let context: GPUContext
    private let uniformRing: GPURing
    private var settings = SceneSettings()
    private var colors = luminous(.aurora, saturation: 0.12, boost: 0.15, light: 0.74)
    private var beat = BeatField()
    private var motion = CymaticsMotion()
    private var drop = CymaticsDrop()

    private var sand: (any MTLBuffer)?
    /// 目前排在板上的是哪個板寬的圖形；板寬變了要重排。
    private var settledAspect: Float = 0
    private var field: (any MTLTexture)?
    private var heap: (any MTLTexture)?
    private var scratch: (any MTLTexture)?
    private var ticks: UInt32 = 0

    init(context: GPUContext) {
        self.context = context
        uniformRing = GPURing(device: context.device, label: "cymatics uniforms")
    }

    var isAtRest: Bool { beat.isAtRest && motion.isAtRest && drop.isAtRest }
    var ownsDrop: Bool { true }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        colors = luminous(settings.palette, saturation: 0.12, boost: 0.15, light: 0.74)
    }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        drop.update(beat: beat)
        motion.update(beat: beat, values: frame.values)
    }

    // MARK: - 繪製

    func encode(_ pass: GPUPass) {
        let stage = CymaticsStage(pass: pass, quality: settings.quality), source = CymaticsShaders.source
        let isNew = prepare(stage)
        guard let sand, let field, let heap, let uniforms = uniformRing.upload(uniforms(pass, stage)),
              // 兩個版本都在第一次繪製時備妥，爆點那一幀才不用等編譯。
              let calmPlate = context.renderPipeline(source, fragment: "cymatics_plate"),
              let stagedPlate = context.renderPipeline(source, fragment: "cymatics_plate_drop"),
              let calmGrains = context.renderPipeline(source, vertex: "cymatics_grain_vertex", fragment: "cymatics_grain_fragment", blend: .premultiplied),
              let stagedGrains = context.renderPipeline(source, vertex: "cymatics_grain_drop", fragment: "cymatics_grain_fragment", blend: .premultiplied) else {
            pass.encoder(label: "cymatics clear")?.endEncoding()
            return
        }
        let audio = beat.uniforms(pass, colors: colors, effects: settings.effects)
        pass.fullscreen(context.renderPipeline(source, fragment: "cymatics_field", format: .rgba16Float), to: field, label: "cymatics field") { encoder in
            encoder.setFragmentBuffer(uniforms, offset: 0, index: 0)
        }
        // 板子的比例變了：播放中的小變化交給模擬慢慢跟上；靜音時沒有模擬，直接重排。
        let drift = abs(settledAspect - stage.aspect)
        let afresh = isNew || drift > 0.02 || (motion.pending == 0 && drift > 0) || motion.pending > CymaticsMotion.longestCatchUp
        simulate(pass, sand: sand, field: field, uniforms: uniforms, afresh: afresh)
        if afresh { settledAspect = stage.aspect }
        motion.consume()
        pile(pass, stage: stage, sand: sand, heap: heap, field: field, uniforms: uniforms)

        pass.fullscreen(drop.isStaging ? stagedPlate : calmPlate, label: "cymatics plate") { encoder in
            encoder.setFragmentBuffer(uniforms, offset: 0, index: 0)
            encoder.setUniforms(audio, index: 1, vertex: false)
            encoder.setFragmentTexture(field, index: 0)
            encoder.setFragmentTexture(heap, index: 1)
        }
        guard let encoder = pass.encoder(clear: false, label: "cymatics grains") else { return }
        encoder.setRenderPipelineState(drop.isStaging ? stagedGrains : calmGrains)
        encoder.setVertexTexture(field, index: 1)
        encoder.setVertexBuffer(sand, offset: 0, index: 0)
        encoder.setVertexBuffer(uniforms, offset: 0, index: 1)
        encoder.setUniforms(audio, index: 2, fragment: false)
        encoder.setVertexTexture(heap, index: 0)
        encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: stage.grains)
        encoder.endEncoding()
    }

    /// 把累積的時間分成最多四步；太久沒畫就直接重排成目前的圖形。
    private func simulate(_ pass: GPUPass, sand: any MTLBuffer, field: any MTLTexture, uniforms: any MTLBuffer, afresh: Bool) {
        let count = CymaticsStage.capacity(settings.quality), pending = motion.pending
        guard afresh || pending > 0,
              let pipeline = context.computePipeline(CymaticsShaders.source, afresh ? "cymatics_settle" : "cymatics_step"),
              let encoder = pass.commandBuffer.makeComputeCommandEncoder() else { return }
        encoder.label = "cymatics sand"
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(sand, offset: 0, index: 0)
        encoder.setBuffer(uniforms, offset: 0, index: 1)
        encoder.setTexture(field, index: 0)
        let steps = afresh ? 1 : min(4, max(1, Int((pending / 0.02).rounded(.up))))
        var step = 0
        while step < steps {
            ticks &+= 1
            // x 秒數、y 亂數序號、z 衝擊只施加在第一步。
            encoder.setUniforms(SIMD4(min(0.034, pending / Float(steps)), Float(ticks % 65_536), step == 0 ? 1 : 0, 0), index: 2)
            encoder.dispatchThreads(MTLSize(width: count, height: 1, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: pipeline.threadExecutionWidth, height: 1, depth: 1))
            step += 1
        }
        encoder.endEncoding()
    }

    /// 沙粒累加成高度圖，再柔化並建立 mipmap（板面的沙光用最粗的幾級）。
    private func pile(_ pass: GPUPass, stage: CymaticsStage, sand: any MTLBuffer, heap: any MTLTexture, field: any MTLTexture, uniforms: any MTLBuffer) {
        let source = CymaticsShaders.source
        guard let scratch,
              let calm = context.renderPipeline(source, vertex: "cymatics_heap_vertex", fragment: "cymatics_heap_fragment", format: Self.heapFormat, blend: .additive),
              let staged = context.renderPipeline(source, vertex: "cymatics_heap_drop", fragment: "cymatics_heap_fragment", format: Self.heapFormat, blend: .additive),
              let blur = context.renderPipeline(source, fragment: "cymatics_heap_blur", format: Self.heapFormat),
              let encoder = pass.encoder(to: heap, label: "cymatics heap") else { return }
        // 一顆沙的大小固定；顆數少的時候每顆代表更多沙，沙堆的高度不變。
        let texels = Float(stage.heapWidth) / stage.aspect
        let size = max(2, 0.0085 * texels), weight = 0.32 * stage.aspect / Float(stage.grains) / (0.0085 * 0.0085)
        encoder.setRenderPipelineState(drop.isStaging ? staged : calm)
        encoder.setVertexTexture(field, index: 1)
        encoder.setVertexBuffer(sand, offset: 0, index: 0)
        encoder.setVertexBuffer(uniforms, offset: 0, index: 1)
        encoder.setUniforms(SIMD4(size, weight * pow(0.0085 * texels / size, 2), 0, 0), index: 2, fragment: false)
        encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: stage.grains)
        encoder.endEncoding()
        let step = SIMD2(1 / Float(stage.heapWidth), 1 / Float(stage.heapHeight))
        pass.fullscreen(blur, to: scratch, label: "cymatics heap x") { encoder in
            encoder.setFragmentTexture(heap, index: 0)
            encoder.setUniforms(SIMD2(step.x, 0), index: 0, vertex: false)
        }
        pass.fullscreen(blur, to: heap, label: "cymatics heap y") { encoder in
            encoder.setFragmentTexture(scratch, index: 0)
            encoder.setUniforms(SIMD2(0, step.y), index: 0, vertex: false)
        }
        guard let blit = pass.commandBuffer.makeBlitCommandEncoder() else { return }
        blit.generateMipmaps(for: heap)
        blit.endEncoding()
    }

    /// 尺寸或畫質改變時才重建；沙粒是新的（還沒有位置）時回傳 true。
    private func prepare(_ stage: CymaticsStage) -> Bool {
        if heap?.width != stage.heapWidth || heap?.height != stage.heapHeight {
            heap = context.texture(width: stage.heapWidth, height: stage.heapHeight, format: Self.heapFormat, mipmapped: true, label: "cymatics heap")
            scratch = context.texture(width: stage.heapWidth, height: stage.heapHeight, format: Self.heapFormat, label: "cymatics heap scratch")
            field = context.texture(width: stage.heapWidth / 2, height: max(8, stage.heapHeight / 2), label: "cymatics field")
        }
        let length = CymaticsStage.capacity(settings.quality) * Self.grainStride
        guard sand?.length != length else { return false }
        sand = context.device.makeBuffer(length: length, options: .storageModePrivate)
        sand?.label = "cymatics sand"
        return true
    }

    /// 與 MSL 的 `Cymatics` 逐欄相同。
    private func uniforms(_ pass: GPUPass, _ stage: CymaticsStage) -> [SIMD4<Float>] {
        var out: [SIMD4<Float>] = []
        out.reserveCapacity(27)
        out.append(SIMD4(stage.centre.x, stage.centre.y, stage.focal, stage.aspect))
        out.append(SIMD4(CymaticsStage.pitch.x, CymaticsStage.pitch.y, CymaticsStage.distance, CymaticsStage.thickness))
        out.append(SIMD4(Float(pass.width), Float(pass.height), pass.scale, stage.grain))
        append(motion.figure, to: &out)
        append(motion.previous, to: &out)
        out.append(SIMD4(motion.blend, motion.scatter, motion.drive, motion.phase))
        out.append(SIMD4(motion.life, settings.effects.amount, Float(stage.grains), motion.lean))
        var i = 0
        while i < motion.shocks.count {
            let shock = motion.shocks[i]
            out.append(shock.strength > 0 ? SIMD4(shock.reach, CymaticsMotion.reach(shock.age), shock.strength, shock.seed) : .zero)
            i += 1
        }
        i = 0
        while i + 3 < motion.bands.count {
            out.append(SIMD4(motion.bands[i], motion.bands[i + 1], motion.bands[i + 2], motion.bands[i + 3]))
            i += 4
        }
        out.append(drop.uniforms.0)
        out.append(drop.uniforms.1)
        return out
    }

    /// 第二、三個模態的比重隨低頻與高頻的比例改變，節線因此一直慢慢挪動。
    private func append(_ figure: CymaticsFigure, to out: inout [SIMD4<Float>]) {
        let (a, b, c) = figure.modes
        out.append(SIMD4(a, 0))
        out.append(SIMD4(b * SIMD3(1, 1, 1 + 0.16 * motion.lean), 0))
        out.append(SIMD4(c * SIMD3(1, 1, 1 - 0.22 * motion.lean), 0))
    }
}
