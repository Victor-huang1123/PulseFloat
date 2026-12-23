import Metal
import PulseFloatCore
import simd

/// 封面粒子：正在播放的封面化成數萬顆光塵。大鼓像石頭落水一樣從中心推出一圈波前，左右兩側的粒子被音樂吹成
/// 絲流（由中線往外是低頻到高頻），換歌時整張封面捲成漩渦再排成新的封面；沒有封面時排成一張黑膠唱片。
///
/// 每幀一次 compute 算出所有粒子的位置（純函數，沒有模擬狀態），再畫兩次：半解析度的光暈來源與全解析度的粒子。
@MainActor
final class CoverTheme: GPUTheme {
    /// 與 MSL 的 `CoverUniforms` 逐位元相同；欄位說明見 `CoverShaders`。
    private struct Uniforms: BitwiseCopyable {
        var frame, audio, pose, clock, change, counts, history, kind: SIMD4<Float>
        var cropA, cropB: SIMD4<Float>
        var tintA0, tintA1, tintA2, tintB0, tintB1, tintB2: SIMD4<Float>
        var drop: SIMD4<Float>
    }

    /// 粒子的 GPU 結構大小（五個 float4）。
    private static let particleStride = 80

    private let context: GPUContext
    private let glow: GlowPass
    private let historyRing: GPURing
    private var particles: (any MTLBuffer)?
    private var glowSource: (any MTLTexture)?
    /// 沒有圖的來源也要綁一張貼圖。
    private let blank: (any MTLTexture)?

    private var settings = SceneSettings()
    private var palette = Palette(.aurora).simd
    private var beat = BeatField()
    private var motion = CoverMotion()
    private var change = CoverChange()
    private var drop = CoverDrop()
    /// 換圖時的舊圖；平常與 `next` 相同。
    private var current = CoverSource.record
    private var next = CoverSource.record
    /// 漩渦正要落定時又來一張：排隊，落定後馬上接著換。外層 nil 表示沒有在等。
    private var waiting: CenterArtwork??
    private var hasStarted = false

