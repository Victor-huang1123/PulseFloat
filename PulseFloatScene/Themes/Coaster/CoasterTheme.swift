import Metal
import PulseFloatCore
import simd

/// 雲霄飛車：海邊的夜間遊樂園，前排棧橋的燈柱是頻譜，爆點就是俯衝的那一刻（Metal）。
///
/// 樂園是一份固定的 3D 場景；全景、爬坡與俯衝只是同一座樂園裡鏡頭的位置（`CoasterRide`），所以大場面一定接得回平常的畫面。
@MainActor
final class CoasterTheme: GPUTheme {
    /// 與 MSL 的 `CoasterScene` 逐位元相同；欄位說明見 `CoasterShaders`。
    private struct Uniforms: BitwiseCopyable {
        var view, before, middle, trail: simd_float4x4
        var eye, right, up, ahead, wheel, turn, mood, bands, look, train, lead, waves: SIMD4<Float>
        var tone0, tone1, tone2, tone3, tone4, tone5, tone6, tone7: SIMD4<Float>
    }
    private struct CarFrame: BitwiseCopyable { var place, forward, up: SIMD4<Float> }
    /// 一次繪製場景：上下方向與解析度比例（倒影是縮小的顛倒版）。
    private struct Layer { var side: Float, scale: Float, stage: CoasterStage }

    private let context: GPUContext
    private let kit: CoasterKit?
    private let bloom: GlowPass
    private var settings = SceneSettings()
    private var tones = CoasterTones(.glacier)
    private var beat = BeatField()
    private(set) var motion = CoasterMotion()
    private var cars = [CarFrame](repeating: CarFrame(place: .zero, forward: .zero, up: .zero), count: CoasterMotion.cars * 2)
    private var rows = [SIMD4<Float>](repeating: .zero, count: CoasterMotion.columns / 2)
    private var key = SIMD3(0, 0, 0)
    private var scene, colorMSAA, depthMSAA, mirror, mirrorDepth, bright, sharpDepth, moving: (any MTLTexture)?

    init(context: GPUContext) {
        self.context = context
        kit = CoasterKit.shared(context)
        bloom = GlowPass(context: context)
    }

