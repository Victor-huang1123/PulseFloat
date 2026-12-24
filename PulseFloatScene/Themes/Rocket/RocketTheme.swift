import Metal
import PulseFloatCore
import simd

/// 火箭發射：夜裡的發射場，海岸線上一整排光柱是頻譜，爆點是一趟點火、入軌、返航的飛行（Metal）。
///
/// 每幀：有體積的霧（半解析度）→ HDR 場景（夜空、網格、火焰與燈）→ 光暈 → 合成水面倒影與調色。
@MainActor
final class RocketTheme: GPUTheme {
    /// 與 MSL 的 `RocketView` 逐位元相同；欄位說明見 `RocketShaders`。
    private struct View: BitwiseCopyable {
        var frame, camera, anchor, mood, film, fire, blast, steam, flow: SIMD4<Float>
        var ring0, ring1, ring2, deck, key, keyTone, tone0, tone1, tone2, night, grade: SIMD4<Float>
    }

    private let context: GPUContext
    private let targets: RocketTargets?
    private let bloom: GlowPass
    private let sparkRing: GPURing
    private var settings = SceneSettings()
    private var tones = (SIMD3<Float>(repeating: 1), SIMD3<Float>(repeating: 1), SIMD3<Float>(repeating: 1))
    private var night = SIMD3<Float>(repeating: 0.01)
    private var saturation: Float = 1
    private var beat = BeatField()
    private(set) var motion = RocketMotion()
    private var rig = RocketRig()
    private var sparks: [RocketSpark] = []
    private var rows = [SIMD4<Float>](repeating: .zero, count: RocketMotion.beamCount / 4)

    init(context: GPUContext) {
        self.context = context
        targets = RocketTargets(context: context)
        bloom = GlowPass(context: context)
        sparkRing = GPURing(device: context.device, label: "rocket sparks")
        sparks.reserveCapacity(256)
    }