    init(context: GPUContext) {
        self.context = context
        glow = GlowPass(context: context)
        historyRing = GPURing(device: context.device, label: "cover history")
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 1, height: 1, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = context.uploadStorageMode
        blank = context.device.makeTexture(descriptor: descriptor)
        var clear: UInt32 = 0
        blank?.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &clear, bytesPerRow: 4)
    }

    var isAtRest: Bool { beat.isAtRest && beat.activity == 0 && motion.isAtRest && drop.isAtRest && change.isSettled && waiting == nil }

    /// 張力或爆點正在演。
    private var isStaging: Bool { beat.drop.strength > 0 || !drop.isAtRest }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        palette = Palette(settings.palette).simd
    }

    var ownsSongChange: Bool { true }

    func setArtwork(_ artwork: CenterArtwork?) {
        guard hasStarted else {
            // 還沒畫過任何一幀：直接就位，進場由宿主的轉場負責。
            current = CoverSource.make(artwork, context: context)
            next = current
            return
        }
        if change.isSettled {
            next = CoverSource.make(artwork, context: context)
            change.start()
        } else if change.canRetarget {
            next = CoverSource.make(artwork, context: context)
        } else {
            waiting = .some(artwork)
        }
    }

    func update(frame: SpectrumFrame, dt: Double) {
        hasStarted = true
        beat.update(frame: frame, dt: dt)
        motion.update(beat: beat, values: frame.values, amount: settings.effects.amount)
        drop.update(beat: beat)
        guard change.advance(beat.dt, hurried: waiting != nil) else { return }
        current = next
        if let artwork = waiting {
            waiting = nil
            next = CoverSource.make(artwork, context: context)
            change.start()
        }
    }

    // MARK: - 繪製

    func encode(_ pass: GPUPass) {
        let layout = Layout(pass: pass, quality: settings.quality)
        guard prepare(pass, count: layout.total),
              let particles, let glowSource, let blank,
              // 兩個版本都在第一次繪製時備妥，爆點那一幀才不用等編譯。
              let calm = context.computePipeline(CoverShaders.source, "cover_particles"),
              let staged = context.computePipeline(CoverShaders.source, "cover_particles_drop"),
              let sprite = context.renderPipeline(CoverShaders.source, vertex: "cover_vertex", fragment: "cover_fragment", blend: .premultiplied),
              let ember = context.renderPipeline(CoverShaders.source, vertex: "cover_vertex", fragment: "cover_glow_fragment", format: .rgba16Float,
                                                 blend: .premultiplied),
              let history = historyRing.upload(motion.history),
              let encoder = pass.commandBuffer.makeComputeCommandEncoder() else {
            pass.encoder(label: "cover clear")?.endEncoding()
            return
        }
        let uniforms = makeUniforms(layout), audio = beat.uniforms(pass, colors: palette, effects: settings.effects)
        encoder.label = "cover particles"
        let simulate = isStaging ? staged : calm
        encoder.setComputePipelineState(simulate)
        encoder.setBuffer(particles, offset: 0, index: 0)
        encoder.setUniforms(uniforms, index: 1)
        encoder.setUniforms(audio, index: 2)
        encoder.setBuffer(history, offset: 0, index: 3)
        encoder.setTexture(current.texture ?? blank, index: 0)
        encoder.setTexture(next.texture ?? blank, index: 1)
        encoder.dispatchThreads(MTLSize(width: layout.total, height: 1, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: simulate.threadExecutionWidth, height: 1, depth: 1))
        encoder.endEncoding()

        draw(pass, ember, to: glowSource, clear: true, underlay: false, layout: layout, particles: particles)
        let blurred = glow.blur(glowSource, commandBuffer: pass.commandBuffer, levels: settings.quality == .low ? 4 : 5, spread: 0.6)
        if let blurred {
            let calm = context.renderPipeline(CoverShaders.source, fragment: "cover_shade", blend: .premultiplied)
            let staged = context.renderPipeline(CoverShaders.source, fragment: "cover_shade_drop", blend: .premultiplied)
            pass.fullscreen(isStaging ? staged : calm, clear: true, label: "cover shade") { encoder in
                encoder.setFragmentTexture(blurred, index: 0)
                encoder.setUniforms(uniforms, index: 1, vertex: false)
                encoder.setUniforms(audio, index: 2, vertex: false)
            }
        }
        draw(pass, sprite, to: pass.target, clear: blurred == nil, underlay: true, layout: layout, particles: particles)
        if let blurred {
            let calm = context.renderPipeline(CoverShaders.source, fragment: "cover_bloom", blend: .premultiplied)
            let staged = context.renderPipeline(CoverShaders.source, fragment: "cover_bloom_drop", blend: .premultiplied)
            pass.fullscreen(isStaging ? staged : calm, clear: false, label: "cover bloom") { encoder in
                encoder.setFragmentTexture(blurred, index: 0)
                encoder.setUniforms(uniforms, index: 1, vertex: false)
                encoder.setUniforms(audio, index: 2, vertex: false)
            }
        }
    }

    /// 絲流先畫（在後面），封面蓋在上面；每一組都先畫底色再畫粒子（光暈來源不需要底色）。
    private func draw(_ pass: GPUPass, _ pipeline: any MTLRenderPipelineState, to texture: any MTLTexture, clear: Bool, underlay: Bool,
                      layout: Layout, particles: any MTLBuffer) {
        guard let encoder = pass.encoder(to: texture, clear: clear, label: "cover sprites") else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(particles, offset: 0, index: 0)
        // 粒子座標是輸出像素；半解析度的目標只要換算比例。
        let ratio = Float(texture.width) / Float(pass.width)
        func batch(_ first: Int, _ count: Int, under: Bool) {
            encoder.setUniforms(SIMD4(Float(pass.width), Float(pass.height), ratio, under ? 1 : 0), index: 1, fragment: false)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count, baseInstance: first)
        }
        if underlay { batch(layout.faceCount, layout.flowCount, under: true) }
        batch(layout.faceCount, layout.flowCount, under: false)
        if underlay { batch(0, layout.faceCount, under: true) }
        batch(0, layout.faceCount, under: false)
        encoder.endEncoding()
    }

    /// 尺寸或數量改變時才重建緩衝區與貼圖。
    private func prepare(_ pass: GPUPass, count: Int) -> Bool {
        let length = count * Self.particleStride
        if (particles?.length ?? 0) < length {
            particles = context.device.makeBuffer(length: length, options: .storageModePrivate)
            particles?.label = "cover particles"
        }
        let width = max(1, pass.width / 2), height = max(1, pass.height / 2)
        if glowSource?.width != width || glowSource?.height != height {
            glowSource = context.texture(width: width, height: height, label: "cover glow")
        }
        return particles != nil && glowSource != nil
    }

    private func makeUniforms(_ layout: Layout) -> Uniforms {
        let amount = settings.effects.amount, time = Float(beat.time), activity = beat.activity
        // 快門：用上一瞬間的位置拉出動態模糊；完全靜止時為 0，圓點就是圓點。
        let shutter = 0.013 * activity, changeShutter: Float = change.isSettled ? 0 : 0.011
        return Uniforms(
            frame: SIMD4(layout.half, layout.reach, layout.dot, amount),
            audio: SIMD4(motion.bass, motion.mid, motion.treble, activity),
            pose: SIMD4(motion.cone, activity * 0.21 * sin(time * 0.43), activity * 0.10 * sin(time * 0.31 + 1.1),
                        activity * (0.10 + 0.30 * motion.bass * (0.6 + 0.4 * amount))),
            clock: SIMD4(time, motion.flowPhase, motion.spin, shutter),
            change: SIMD4(change.elapsed, changeShutter, CoverChange.duration, change.isSettled ? 1 : 0),
            counts: SIMD4(Float(layout.columns), Float(layout.threads), Float(layout.beads), Float(CoverMotion.columns)),
            history: SIMD4(Float(motion.head), motion.offset, CoverMotion.columnStep, CoverMotion.travel),
            kind: SIMD4(current.kind.rawValue, next.kind.rawValue, mip(current, layout), mip(next, layout)),
            cropA: current.crop, cropB: next.crop,
            tintA0: tint(current, 0), tintA1: tint(current, 1), tintA2: tint(current, 2),
            tintB0: tint(next, 0), tintB1: tint(next, 1), tintB2: tint(next, 2),
            drop: drop.uniform)
    }

    /// 一顆粒子大約涵蓋幾個貼圖像素，就取那一級 mipmap。
    private func mip(_ source: CoverSource, _ layout: Layout) -> Float {
        guard let texture = source.texture else { return 0 }
        return max(0, log2(Float(texture.width) * source.crop.z / Float(layout.columns)))
    }

    private func tint(_ source: CoverSource, _ index: Int) -> SIMD4<Float> {
        let colors = source.tints.count == 3 ? source.tints : [palette.0, palette.1, palette.2]
        return SIMD4(colors[index], 1)
    }

    /// 粒子的數量與尺寸，由視窗大小與畫質決定。
    private struct Layout {
        /// 封面每邊幾顆；總數 = columns²。
        let columns: Int
        /// 每側幾條絲線、每條幾顆。
        let threads: Int
        let beads: Int
        /// 封面半邊長（px）。
        let half: Float
        /// 視窗半寬（以封面半邊長為 1）。
        let reach: Float
        /// 粒子基本半徑（px）。
        let dot: Float
        var faceCount: Int { columns * columns }
        var flowCount: Int { threads * beads * 2 }
        var total: Int { faceCount + flowCount }

        @MainActor
        init(pass: GPUPass, quality: RenderQuality) {
            let width = Float(pass.width), height = Float(pass.height)
            let room = max(1, 0.41 * min(height, width))
            let spacing: Float, limit: Int, density: Float
            switch quality {
            case .low: (spacing, limit, density) = (2, 90, 0.5)
            case .medium: (spacing, limit, density) = (1.5, 150, 0.8)
            case .high: (spacing, limit, density) = (1, 200, 1)
            }
            // 間距取整數像素、顆數取偶數：靜止時每顆都對齊像素格，不會出現摩爾紋。縮圖裡至少要有三十幾顆才認得出封面。
            var pitch = max(1, min(max(2, (spacing * pass.scale).rounded()), (2 * room / 34).rounded(.down)))
            pitch = max(pitch, (2 * room / Float(limit)).rounded(.up))
            columns = max(4, Int(room / pitch) * 2)
            half = Float(columns) * pitch / 2
            reach = max(1.05, width / 2 / half)
            dot = pitch * 0.59
            threads = max(24, min(110, Int(half / pass.scale * 1.15 * density)))
            beads = max(26, min(96, Int((reach - 1) * half / pass.scale / 2.3)))
        }
    }
}