    var isAtRest: Bool { beat.isAtRest && motion.isAtRest }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        tones = CoasterTones(settings.palette)
    }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        motion.update(frame: frame, beat: beat)
    }

    // MARK: - 鏡頭

    /// 這一刻的鏡頭；`ago` 是往回幾秒（快門打開的時候）。
    func shot(ago: Float = 0) -> CoasterRide.Shot {
        let track = CoasterTrack.shared, wide = CoasterRide.strolling(motion.life * beat.wave(0.17) * 0.9)
        if beat.drop.strength > 0 { return CoasterRide.riding(beat.drop.age - ago, track, amount: settings.effects.amount, to: wide) }
        return CoasterRide.climbing(motion.tension, track, from: wide)
    }

    private static func matrix(_ shot: CoasterRide.Shot, lens: Float, aspect: Float) -> (simd_float4x4, right: SIMD3<Float>, up: SIMD3<Float>) {
        let f = simd_normalize(shot.forward), r = simd_normalize(simd_cross(f, shot.up)), u = simd_cross(r, f), near: Float = 0.05
        let rows = (SIMD4(r, -simd_dot(r, shot.eye)) / (lens * aspect), SIMD4(u, -simd_dot(u, shot.eye)) / lens,
                    SIMD4<Float>(0, 0, 0, near), SIMD4(f, -simd_dot(f, shot.eye)))
        return (simd_float4x4(rows: [rows.0, rows.1, rows.2, rows.3]), r, u)
    }

    // MARK: - 繪製

    func encode(_ pass: GPUPass) {
        guard let kit, prepareTargets(pass), let sharp = scene, let bright, let mirror else {
            pass.encoder(label: "coaster clear")?.endEncoding()
            return
        }
        placeCars()
        fillRows()
        let uniforms = uniforms(pass), audio = beat.uniforms(pass, colors: Palette(settings.palette).simd, effects: settings.effects)
        encodeLayer(pass, kit, uniforms, audio, Layer(side: -1, scale: Float(mirror.width) / Float(pass.width), stage: kit.mirror))
        encodeLayer(pass, kit, uniforms, audio, Layer(side: 1, scale: Float(sharp.width) / Float(pass.width), stage: kit.scene))
        var scene = sharp
        if isBlurring, let moving, let sharpDepth {
            pass.fullscreen(kit.motion, to: moving, label: "coaster motion") { encoder in
                encoder.setFragmentTexture(sharp, index: 0)
                encoder.setFragmentTexture(sharpDepth, index: 1)
                encoder.setUniforms(uniforms, index: 1, vertex: false)
            }
            scene = moving
        }
        pass.fullscreen(kit.bright, to: bright, label: "coaster bright") { $0.setFragmentTexture(scene, index: 0) }
        let levels = pass.isThumbnail ? 3 : (settings.quality == .low ? 4 : 6)
        guard let light = bloom.blur(bright, commandBuffer: pass.commandBuffer, levels: levels, spread: 0.5) else { return }
        pass.fullscreen(kit.finish, label: "coaster finish") { encoder in
            encoder.setFragmentTexture(scene, index: 0)
            encoder.setFragmentTexture(light, index: 1)
            encoder.setUniforms(uniforms, index: 1, vertex: false)
            encoder.setUniforms(audio, index: 0, vertex: false)
        }
    }

    /// 動態模糊只在大場面進行中、低畫質以外使用。
    private var isBlurring: Bool { beat.drop.strength > 0 && settings.quality != .low && moving != nil && sharpDepth != nil }

    private func encodeLayer(_ pass: GPUPass, _ kit: CoasterKit, _ uniforms: Uniforms, _ audio: GPUAudio, _ layer: Layer) {
        let descriptor = MTLRenderPassDescriptor(), reflected = layer.side < 0
        descriptor.colorAttachments[0].texture = reflected ? mirror : colorMSAA
        descriptor.colorAttachments[0].resolveTexture = reflected ? nil : scene
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].storeAction = reflected ? .store : .multisampleResolve
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        descriptor.depthAttachment.texture = reflected ? mirrorDepth : depthMSAA
        descriptor.depthAttachment.loadAction = .clear
        descriptor.depthAttachment.storeAction = .dontCare
        descriptor.depthAttachment.clearDepth = 0
        if !reflected, isBlurring {
            descriptor.depthAttachment.storeAction = .multisampleResolve
            descriptor.depthAttachment.resolveTexture = sharpDepth
            // 反向深度：取最近的那個取樣。
            descriptor.depthAttachment.depthResolveFilter = .max
        }
        guard let encoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        defer { encoder.endEncoding() }
        encoder.label = reflected ? "coaster mirror" : "coaster"
        let stage = layer.stage
        func setup(_ x: Float = 0, _ y: Float = 0) { encoder.setUniforms(SIMD4(layer.side, x, y, layer.scale), index: 2, fragment: false) }
        encoder.setUniforms(uniforms, index: 1)
        encoder.setUniforms(audio, index: 5, fragment: false)
        encoder.setUniforms(audio, index: 0, vertex: false)
        rows.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            encoder.setVertexBytes(base, length: raw.count, index: 3)
            encoder.setFragmentBytes(base, length: raw.count, index: 3)
        }
        if !reflected {
            encoder.setDepthStencilState(kit.ignore)
            encoder.setRenderPipelineState(kit.backdrop)
            encoder.setFragmentTexture(mirror, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        encoder.setDepthStencilState(kit.solid)
        encoder.setRenderPipelineState(stage.solids)
        encoder.setVertexBuffer(kit.mesh, offset: 0, index: 0)
        cars.withUnsafeBytes { raw in
            if let base = raw.baseAddress { encoder.setVertexBytes(base, length: raw.count, index: 4) }
        }
        var kind = 0
        let ranges = CoasterMesh.shared.ranges, copies = [1, CoasterPark.spokes, cars.count]
        while kind < ranges.count {
            setup(Float(kind))
            encoder.drawPrimitives(type: .triangle, vertexStart: ranges[kind].lowerBound, vertexCount: ranges[kind].count, instanceCount: copies[kind])
            kind += 1
        }
        // 低畫質的倒影只有燈與面：細桿在水波裡本來就看不清楚。
        if !reflected || settings.quality != .low {
            setup(Float(CoasterTrack.count))
            encoder.setRenderPipelineState(stage.rails)
            encoder.setVertexBuffer(kit.path, offset: 0, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: (CoasterTrack.count + 1) * 2, instanceCount: 3)
            encoder.setRenderPipelineState(stage.beams)
            encoder.setVertexBuffer(kit.beams, offset: 0, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: CoasterPark.shared.beams.count)
        }

        // 鏡頭在動時每顆燈是一條沿著真實路徑彎曲的光跡，平常只是一個點。
        let segments = beat.drop.strength > 0 ? (settings.quality == .low ? 4 : 8) : 1
        setup(Float(segments))
        encoder.setDepthStencilState(kit.veil)
        encoder.setRenderPipelineState(stage.bulbs)
        encoder.setVertexBuffer(kit.bulbs, offset: 0, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: (segments + 3) * 2, instanceCount: CoasterPark.shared.bulbs.count)
        guard !pass.isThumbnail else { return }
        let half = settings.quality == .low ? 2 : 1
        if motion.show >= 0 {
            setup(0, Float(96 / half))
            encoder.setRenderPipelineState(stage.fireworks)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 96 / half * 11)
        }
        if !beat.snaps.isEmpty {
            setup(0, Float(24 / half))
            encoder.setRenderPipelineState(stage.snares)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 24 / half * 6)
        }
        if !reflected, beat.drop.strength > 0 {
            setup()
            encoder.setRenderPipelineState(kit.spray)
            encoder.setVertexBuffer(kit.drops, offset: 0, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: CoasterKit.dropCount)
        }
    }

    private func fillRows() {
        var i = 0
        while i < CoasterMotion.columns {
            rows[i / 4][i % 4] = motion.levels[i]
            rows[CoasterMotion.columns / 4 + i / 4][i % 4] = motion.tops[i]
            i += 1
        }
    }

    private func placeCars() {
        let track = CoasterTrack.shared, dropping = beat.drop.strength > 0, foot = track.marks.foot
        let riding = dropping || motion.tension > 0
        let second = dropping ? foot - CoasterRide.arriving(beat.drop.age) : motion.waiting + CoasterRide.climb(motion.tension, track) - foot
        var i = 0
        while i < cars.count {
            let train = i / CoasterMotion.cars, slot = Float(i % CoasterMotion.cars) * CoasterMotion.carSpacing
            let f = track.at((train == 0 ? motion.running : second) - slot)
            let own = i % CoasterMotion.cars == 0 && riding && (train == 0) == dropping
            cars[i] = CarFrame(place: SIMD4(f.position + f.up * 0.02, own ? shot().seated : 0), forward: SIMD4(f.forward, 0), up: SIMD4(f.up, 0))
            i += 1
        }
    }

    private func uniforms(_ pass: GPUPass) -> Uniforms {
        let track = CoasterTrack.shared, now = shot(), dropping = beat.drop.strength > 0, amount = settings.effects.amount
        let aspect = Float(pass.width) / Float(max(1, pass.height)), narrow = max(1, 2.4 / aspect)
        let lens = now.lens * narrow
        let (view, right, up) = Self.matrix(now, lens: lens, aspect: aspect)
        var before = view, middle = view, trail = view
        if dropping {
            func past(_ ago: Float) -> simd_float4x4 {
                let shot = shot(ago: ago * min(1.3, amount))
                return Self.matrix(shot, lens: shot.lens * narrow, aspect: aspect).0
            }
            // 坐在車上時燈的快門比景物長：光跡拖得長，帳篷與軌道仍看得清楚。
            let exposure = 0.022 + 0.020 * now.seated
            (before, middle, trail) = (past(0.022), past(exposure / 2), past(exposure))
        }
        // 張力一起，車頭燈由跑著的車換到要爬坡的那一列：先暗下來再亮。
        let handover = dropping ? 0 : CoasterRide.smooth(0, 0.2, motion.tension) * 2, beam = abs(1 - handover)
        let lead = handover > 1 ? CoasterRide.climb(motion.tension, track) : motion.running
        let front = track.at(lead + 0.5)
        var flash: Float = 0, sum: Float = 0, i = 0
        while i < beat.snaps.slots.count {
            let hit = beat.snaps.slots[i]
            if hit.strength > 0 { flash = max(flash, hit.strength * exp(-hit.age / 0.12)) }
            i += 1
        }
        i = 0
        while i < CoasterMotion.columns {
            sum += motion.levels[i]
            i += 1
        }
        let opening = dropping ? 0.5 * exp(-beat.drop.age / 0.35) * min(1.3, amount) : 0
        let power = 0.62 + 0.38 * motion.life + opening
        let quality: Float = pass.isThumbnail || settings.quality == .low ? 0 : (settings.quality == .high ? 2 : 1)
        func phase(_ speed: Double) -> Float { Float(beat.angle(speed)) }
        return Uniforms(
            view: view, before: before, middle: middle, trail: trail, eye: SIMD4(now.eye, lens), right: SIMD4(right, aspect), up: SIMD4(up, now.seated),
            ahead: SIMD4(simd_normalize(now.forward), dropping ? beat.drop.age : -1),
            wheel: SIMD4(CoasterTrack.wheelCenter, CoasterTrack.wheelYaw), turn: SIMD4(motion.wheel, motion.carousel, motion.chase, motion.pattern),
            mood: SIMD4(motion.life, motion.tension, amount, sum / Float(CoasterMotion.columns)), bands: SIMD4(motion.bands, motion.show),
            look: SIMD4(2 * lens / Float(pass.height), pass.isThumbnail ? 0.8 : 0.42 * max(1, pass.scale), power, quality),
            train: SIMD4(track.wrapped(lead) / track.length, beam, (0.35 + 0.65 * motion.life) * (1 + now.seated) * beam, motion.showSeed),
            lead: SIMD4(front.position + front.up * 0.3, flash * min(1.4, amount)),
            waves: SIMD4(phase(0.9), phase(1.3), phase(1.9), phase(2.6)),
            tone0: tones.colors[0], tone1: tones.colors[1], tone2: tones.colors[2], tone3: tones.colors[3],
            tone4: tones.colors[4], tone5: tones.colors[5], tone6: tones.colors[6], tone7: tones.colors[7])
    }

    /// 尺寸或畫質改變時重建貼圖；平常只比對大小。
    private func prepareTargets(_ pass: GPUPass) -> Bool {
        let low = settings.quality == .low, share = low ? 3 : 2, wanted = SIMD3(pass.width, pass.height, share)
        if wanted != key {
            key = wanted
            // 低畫質用四分之三的解析度畫場景，最後放大。
            let w = low ? max(1, pass.width * 3 / 4) : pass.width, h = low ? max(1, pass.height * 3 / 4) : pass.height, format = CoasterKit.format, depth = CoasterKit.depth
            scene = context.texture(width: w, height: h, format: format, label: "coaster scene")
            colorMSAA = context.texture(width: w, height: h, format: format, samples: CoasterKit.samples, label: "coaster msaa")
            depthMSAA = context.texture(width: w, height: h, format: depth, samples: CoasterKit.samples, label: "coaster depth")
            mirror = context.texture(width: w / share, height: h / share, format: format, label: "coaster mirror")
            mirrorDepth = context.texture(width: w / share, height: h / share, format: depth, usage: .renderTarget, label: "coaster mirror depth")
            bright = context.texture(width: w / 2, height: h / 2, format: format, label: "coaster bright")
            // 動態模糊的貼圖在第一次爆點時才配置。
            (sharpDepth, moving) = (nil, nil)
        }
        if beat.drop.strength > 0, moving == nil, !pass.isThumbnail, settings.quality != .low, let scene {
            moving = context.texture(width: scene.width, height: scene.height, format: CoasterKit.format, label: "coaster motion")
            sharpDepth = context.texture(width: scene.width, height: scene.height, format: CoasterKit.depth, label: "coaster sharp depth")
        }
        return scene != nil && colorMSAA != nil && depthMSAA != nil && mirror != nil && mirrorDepth != nil && bright != nil
    }
}