    var isAtRest: Bool { beat.isAtRest && motion.isSettled }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        let raw = luminous(settings.palette, saturation: 0.6, boost: 0.35, light: 0.9)
        tones = (raw.0 * raw.0, raw.1 * raw.1, raw.2 * raw.2)
        // 黑白膠片：配色越中性，火焰的顏色也跟著收。
        saturation = settings.palette == .mono ? 0 : settings.palette == .graphite ? 0.30 : settings.palette == .lab ? 0.62 : 1
        let tint = simd_mix(tones.0, tones.1, SIMD3(repeating: 0.4)), cool = SIMD3<Float>(0.16, 0.34, 0.95)
        night = simd_mix(cool, tint / max(1e-3, tint.max()), SIMD3(repeating: 0.45)) * 0.017
    }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        motion.update(frame: frame, beat: beat)
    }

    // MARK: - 繪製

    func encode(_ pass: GPUPass) {
        let small = pass.isThumbnail, quality: RenderQuality = small ? .low : settings.quality
        guard let targets, targets.prepare(pass, quality: quality) else {
            pass.encoder(label: "rocket clear")?.endEncoding()
            return
        }
        let unit = max(0.01, min(Float(pass.height) / 10, Float(pass.width) / 15)), width = Float(pass.width) / unit
        let x = -0.10 * width, age: Float? = beat.drop.strength > 0 ? beat.drop.age : nil
        rig.pose(motion: motion, age: age, x: x, sun: 0.31 * width / 1.42)
        RocketLights.collect(RocketLights.Scene(beat: beat, motion: motion, rig: rig, x: x, width: width, amount: settings.effects.amount, tones: tones, isSmall: small), into: &sparks)
        fillLevels(x: x, width: width)
        let view = makeView(pass, targets, unit: unit, width: width, x: x, age: age, quality: quality)

        if let encoder = targets.vapourEncoder(pass) {
            encoder.label = "rocket vapour"
            let part = Double(view.steam.w)
            encoder.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(targets.back?.width ?? 1) * part, height: Double(targets.back?.height ?? 1) * part, znear: 0, zfar: 1))
            encoder.setRenderPipelineState(targets.vapour)
            encoder.setUniforms(view, index: 0, vertex: false)
            encoder.setFragmentTexture(targets.solid, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        }
        drawScene(pass, targets, view)
        guard let scene = targets.scene, let source = targets.glow else { return }
        pass.fullscreen(targets.halo, to: source, label: "rocket halo") { $0.setFragmentTexture(scene, index: 0) }
        let glow = bloom.blur(source, commandBuffer: pass.commandBuffer, levels: quality == .low ? 3 : 5, spread: 0.6) ?? source
        let audio = beat.uniforms(pass, colors: tones, effects: settings.effects)
        pass.fullscreen(targets.finish, label: "rocket finish") {
            $0.setUniforms(view, index: 0, vertex: false)
            $0.setUniforms(audio, index: 1, vertex: false)
            $0.setFragmentTexture(scene, index: 0)
            $0.setFragmentTexture(glow, index: 1)
            $0.setFragmentTexture(targets.solid, index: 2)
        }
    }

    private func drawScene(_ pass: GPUPass, _ targets: RocketTargets, _ view: View) {
        guard let encoder = targets.sceneEncoder(pass) else { return }
        defer { encoder.endEncoding() }
        encoder.label = "rocket scene"
        encoder.setFragmentTexture(targets.solid, index: 0)
        encoder.setUniforms(view, index: 0, vertex: false)
        encoder.setUniforms(view.steam.w, index: 4, vertex: false)
        rows.withUnsafeBytes { raw in
            if let base = raw.baseAddress { encoder.setFragmentBytes(base, length: raw.count, index: 1) }
        }
        encoder.setDepthStencilState(targets.ignore)
        encoder.setRenderPipelineState(targets.sky)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.setRenderPipelineState(targets.layer)
        encoder.setFragmentTexture(targets.back, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        encoder.setFragmentTexture(targets.solid, index: 0)
        encoder.setUniforms(view, index: 1)
        encoder.setUniforms(Float(pass.height), index: 3, fragment: false)
        encoder.setDepthStencilState(targets.nearest)
        encoder.setRenderPipelineState(targets.hull)
        encoder.setVertexBuffer(targets.vertices, offset: 0, index: 0)
        rig.parts.withUnsafeBytes { raw in
            if let base = raw.baseAddress { encoder.setVertexBytes(base, length: raw.count, index: 2) }
        }
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: targets.indexCount, indexType: .uint32, indexBuffer: targets.indices, indexBufferOffset: 0)

        if let buffer = sparkRing.upload(sparks) {
            encoder.setDepthStencilState(targets.readOnly)
            encoder.setRenderPipelineState(targets.spark)
            encoder.setVertexBuffer(buffer, offset: 0, index: 0)
            encoder.setFragmentBuffer(buffer, offset: 0, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: sparks.count)
        }
        encoder.setDepthStencilState(targets.ignore)
        encoder.setRenderPipelineState(targets.layer)
        encoder.setFragmentTexture(targets.front, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    private func fillLevels(x: Float, width: Float) {
        var i = 0
        while i < RocketMotion.beamCount {
            let at = ((Float(i) + 0.5) / Float(RocketMotion.beamCount) - 0.5) * 0.95 * width
            rows[i / 4][i % 4] = motion.levels[i] * motion.gain(at: abs(at - x) / (width * 0.6))
            i += 1
        }
    }

    /// 地面霧圈只留給最近而且夠重的三下大鼓。
    private func rings() -> (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) {
        var best = (SIMD4<Float>.zero, SIMD4<Float>.zero, SIMD4<Float>.zero), i = 0
        while i < beat.kicks.slots.count {
            let hit = beat.kicks.slots[i], gain = hit.strength * hit.strength * min(1.4, 0.4 + 0.6 * settings.effects.amount)
            let ring = SIMD4(hit.age, gain, gain * exp(-hit.age * 2.3), 0)
            if ring.z > best.0.z { best = (ring, best.0, best.1) } else if ring.z > best.1.z { best = (best.0, ring, best.1) } else if ring.z > best.2.z { best.2 = ring }
            i += 1
        }
        return best
    }

    private func makeView(_ pass: GPUPass, _ targets: RocketTargets, unit: Float, width: Float, x: Float, age: Float?, quality: RenderQuality) -> View {
        let amount = settings.effects.amount, show = motion.show, countdown = motion.countdown, t = age ?? 0, flying = age != nil
        let space = flying ? RocketFilm.space(t) : 0, climb = flying ? RocketFilm.climb(t) : 0
        // 快門約 1/130 秒。
        let speed = flying ? (RocketFilm.climb(t + 0.004) - RocketFilm.climb(t - 0.004)) / 0.008 / 130 * (1 - 0.8 * space) : 0
        let zoom = (1 + 0.13 * countdown * countdown * (3 - 2 * countdown)) * (flying ? RocketFilm.zoom(t) : 1) * (1 + 0.006 * amount * motion.surge)
        let shake = flying ? RocketFilm.shake(t) * min(1.2, amount) : .zero
        let tall = Float(pass.height) / unit / 10, middle = (3.9 - 1.7 * space) * tall, focus = x * (1 - space)
        let engine = rig.engine, nozzle = rig.booster.point(0)
        let glow = 0.16 * countdown * countdown * (flying ? RocketFilm.pilot(t) : 1)
        // 熄火之後，蒸氣裡還留著一會兒餘火。
        let ember = flying ? 0.42 * RocketFilm.smooth(2.0, 2.08, t) * (1 - RocketFilm.smooth(2.12, 2.36, t)) : 0
        let bottom = max(0.30, nozzle.y - engine.length * 0.7)
        let ring = rings()
        let phase = Float(beat.angle(0.105 * 2 * .pi) / (2 * .pi))
        let launch = flying ? RocketFilm.launchSmoke(t) : .zero, landing = flying ? RocketFilm.landingSmoke(t) : .zero
        let steam = flying ? RocketFilm.steam(t) : 0, sunrise = flying ? RocketFilm.sunrise(t) : 0
        // 落地的蒸氣又厚又軟：越濃解析度越低，最濃時只算一半的像素，看不出差別。
        let coarse = 1 - 0.30 * max(steam, landing.y), vapourScale = Float(targets.back?.width ?? pass.width) * coarse / width
        let work = SIMD3<Float>(1.0, 0.94, 0.84) * simd_mix(SIMD3(repeating: 1), tones.1 / max(1e-3, tones.1.max()), SIMD3(repeating: 0.10))
        return View(
            frame: SIMD4(width, 7.3 * tall, unit, quality == .high ? 2 : quality == .medium ? 1 : 0),
            camera: SIMD4(focus + shake.x, middle + climb + shake.y, zoom, speed),
            anchor: SIMD4(focus, middle, x, vapourScale),
            mood: SIMD4(show, countdown, motion.surge, amount),
            film: SIMD4(age ?? -1, space, sunrise, show * (0.45 + 0.55 * motion.energy)),
            fire: SIMD4(nozzle.x, max(nozzle.y, 0.32), bottom, (engine.power * (1 - space) * (0.82 + 0.18 * min(1.4, amount)) * (1 + 0.9 * exp(-t * 10)) + glow + ember) * (1 + 0.08 * (flying ? sin(t * 97) : 0))),
            blast: SIMD4(launch.x, launch.y, landing.x, landing.y),
            steam: SIMD4(steam, (0.62 + 0.38 * show + 0.5 * countdown) * (1 - space) * (pass.isThumbnail ? 0.3 : 1), 1 - 0.55 * engine.power * min(1, t * 6), coarse),
            flow: SIMD4(phase, 0.05 * beat.wave(0.17) * show, 0.10 * beat.wave(0.06) * show, 0.12 * beat.wave(0.23) * show),
            ring0: ring.0, ring1: ring.1, ring2: ring.2,
            deck: SIMD4(flying ? RocketFilm.deck(t) : 0, climb + (flying ? RocketFilm.sink(t) : 0), nozzle.y - engine.length, engine.power),
            key: SIMD4(simd_normalize(SIMD3(0.80, 0.16, 0.30)), space * (0.30 + 0.70 * sunrise)),
            keyTone: SIMD4(work, (0.72 + 0.28 * show) * (1 - space)),
            tone0: SIMD4(tones.0, 1), tone1: SIMD4(tones.1, 1), tone2: SIMD4(tones.2, 1), night: SIMD4(night, 0.035),
            // 點火的頭幾幀收一點光暈，火焰的芯才有硬邊。
            grade: SIMD4(saturation, 1.15, 0.125 * (flying ? 1 - 0.5 * exp(-t * 9) : 1), pass.scale))
    }
}
