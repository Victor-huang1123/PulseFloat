import Metal
import PulseFloatCore
import simd

/// 與 MSL 的 `TunnelUniforms` 逐位元相同；欄位說明見 `TunnelShaders`。
private struct TunnelUniforms: BitwiseCopyable {
    var shape, bend, look, depth, light, portal, deep, warp, form, stage: SIMD4<Float>
}

/// 時空隧道：頻譜歷史捲成隧道，大鼓是迎面衝來的光環（Metal）。
@MainActor
final class TunnelTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()
    private var motion = TunnelMotion()
    private var drop = TunnelDrop()
    private var spectral: Float = 0
    private var colors = Palette(.aurora).simd
    private var portal = SIMD3<Float>(repeating: 1)
    private var deep = SIMD3<Float>(repeating: 0)
    private let cellRing: GPURing
    private let streakRing: GPURing
    private let glow: GlowPass
    private var emission: (any MTLTexture)?

    init(context: GPUContext) {
        self.context = context
        cellRing = GPURing(device: context.device, label: "tunnel cells")
        streakRing = GPURing(device: context.device, label: "tunnel streaks")
        glow = GlowPass(context: context)
    }

    var isAtRest: Bool { beat.isAtRest && motion.isAtRest && drop.hush == 0 }
    var ownsDrop: Bool { true }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        colors = luminous(settings.palette, saturation: 0.62, boost: 0.35, light: 0.78)
        portal = lifted((colors.1 + colors.2) * 0.5, 0.34)
        let shade = (colors.0 + colors.1) * 0.5
        deep = shade * shade * 0.25 + SIMD3(0.006, 0.008, 0.016)
        // 沒有色相的配色只留一點點色散。
        spectral = settings.palette == .mono || settings.palette == .graphite || settings.palette == .lab ? 0.15 : 0.78
        if settings.quality == .low { emission = nil }
    }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        drop.update(beat: beat)
        motion.warp = drop.warp
        motion.hush = drop.hush
        motion.update(values: frame.values, beat: beat, amount: settings.effects.amount)
    }

    func encode(_ pass: GPUPass) {
        let audio = beat.uniforms(pass, colors: colors, effects: settings.effects)
        let uniforms = makeUniforms(pass)
        guard let cells = cellRing.upload(motion.cells) else { return }
        let glowing = settings.quality != .low && !pass.isThumbnail
        let bloom = glowing ? emissionTexture(pass) : nil

        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = pass.target
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].storeAction = .store
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        if let bloom {
            descriptor.colorAttachments[1].texture = bloom
            descriptor.colorAttachments[1].loadAction = .clear
            descriptor.colorAttachments[1].storeAction = .store
            descriptor.colorAttachments[1].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        }
        guard let encoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = "tunnel"
        let extra: [MTLPixelFormat] = bloom == nil ? [] : [.rgba16Float]
        // 躍遷的畫面本來就有快門的模糊：一個取樣就夠，變形的截面才不會超出 GPU 預算。
        let fine = settings.quality == .high && drop.warp < 0.25
        let plain = bloom == nil ? "tunnel_low" : (fine ? "tunnel_high" : "tunnel_medium")
        let walls = drop.isStaged ? plain + "_warp" : plain
        if drop.isActive, settings.quality == .high, bloom != nil {
            // 減速時會換回雙取樣：先備好，也讓 `PipelineSurvey` 記得到這一支。
            _ = context.renderPipeline(TunnelShaders.source, fragment: "tunnel_high_warp", extraFormats: extra)
        }
        if let pipeline = context.renderPipeline(TunnelShaders.source, fragment: walls, extraFormats: extra) {
            encoder.setRenderPipelineState(pipeline)
            encoder.setUniforms(uniforms, index: 0)
            encoder.setUniforms(audio, index: 1)
            encoder.setFragmentBuffer(cells, offset: 0, index: 2)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        if motion.streaksAlive, !pass.isThumbnail, let streaks = streakRing.upload(motion.streaks),
           let pipeline = context.renderPipeline(TunnelShaders.source, vertex: "streak_vertex",
                                                 fragment: bloom == nil ? "streak_flat" : "streak_fragment",
                                                 extraFormats: extra, blend: .premultiplied) {
            encoder.setRenderPipelineState(pipeline)
            encoder.setUniforms(uniforms, index: 0)
            encoder.setUniforms(audio, index: 1)
            encoder.setVertexBuffer(streaks, offset: 0, index: 2)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: motion.streaks.count)
        }
        encoder.endEncoding()

        if let bloom, let halo = glow.blur(bloom, commandBuffer: pass.commandBuffer, levels: 5, spread: 0.55) {
            glow.composite(halo, over: pass.target, commandBuffer: pass.commandBuffer, intensity: 0.42, haze: 0.95, edge: 20, scale: pass.scale)
        }
    }

    private func makeUniforms(_ pass: GPUPass) -> TunnelUniforms {
        let aspect = min(5, max(0.6, Float(pass.width) / Float(max(1, pass.height))))
        // 視窗上緣的視角斜率：略小於 1，視窗邊緣看到的是離鏡頭一點距離的牆。
        let slope: Float = 0.84 * drop.stretch
        let flash = beat.kick * beat.kick * settings.effects.amount
        let look = motion.gaze()
        return TunnelUniforms(
            shape: SIMD4(aspect * 0.98, 1, 0.58, 0),
            bend: motion.bend(),
            look: SIMD4(look.x, look.y, motion.punch, TunnelMotion.rowLength),
            depth: SIMD4(motion.phase, TunnelMotion.exit, TunnelMotion.relief, motion.presence),
            light: SIMD4(min(1.4, flash), min(1.3, flash), 2 * slope / Float(max(1, pass.height)), 26),
            portal: SIMD4(portal, motion.rowSeed), deep: SIMD4(deep, 1),
            warp: SIMD4(drop.warp, drop.tension, drop.morph, Float(motion.travel.truncatingRemainder(dividingBy: 128))), form: drop.form,
            stage: SIMD4(drop.front, motion.blur, drop.flash * min(1.2, settings.effects.amount), spectral))
    }

    private func emissionTexture(_ pass: GPUPass) -> (any MTLTexture)? {
        if emission?.width != pass.width || emission?.height != pass.height {
            emission = context.texture(width: pass.width, height: pass.height, label: "tunnel emission")
        }
        return emission
    }
}
