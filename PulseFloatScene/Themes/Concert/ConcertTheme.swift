import Metal
import PulseFloatCore
import simd

/// 演唱會：光束、雷射與手燈的舞台，大螢幕播放正在聽的封面（Metal）。
///
/// 每幀先把所有發光的東西（螢幕、光束、燈頭、火焰）加進一張 HDR 光貼圖，再由 `concert_stage_fragment`
/// 把布景、地板倒影與光暈合成到輸出；觀眾、氣柱與紙花最後疊上去，用同一張光貼圖打光。
@MainActor
final class ConcertTheme: GPUTheme {
    private let context: GPUContext
    private let bake: ConcertBake
    private let glow: GlowPass
    private let artwork: ArtworkTexture
    private let beamRing: GPURing, signalRing: GPURing
    private var settings = SceneSettings()
    private var colors = ConcertColors(.glacier)
    private var beat = BeatField()
    private(set) var motion = ConcertMotion()
    private(set) var desk = ConcertDesk()
    private var stage: ConcertStage?
    private var people: (any MTLBuffer)?, sticks: (any MTLBuffer)?
    private var warm = false

    init(context: GPUContext) {
        self.context = context
        bake = ConcertBake(context: context)
        glow = GlowPass(context: context)
        artwork = ArtworkTexture(context: context)
        beamRing = GPURing(device: context.device, label: "concert beams")
        signalRing = GPURing(device: context.device, label: "concert signal")
    }

