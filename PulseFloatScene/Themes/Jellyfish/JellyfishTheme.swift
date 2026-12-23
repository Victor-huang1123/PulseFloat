import Metal
import PulseFloatCore
import simd

/// 深海水母：隨節拍收縮、發著冷光的水母群。
///
/// `JellyfishSwarm` 在 CPU 上推動每一隻的位置、收縮與觸手中線；shader 由這些資料長出傘蓋、觸手與口腕。
/// 爆點時生物光的波前往外掃，點亮上千顆浮游生物與一頭由光點組成的座頭鯨。
@MainActor
final class JellyfishTheme: GPUTheme {
    /// 與 MSL 的 `JellyFrame` 逐位元相同。
    private struct Uniforms: BitwiseCopyable {
        var map, view, front, drop, whale, whale2: SIMD4<Float>
        var low, mid, high, deep: SIMD4<Float>
        var ring0, ring1, ring2, ring3, ring4, ring5, ring6, ring7: SIMD4<Float>
    }

    /// 各畫質的網格與點數。
    private struct Detail {
        let samples: Int, rows: Int, around: Int, along: Int, armSteps: Int
        let tentacles: Float
        let snow: Int, bloom: Int, whale: Int
        let glowLevels: Int, glowDivisor: Int

        static let high = Detail(samples: 4, rows: 22, around: 96, along: 56, armSteps: 110, tentacles: 1, snow: 260, bloom: 5200, whale: 15000, glowLevels: 6, glowDivisor: 2)
        static let medium = Detail(samples: 4, rows: 18, around: 72, along: 40, armSteps: 80, tentacles: 0.85, snow: 200, bloom: 3400, whale: 10000, glowLevels: 5, glowDivisor: 2)
        static let low = Detail(samples: 2, rows: 14, around: 48, along: 28, armSteps: 56, tentacles: 0.65, snow: 130, bloom: 1800, whale: 6000, glowLevels: 4, glowDivisor: 4)
        static let thumbnail = Detail(samples: 4, rows: 12, around: 48, along: 24, armSteps: 40, tentacles: 0.5, snow: 40, bloom: 500, whale: 3000, glowLevels: 4, glowDivisor: 1)
    }

    private static let format = MTLPixelFormat.rgba16Float

    private let context: GPUContext
    private let glow: GlowPass
    private let ring: GPURing
    private var settings = SceneSettings()
    private var beat = BeatField()
    private var swarm = JellyfishSwarm()
    private var tint = (SIMD3<Float>(), SIMD3<Float>(), SIMD3<Float>())
    private var deep = SIMD3<Float>()
    private var targets: Targets?
    /// 爆點那一刻波前的中心。
    private var origin = SIMD2<Float>()
    /// 爆點才用到的 pipeline 平常每幀先備好一個，爆點那一幀才不會全部一起建立。
    private static let blastPipelines = [("whale_skin_vertex", "whale_skin_fragment"), ("whale_point_vertex", "jelly_snow_fragment"),
                                         ("fullscreen_vertex", "jelly_front_fragment"), ("jelly_ring_vertex", "jelly_ring_fragment")]
    private var prepared = 0

    private struct Targets {
        let key: SIMD4<Int>
        let color, light: any MTLTexture
        let colorSamples, lightSamples: any MTLTexture
    }

    init(context: GPUContext) {
        self.context = context
        glow = GlowPass(context: context)
        ring = GPURing(device: context.device, label: "jellyfish")
        apply(settings)
    }

