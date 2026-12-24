import Metal
import PulseFloatCore
import simd

/// 水舞：照真實彈道飛的音樂噴泉（Metal）。
///
/// 每幀先把空中的水（光柱、水柱、水滴、爆點的水幕）以加法畫進 HDR 貼圖，模糊一份當水霧，
/// 最後一個全畫面的 pass 畫水池、把同一張貼圖鏡射成倒影，再疊上水與霧。
@MainActor
final class FountainTheme: GPUTheme {
    private let context: GPUContext
    private let glow: GlowPass
    private let historyRing: GPURing
    private let jetRing: GPURing
    private var settings = SceneSettings()
    private var beat = BeatField()
    private(set) var motion = FountainMotion()
    private var stage = FountainStage(.glacier)
    private var water: (any MTLTexture)?, half: (any MTLTexture)?
    private var warm = false

    init(context: GPUContext) {
        self.context = context
        glow = GlowPass(context: context)
        historyRing = GPURing(device: context.device, label: "fountain history")
        jetRing = GPURing(device: context.device, label: "fountain jets")
    }

    var isAtRest: Bool { beat.isAtRest && motion.isAtRest }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        stage = FountainStage(settings.palette)
    }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        motion.update(frame: frame, beat: beat, amount: settings.effects.amount)
    }

    func encode(_ pass: GPUPass) {
        let quality = pass.isThumbnail ? 0 : settings.quality == .low ? 0 : settings.quality == .medium ? 1 : 2
        let view = makeView(pass, quality: quality)
        stage.light(motion, beat: beat, radius: view.basin.x, amount: min(1.3, settings.effects.amount))
        prepareTextures(pass, quality: quality)
        guard let water, let half, let history = historyRing.upload(motion.history), let jets = jetRing.upload(stage.jets) else {
            pass.encoder()?.endEncoding()
            return
        }
        warmUp()
        drawWater(pass, to: water, history: history, jets: jets, view: view, quality: quality)
        pass.fullscreen(context.renderPipeline(FountainShaders.source, fragment: "fountain_half_fragment", format: .rgba16Float), to: half, label: "fountain half") {
            $0.setFragmentTexture(water, index: 0)
        }
        let mist = glow.blur(half, commandBuffer: pass.commandBuffer, levels: quality == 0 ? 3 : 5, spread: 0.55) ?? half
        pass.fullscreen(context.renderPipeline(FountainShaders.source, fragment: "fountain_scene_fragment"), label: "fountain") {
            $0.setUniforms(view, index: 0, vertex: false)
            $0.setFragmentBuffer(jets, offset: 0, index: 1)
            $0.setFragmentTexture(water, index: 0)
            $0.setFragmentTexture(mist, index: 1)
        }
    }

    // MARK: - 每幀

    private func makeView(_ pass: GPUPass, quality: Int) -> FountainView {
        // 比例接近方形的視窗以寬度決定大小，上下多出來的部分是透明的。
        let width = Float(pass.width), height = Float(pass.height)
        let unit = max(0.01, min(height / FountainStage.height, width / (FountainStage.height * 1.7)))
        let drop = beat.drop, angle = beat.angle(0.11), amount = settings.effects.amount
        func pack(_ shot: FountainMotion.Shot) -> SIMD4<Float> { SIMD4(shot.x, shot.age, shot.strength, shot.dry ? -1 : shot.seed) }
        return FountainView(
            frame: SIMD4(width / unit, height / unit, (height / unit - FountainStage.height) / 2, unit),
            basin: SIMD4(width / unit * 0.472, 14, 133.5, 4.6),
            time: SIMD4(motion.clock, motion.lag, FountainMotion.step, Float(motion.head)),
            mood: SIMD4(Float(quality), amount, motion.air, motion.tension),
            flow: SIMD4(FountainMotion.gravity, FountainMotion.topSpeed, motion.sway, motion.boil),
            drop: SIMD4(drop.age, FountainMotion.dropClock(drop.age), drop.strength, drop.seed),
            drift: SIMD4(Float(cos(angle)), Float(sin(angle)), beat.kick, beat.snap),
            tone0: SIMD4(stage.tones[0], stage.neutral ? 1 : 0), tone1: SIMD4(stage.tones[1], 1), tone2: SIMD4(stage.tones[2], 1),
            cannon0: pack(motion.cannons[0]), cannon1: pack(motion.cannons[1]), cannon2: pack(motion.cannons[2]),
            cannon3: pack(motion.cannons[3]), cannon4: pack(motion.cannons[4]), cannon5: pack(motion.cannons[5]),
            arc0: pack(motion.arcs[0]), arc1: pack(motion.arcs[1]), arc2: pack(motion.arcs[2]), arc3: pack(motion.arcs[3]), arc4: pack(motion.arcs[4]))
    }

    private func prepareTextures(_ pass: GPUPass, quality: Int) {
        let divide = quality == 0 && !pass.isThumbnail ? 2 : 1
        let width = max(1, pass.width / divide), height = max(1, pass.height / divide)
        guard water?.width != width || water?.height != height else { return }
        water = context.texture(width: width, height: height, label: "fountain water")
        half = context.texture(width: max(1, pass.width / 2), height: max(1, pass.height / 2), label: "fountain half")
    }

    private func pipeline(_ vertex: String, _ fragment: String) -> (any MTLRenderPipelineState)? {
        context.renderPipeline(FountainShaders.source, vertex: vertex, fragment: fragment, format: .rgba16Float, blend: .additive)
    }

    /// 只在打擊與爆點才用到的 pipeline 也在第一次繪製就建立，大場面的那一幀才不會停頓。
    private func warmUp() {
        guard !warm else { return }
        warm = true
        _ = pipeline("fountain_cannon_vertex", "fountain_water_fragment")
        _ = pipeline("fountain_arc_vertex", "fountain_water_fragment")
        _ = pipeline("fountain_jet_vertex", "fountain_water_fragment")
        _ = pipeline("fountain_drop_vertex", "fountain_dot_fragment")
        _ = pipeline("fountain_spray_vertex", "fountain_dot_fragment")
        _ = pipeline("fountain_burst_vertex", "fountain_dot_fragment")
        _ = pipeline("fullscreen_vertex", "fountain_curtain_fragment")
    }

    private func drawWater(_ pass: GPUPass, to texture: any MTLTexture, history: any MTLBuffer, jets: any MTLBuffer, view: FountainView, quality: Int) {
        guard let encoder = pass.encoder(to: texture, label: "fountain water") else { return }
        defer { encoder.endEncoding() }
        encoder.setUniforms(view, index: 0)
        encoder.setVertexBuffer(jets, offset: 0, index: 1)
        encoder.setVertexBuffer(history, offset: 0, index: 2)
        encoder.setFragmentBuffer(jets, offset: 0, index: 1)
        func draw(_ vertex: String, _ fragment: String, vertices: Int, instances: Int) {
            guard instances > 0, let state = pipeline(vertex, fragment) else { return }
            encoder.setRenderPipelineState(state)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: vertices, instanceCount: instances)
        }
        let count = FountainMotion.jetCount
        draw("fountain_beam_vertex", "fountain_beam_fragment", vertices: 4, instances: count)
        if beat.drop.strength > 0 {
            draw("fullscreen_vertex", "fountain_curtain_fragment", vertices: 3, instances: 1)
        }
        // 前面 410 顆是張力的水泡與水冠的水珠，其餘是水幕撕開的水滴。
        let torn = beat.drop.strength == 0 ? 0 : pass.isThumbnail ? 120 : quality == 0 ? 400 : quality == 1 ? 1400 : 3600
        if torn > 0 || motion.tension > 0 {
            draw("fountain_burst_vertex", "fountain_dot_fragment", vertices: 4, instances: 410 + torn)
        }
        guard !motion.isAtRest else { return }
        // 一股水切成幾段、每支水柱分成幾股。
        let detail = SIMD2<Int32>(quality == 0 ? 24 : quality == 1 ? 40 : 52, pass.isThumbnail ? 2 : quality == 0 ? 3 : quality == 1 ? 5 : 6)
        encoder.setUniforms(detail, index: 3, fragment: false)
        let strip = Int(detail.x + 1) * 2
        // 後排先畫：前 48 支是後排，後 48 支是前排。
        draw("fountain_jet_vertex", "fountain_water_fragment", vertices: strip, instances: count * 2 * Int(detail.y))
        let drops = pass.isThumbnail ? 3 : quality == 0 ? 10 : quality == 1 ? 28 : 54
        draw("fountain_drop_vertex", "fountain_dot_fragment", vertices: 4, instances: count * drops)
        if motion.arcs.contains(where: { $0.strength > 0 }) {
            draw("fountain_arc_vertex", "fountain_water_fragment", vertices: strip, instances: motion.arcs.count * 10)
        }
        if motion.cannons.contains(where: { $0.strength > 0 }) {
            draw("fountain_cannon_vertex", "fountain_water_fragment", vertices: strip, instances: motion.cannons.count * 17)
        }
        if !pass.isThumbnail {
            var spray = Int32(quality == 0 ? 24 : quality == 1 ? 70 : 160)
            encoder.setVertexBytes(&spray, length: 4, index: 3)
            draw("fountain_spray_vertex", "fountain_dot_fragment", vertices: 4, instances: (motion.cannons.count + motion.arcs.count) * Int(spray))
        }
    }
}