    var isAtRest: Bool { beat.isAtRest && motion.isAtRest && artwork.isSettled }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        colors = ConcertColors(settings.palette)
    }

    func setArtwork(_ next: CenterArtwork?) { artwork.set(next) }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        motion.update(frame: frame, beat: beat)
        // 沒有音樂時直接換好：靜止的畫面只由尺寸、設定與封面決定。
        artwork.update(dt: dt, duration: motion.isAtRest ? 0 : 0.8)
    }

    func encode(_ pass: GPUPass) {
        // 太窄的視窗以寬度決定大小，上下多出來的部分是透明的。
        let width = Float(pass.width), height = Float(pass.height)
        let unit = max(0.01, min(height / ConcertStage.height, width / (ConcertStage.height * 1.7)))
        if stage.map({ abs($0.width - width / unit) > 0.01 }) ?? true { layOut(width: width / unit) }
        let quality = pass.isThumbnail || settings.quality == .low ? 0 : settings.quality == .medium ? 1 : 2
        let detail: Float = pass.isThumbnail ? 1 : quality == 0 ? 0.5 : quality == 1 ? 0.75 : 1
        let view = makeView(pass, unit: unit, quality: quality, detail: detail)
        let audio = beat.uniforms(pass, colors: (colors.lamps[0], colors.lamps[1], colors.lamps[2]), effects: settings.effects)
        desk.fill(motion: motion, beat: beat, colors: colors, amount: settings.effects.amount)
        bake.prepare(pass, view: view, detail: detail)
        guard let light = bake.light, let halo = bake.halo, let set = bake.set, let noise = bake.noise,
              let beams = beamRing.upload(desk.beams), let signal = signalRing.upload(motion.signal) else {
            pass.encoder()?.endEncoding()
            return
        }
        warmUp()
        drawLight(pass, to: light, view: view, audio: audio, beams: beams, signal: signal)
        pass.fullscreen(context.renderPipeline(ConcertShaders.source, fragment: "concert_halo_fragment", format: .rgba16Float), to: halo, label: "concert halo") {
            $0.setFragmentTexture(light, index: 0)
        }
        let soft = glow.blur(halo, commandBuffer: pass.commandBuffer, levels: quality == 0 ? 3 : 5, spread: 0.55) ?? halo
        guard let encoder = pass.encoder(label: "concert") else { return }
        defer { encoder.endEncoding() }
        encoder.setUniforms(view, index: 0)
        encoder.setUniforms(audio, index: 1)
        if let composite = context.renderPipeline(ConcertShaders.source, fragment: "concert_stage_fragment") {
            encoder.setRenderPipelineState(composite)
            encoder.setFragmentTexture(set, index: 0)
            encoder.setFragmentTexture(light, index: 1)
            encoder.setFragmentTexture(soft, index: 2)
            encoder.setFragmentTexture(noise, index: 3)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        encoder.setVertexTexture(soft, index: 0)
        if beat.drop.strength > 0, let jets = overlay("concert_jet_vertex", "concert_jet_fragment") {
            encoder.setRenderPipelineState(jets)
            encoder.setUniforms(Int32(0), index: 3, fragment: false)
            encoder.setFragmentTexture(noise, index: 0)
            encoder.setFragmentTexture(soft, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 8)
        }
        drawCrowd(encoder, quality: quality, thumbnail: pass.isThumbnail)
        if beat.drop.strength > 0 { drawPaper(encoder, quality: quality, thumbnail: pass.isThumbnail) }
    }

    /// 只在爆點才用到的 pipeline 也在第一次繪製就建立，大場面的那一幀才不會停頓。
    private func warmUp() {
        guard !warm else { return }
        warm = true
        _ = overlay("concert_jet_vertex", "concert_jet_fragment")
        _ = overlay("concert_paper_vertex", "concert_paper_fragment")
        _ = overlay("concert_streamer_vertex", "concert_paper_fragment")
        _ = lightPipeline("concert_jet_vertex", "concert_fire_fragment")
    }

    private func overlay(_ vertex: String, _ fragment: String) -> (any MTLRenderPipelineState)? {
        context.renderPipeline(ConcertShaders.source, vertex: vertex, fragment: fragment, blend: .premultiplied)
    }

    private func lightPipeline(_ vertex: String, _ fragment: String) -> (any MTLRenderPipelineState)? {
        context.renderPipeline(ConcertShaders.source, vertex: vertex, fragment: fragment, format: .rgba16Float, blend: .additive)
    }

    private func layOut(width: Float) {
        let made = ConcertStage(width: width)
        stage = made
        people = made.people.isEmpty ? nil : context.device.makeBuffer(bytes: made.people, length: made.people.count * MemoryLayout<ConcertStage.Person>.stride, options: .storageModeShared)
        sticks = made.sticks.isEmpty ? nil : context.device.makeBuffer(bytes: made.sticks, length: made.sticks.count * MemoryLayout<ConcertStage.Stick>.stride, options: .storageModeShared)
    }

    // MARK: - 每幀

    private func makeView(_ pass: GPUPass, unit: Float, quality: Int, detail: Float) -> ConcertView {
        let amount = settings.effects.amount, show = motion.show, tension = motion.tension
        let width = Float(pass.width) / unit, spare = max(0, Float(pass.height) / unit - ConcertStage.height) / 2
        func drift(_ x: Double, _ y: Double) -> SIMD2<Float> { SIMD2(Float(beat.angle(x * 2 * .pi) / (2 * .pi)), Float(beat.angle(y * 2 * .pi) / (2 * .pi))) }
        let slow = drift(0.012, 0.004), fast = drift(0.021, 0.009)
        let cell = max(1, (unit * detail * 0.7).rounded())
        let live = (0.86 + 0.14 * min(1, motion.punch)) * (1 - 0.94 * ConcertMotion.smooth(0.1, 0.75, motion.blackout))
        let zoom = 1.045 + 0.03 * beat.wave(0.21) * show + 0.05 * motion.punch * amount
        return ConcertView(
            frame: SIMD4(width, spare, unit, unit * detail),
            cam: SIMD4(width / 2, ConcertStage.horizon, ConcertStage.focal, ConcertStage.distance),
            mood: SIMD4(Float(quality), amount, tension, show),
            air: SIMD4(slow.x, slow.y, fast.x, fast.y),
            wall: SIMD4(0.3 + (live - 0.3) * show, artwork.progress, artwork.current == nil ? 0 : 1, artwork.previous == nil ? 0 : 1),
            drop: SIMD4(beat.drop.age, beat.drop.strength * (0.7 + 0.3 * min(1.2, amount)), beat.drop.seed, zoom),
            crowd: SIMD4(motion.sway * show, motion.swaySpeed / 7.5 * show, 0.25 * min(1.35, amount) * show, ConcertMotion.smooth(0.05, 0.9, tension)),
            cell: SIMD4(cell, motion.punch, -1.4 + 2.8 * Float(beat.angle(0.7) / (2 * .pi)), Float(beat.angle(0.35))),
            tone0: SIMD4(colors.lamps[0], 1), tone1: SIMD4(colors.lamps[1], 1), tone2: SIMD4(colors.lamps[2], 1), tone3: SIMD4(colors.lamps[3], 1),
            dark: SIMD4(colors.air, colors.neutral ? 1 : 0))
    }

    private func drawLight(_ pass: GPUPass, to light: any MTLTexture, view: ConcertView, audio: GPUAudio, beams: any MTLBuffer, signal: any MTLBuffer) {
        guard let encoder = pass.encoder(to: light, label: "concert light") else { return }
        defer { encoder.endEncoding() }
        encoder.setUniforms(view, index: 0)
        encoder.setUniforms(audio, index: 1)
        if let screens = lightPipeline("concert_screen_vertex", "concert_screen_fragment") {
            encoder.setRenderPipelineState(screens)
            encoder.setFragmentBuffer(signal, offset: 0, index: 2)
            encoder.setFragmentTexture(artwork.current ?? bake.noise, index: 0)
            encoder.setFragmentTexture(artwork.previous ?? bake.noise, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 4)
        }
        encoder.setFragmentTexture(bake.noise, index: 0)
        if beat.drop.strength > 0, let fire = lightPipeline("concert_jet_vertex", "concert_fire_fragment") {
            encoder.setRenderPipelineState(fire)
            encoder.setVertexTexture(bake.noise, index: 0)
            encoder.setUniforms(Int32(1), index: 3, fragment: false)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 8)
        }
        encoder.setVertexBuffer(beams, offset: 0, index: 2)
        if let beam = lightPipeline("concert_beam_vertex", "concert_beam_fragment") {
            encoder.setRenderPipelineState(beam)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: desk.beams.count)
        }
        if let lamp = lightPipeline("concert_lamp_vertex", "concert_lamp_fragment") {
            encoder.setRenderPipelineState(lamp)
            encoder.setUniforms(Int32(desk.beams.count), index: 3, fragment: false)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: desk.beams.count * 2)
        }
    }

    private func drawCrowd(_ encoder: any MTLRenderCommandEncoder, quality: Int, thumbnail: Bool) {
        if let people, let count = stage?.people.count, let silhouettes = bake.people, let pipeline = overlay("concert_person_vertex", "concert_person_fragment") {
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBuffer(people, offset: 0, index: 2)
            encoder.setFragmentTexture(silhouettes, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
        }
        if let sticks, let count = stage?.sticks.count, let pipeline = overlay("concert_stick_vertex", "concert_stick_fragment") {
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBuffer(sticks, offset: 0, index: 2)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: thumbnail ? min(70, count) : quality == 0 ? count / 2 : count)
        }
    }

    private func drawPaper(_ encoder: any MTLRenderCommandEncoder, quality: Int, thumbnail: Bool) {
        if let streamers = overlay("concert_streamer_vertex", "concert_paper_fragment") {
            encoder.setRenderPipelineState(streamers)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 72, instanceCount: thumbnail ? 4 : quality == 0 ? 8 : 16)
        }
        if let paper = overlay("concert_paper_vertex", "concert_paper_fragment") {
            encoder.setRenderPipelineState(paper)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: thumbnail ? 60 : quality == 0 ? 220 : quality == 1 ? 640 : 1200)
        }
    }
}