    var isAtRest: Bool { beat.isAtRest && swarm.isSettled }
    var ownsDrop: Bool { true }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        tint = luminous(settings.palette, saturation: 0.62, boost: 0.35, light: 0.80)
        // 深水：配色低端的暗部，保留色相。
        let neutral = settings.palette == .mono || settings.palette == .graphite || settings.palette == .lab
        deep = saturated(tint.0 * 0.6 + tint.1 * 0.4, floor: neutral ? 0 : 0.80) * 0.60
    }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        swarm.update(beat: beat, values: frame.values, amount: settings.effects.amount)
        if beat.dropHit != nil { origin = swarm.heart }
    }

    func encode(_ pass: GPUPass) {
        let detail = Self.detail(pass, settings.quality)
        guard let targets = prepare(pass, detail), let data = ring.upload(swarm.packed),
              let resolve = context.renderPipeline(JellyfishShaders.source, fragment: "jelly_resolve") else {
            pass.encoder(label: "jellyfish")?.endEncoding()
            return
        }
        let audio = beat.uniforms(pass, colors: tint, effects: settings.effects), frame = uniforms(pass)
        drawScene(pass, targets, detail, data: data, audio: audio, frame: frame)
        let light = glow.blur(targets.light, commandBuffer: pass.commandBuffer, levels: detail.glowLevels, spread: 0.55)
        let look = SIMD4<Float>(0.85 * (0.75 + 0.25 * settings.effects.amount), 0.80, 0, 0)
        pass.fullscreen(resolve, label: "jellyfish resolve") {
            $0.setUniforms(frame, index: 0, vertex: false)
            $0.setUniforms(look, index: 1, vertex: false)
            $0.setFragmentTexture(targets.color, index: 0)
            $0.setFragmentTexture(light, index: 1)
        }
    }

    private static func detail(_ pass: GPUPass, _ quality: RenderQuality) -> Detail {
        if pass.isThumbnail { return .thumbnail }
        return switch quality {
        case .low: .low
        case .medium: .medium
        case .high: .high
        }
    }

    // MARK: 畫面

    private func drawScene(_ pass: GPUPass, _ targets: Targets, _ detail: Detail, data: any MTLBuffer, audio: GPUAudio, frame: Uniforms) {
        func pipeline(_ vertex: String, _ fragment: String) -> (any MTLRenderPipelineState)? {
            context.renderPipeline(JellyfishShaders.source, vertex: vertex, fragment: fragment, format: Self.format, extraFormats: [Self.format],
                                   blend: .premultiplied, samples: detail.samples)
        }
        let descriptor = MTLRenderPassDescriptor()
        for (index, pair) in [(targets.colorSamples, targets.color), (targets.lightSamples, targets.light)].enumerated() {
            descriptor.colorAttachments[index].texture = pair.0
            descriptor.colorAttachments[index].resolveTexture = pair.1
            descriptor.colorAttachments[index].loadAction = .clear
            descriptor.colorAttachments[index].storeAction = .multisampleResolve
            descriptor.colorAttachments[index].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        }
        guard let encoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = "jellyfish scene"
        encoder.setFrontFacing(.counterClockwise)
        encoder.setUniforms(audio, index: 0)
        encoder.setUniforms(frame, index: 1)
        encoder.setVertexBuffer(data, offset: 0, index: 2)
        encoder.setFragmentBuffer(data, offset: 0, index: 2)

        func draw(_ state: (any MTLRenderPipelineState)?, _ parameters: SIMD4<UInt32>, vertices: Int, instances: Int) {
            guard let state, instances > 0 else { return }
            encoder.setRenderPipelineState(state)
            encoder.setUniforms(parameters, index: 3)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: vertices, instanceCount: instances)
        }
        let blast = frame.drop.x > 0
        if blast { drawWhale(encoder, detail, draw: draw, pipeline: pipeline, frame: frame) }
        draw(pipeline("jelly_snow_vertex", "jelly_snow_fragment"), SIMD4(UInt32(detail.snow), 0, 0, 0), vertices: 4,
             instances: detail.snow + (blast ? detail.bloom : 0))
        if swarm.rings.contains(where: { $0.strength > 0 }) {
            draw(pipeline("jelly_ring_vertex", "jelly_ring_fragment"), .zero, vertices: 146, instances: swarm.rings.count)
        }
        let bell = pipeline("jelly_bell_vertex", "jelly_bell_fragment"), gonad = pipeline("jelly_gonad_vertex", "jelly_gonad_fragment")
        let tentacle = pipeline("jelly_tentacle_vertex", "jelly_tentacle_fragment"), arm = pipeline("jelly_arm_vertex", "jelly_arm_fragment")
        let bead = pipeline("jelly_bead_vertex", "jelly_bead_fragment")
        var i = 0
        while i < JellyfishSwarm.order.count {
            let index = JellyfishSwarm.order[i], animal = JellyfishSwarm.animals[index], id = UInt32(index)
            // 小的用較粗的網格。
            let share = min(1, 0.45 + animal.size * 2.4)
            let rows = max(8, Int(Float(detail.rows) * share)), around = max(32, Int(Float(detail.around) * share) / 8 * 8)
            let along = max(16, Int(Float(detail.along) * share)), steps = max(24, Int(Float(detail.armSteps) * share))
            let count = max(6, Int(Float(animal.tentacles) * detail.tentacles))
            encoder.setCullMode(.front)
            draw(bell, SIMD4(id, UInt32(rows), UInt32(around), 1), vertices: (around + 1) * 2, instances: rows)
            encoder.setCullMode(.none)
            draw(arm, SIMD4(id, 0, UInt32(steps), 0), vertices: (steps + 1) * 2, instances: 8)
            draw(tentacle, SIMD4(id, UInt32(count), UInt32(along), 0), vertices: (along + 1) * 2, instances: count)
            draw(gonad, SIMD4(id, 0, 0, 0), vertices: 4, instances: 1)
            encoder.setCullMode(.back)
            draw(bell, SIMD4(id, UInt32(rows), UInt32(around), 0), vertices: (around + 1) * 2, instances: rows)
            encoder.setCullMode(.none)
            let beads = index == JellyfishSwarm.hero ? 48 : 32
            draw(bead, SIMD4(id, UInt32(beads), 0, 0), vertices: 4, instances: beads)
            i += 1
        }
        if blast {
            draw(pipeline("fullscreen_vertex", "jelly_front_fragment"), .zero, vertices: 3, instances: 1)
        }
        encoder.endEncoding()
        if prepared < Self.blastPipelines.count, !beat.isAtRest {
            _ = pipeline(Self.blastPipelines[prepared].0, Self.blastPipelines[prepared].1)
            prepared += 1
        }
    }

    private func drawWhale(_ encoder: any MTLRenderCommandEncoder, _ detail: Detail,
                           draw: ((any MTLRenderPipelineState)?, SIMD4<UInt32>, Int, Int) -> Void,
                           pipeline: (String, String) -> (any MTLRenderPipelineState)?, frame: Uniforms) {
        guard frame.whale2.y > 0 else { return }
        let skin = pipeline("whale_skin_vertex", "whale_skin_fragment")
        // 遠側的胸鰭在身體後面。
        draw(skin, SIMD4(2, 24, 6, 0), 50, 6)
        draw(skin, SIMD4(3, 32, 4, 0), 66, 4)
        draw(skin, SIMD4(0, 64, 36, 0), 130, 36)
        draw(skin, SIMD4(1, 24, 6, 0), 50, 6)
        draw(pipeline("whale_point_vertex", "jelly_snow_fragment"), .zero, 4, detail.whale)
    }

    /// 波前的半徑（畫面座標）；反函數是 MSL 的 `jelly_arrival`。
    private static func frontRadius(_ age: Float) -> Float { 3.2 * (1 - exp(-1.7 * age)) }

    private func uniforms(_ pass: GPUPass) -> Uniforms {
        let width = Float(pass.width), height = Float(pass.height), across = width / 2.6, unit = min(height, across)
        let live = swarm.motion, blast = beat.drop, age = blast.age
        // 緩緩游過：前快後慢，最後 0.7 秒散開。
        let glide = 0.56 * (1 - exp(-age * 0.95)), loose = max(0, (age - 1.45) / 0.9)
        func ring(_ index: Int, _ part: Int) -> SIMD4<Float> {
            let r = swarm.rings[index]
            return part == 0 ? SIMD4(r.origin.x, r.origin.y, r.heading, r.age) : SIMD4(r.pitch, r.size, r.strength, r.seed)
        }
        return Uniforms(
            map: SIMD4(across, height, unit, pass.scale),
            view: SIMD4(width, height, swarm.drift, live),
            front: SIMD4(origin.x, origin.y, Self.frontRadius(age), age),
            drop: SIMD4(blast.strength * live, blast.seed, swarm.tension * live, settings.effects.amount),
            whale: SIMD4(0.29 - glide, -0.03 + 0.12 * glide, 0.50, -0.42),
            whale2: SIMD4(2.2 + age * 2.6, live, min(1, loose), 0.13),
            low: SIMD4(tint.0, 1), mid: SIMD4(tint.1, 1), high: SIMD4(tint.2, 1), deep: SIMD4(deep, 1),
            ring0: ring(0, 0), ring1: ring(0, 1), ring2: ring(1, 0), ring3: ring(1, 1),
            ring4: ring(2, 0), ring5: ring(2, 1), ring6: ring(3, 0), ring7: ring(3, 1))
    }

    private func prepare(_ pass: GPUPass, _ detail: Detail) -> Targets? {
        let key = SIMD4(pass.width, pass.height, detail.samples, 0)
        if let targets, targets.key == key { return targets }
        guard let color = context.texture(width: pass.width, height: pass.height, format: Self.format, label: "jellyfish color"),
              let light = context.texture(width: pass.width, height: pass.height, format: Self.format, label: "jellyfish light"),
              let colorSamples = context.texture(width: pass.width, height: pass.height, format: Self.format, samples: detail.samples, label: "jellyfish color msaa"),
              let lightSamples = context.texture(width: pass.width, height: pass.height, format: Self.format, samples: detail.samples, label: "jellyfish light msaa")
        else { return nil }
        let made = Targets(key: key, color: color, light: light, colorSamples: colorSamples, lightSamples: lightSamples)
        targets = made
        return made
    }
}
