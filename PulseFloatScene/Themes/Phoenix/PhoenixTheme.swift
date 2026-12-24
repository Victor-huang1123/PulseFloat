import Foundation
import Metal
import PulseFloatCore
import simd

/// 鳳凰：由約 390 根發光羽毛組成，翼展就是頻譜，大鼓是一次振翅，爆點是浴火重生（Metal）。
@MainActor
final class PhoenixTheme: GPUTheme {
    /// 與 MSL 的 `PhoenixFrame` 逐位元相同；欄位說明在 `PhoenixShaders`。
    private struct Uniforms: BitwiseCopyable {
        var view, deep, body, bright, hot, gold, drop, head, state: SIMD4<Float>
    }

    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()
    private var motion = PhoenixMotion()
    private var plumage = PhoenixPlumage()
    private var tones = PhoenixTones(.glacier)

    private let featherRing: GPURing
    private let ridgeRing: GPURing
    private let glowPass: GlowPass
    private var scene: (any MTLTexture)?
    private var emission: (any MTLTexture)?

    /// 羽軸 18 段，每段兩個頂點。
    private static let stripCount = 38
    /// 視窗比這個比例窄時，以寬度為準縮放整隻鳥。
    private static let aspect: Float = 2.6

    init(context: GPUContext) {
        self.context = context
        featherRing = GPURing(device: context.device, label: "phoenix feathers")
        ridgeRing = GPURing(device: context.device, label: "phoenix ridge")
        glowPass = GlowPass(context: context)
    }

    var isAtRest: Bool { beat.isAtRest && motion.isSettled }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        tones = PhoenixTones(settings.palette)
    }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        motion.update(beat: beat, values: frame.values, amount: settings.effects.amount)
    }

    func encode(_ pass: GPUPass) {
        plumage.build(motion, beat)
        prepare(pass)
        guard let scene, let emission, let feathers = featherRing.upload(plumage.feathers), let ridge = ridgeRing.upload(plumage.ridge),
              let encoder = pass.encoder(to: scene, label: "phoenix") else {
            pass.encoder(label: "phoenix")?.endEncoding()
            return
        }
        let uniforms = makeUniforms(pass, scene)
        encoder.setUniforms(uniforms, index: 0)
        if motion.live > 0, let pipeline = pipeline("phoenix_curtain_vertex", "phoenix_curtain", scene) {
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBuffer(ridge, offset: 0, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: PhoenixPlumage.ridgeCount * 2)
        }
        encoder.setVertexBuffer(feathers, offset: 0, index: 1)
        if let pipeline = pipeline("phoenix_feather_vertex", "phoenix_feather", scene) {
            encoder.setRenderPipelineState(pipeline)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: Self.stripCount, instanceCount: plumage.liveCount)
        }
        if let pipeline = pipeline("phoenix_head_vertex", "phoenix_head", scene) {
            encoder.setRenderPipelineState(pipeline)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        if beat.drop.strength > 0, beat.drop.age < 1.5, let pipeline = pipeline("fullscreen_vertex", "phoenix_blaze", scene) {
            encoder.setRenderPipelineState(pipeline)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        if motion.live > 0 || beat.drop.strength > 0 { drawEmbers(encoder, pass: pass, scene: scene) }
        encoder.endEncoding()

        pass.fullscreen(context.renderPipeline(PhoenixShaders.source, fragment: "phoenix_emit", format: emission.pixelFormat), to: emission, label: "phoenix emit") {
            $0.setUniforms(uniforms, index: 0, vertex: false)
            $0.setFragmentTexture(scene, index: 0)
        }
        let levels = pass.isThumbnail ? 3 : (settings.quality == .high ? 5 : 4)
        let glow = glowPass.blur(emission, commandBuffer: pass.commandBuffer, levels: levels, spread: 0.55) ?? emission
        pass.fullscreen(context.renderPipeline(PhoenixShaders.source, fragment: "phoenix_compose", format: pass.target.pixelFormat), label: "phoenix compose") {
            $0.setUniforms(SIMD4(Float(pass.width), Float(pass.height), pass.scale, beat.drop.strength > 0 ? PhoenixRebirth.margin(beat.drop.age) : 13), index: 0, vertex: false)
            $0.setFragmentTexture(scene, index: 0)
            $0.setFragmentTexture(glow, index: 1)
        }
    }

    private func pipeline(_ vertex: String, _ fragment: String, _ target: any MTLTexture) -> (any MTLRenderPipelineState)? {
        context.renderPipeline(PhoenixShaders.source, vertex: vertex, fragment: fragment, format: target.pixelFormat, blend: .premultiplied)
    }

    private func drawEmbers(_ encoder: any MTLRenderCommandEncoder, pass: GPUPass, scene: any MTLTexture) {
        guard !pass.isThumbnail, let pipeline = pipeline("phoenix_ember_vertex", "phoenix_ember", scene) else { return }
        let counts: (kick: Int, snap: Int, idle: Int, drop: Int) = switch settings.quality {
        case .low: (24, 6, 16, 90)
        case .medium: (44, 10, 34, 160)
        case .high: (70, 14, 56, 260)
        }
        encoder.setRenderPipelineState(pipeline)
        encoder.setUniforms(beat.uniforms(pass, colors: (tones.bright, tones.body, tones.deep), effects: settings.effects), index: 2, fragment: false)
        // 兩翼第一根飛羽的位置：低 16 位元是左翼、高 16 位元是右翼。
        let first = (plumage.giantCount + PhoenixLayout.firstFlight) | (plumage.giantCount + PhoenixLayout.firstRight) << 16
        encoder.setUniforms(SIMD4<Int32>(Int32(counts.kick), Int32(counts.snap), Int32(counts.idle), Int32(first)), index: 3, fragment: false)
        let count = (counts.kick + counts.snap) * 6 + counts.idle + (beat.drop.strength > 0 ? counts.drop : 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
    }

    private func prepare(_ pass: GPUPass) {
        // 羽枝比像素還細：高畫質在平常的視窗大小以 1.5 倍繪製再縮回來；低畫質少畫一些像素。
        let pixels = pass.width * pass.height
        let ratio: Double = pass.isThumbnail ? 1 : (settings.quality == .low ? 0.8 : (settings.quality == .high && pixels <= 700_000 ? 1.5 : 1))
        let width = max(1, Int(Double(pass.width) * ratio)), height = max(1, Int(Double(pass.height) * ratio))
        guard scene?.width != width || scene?.height != height || emission?.width != max(1, pass.width / 2) || emission?.height != max(1, pass.height / 2) else { return }
        scene = context.texture(width: width, height: height, label: "phoenix scene")
        emission = context.texture(width: max(1, pass.width / 2), height: max(1, pass.height / 2), label: "phoenix emission")
    }

    private func makeUniforms(_ pass: GPUPass, _ scene: any MTLTexture) -> Uniforms {
        let width = Float(scene.width), height = Float(scene.height), drop = beat.drop
        let isDropping = drop.strength > 0
        let detail: Float = pass.isThumbnail || settings.quality == .low ? 0 : (settings.quality == .medium ? 1 : 2)
        return Uniforms(
            view: SIMD4(width, height, max(1, min(height, width / Self.aspect)), pass.scale * width / Float(max(1, pass.width))),
            deep: SIMD4(tones.deep, Float(motion.flow)),
            body: SIMD4(tones.body, motion.live),
            bright: SIMD4(tones.bright, detail),
            hot: SIMD4(tones.hot, settings.effects.amount),
            gold: SIMD4(tones.gold, tones.isNeutral ? 1 : 0),
            drop: SIMD4(isDropping ? drop.age : 10, drop.strength, motion.gather, drop.seed),
            head: plumage.head,
            state: SIMD4(plumage.headHeat, isDropping ? PhoenixRebirth.front(drop.age) : -1, beat.snap, motion.loudness))
    }
}
