import Metal
import PulseFloatCore
import simd

/// 液態金屬：一池水銀懸浮在透明視窗裡。
///
/// `LiquidPool` 在 CPU 上算出每顆液滴的位置、半徑與橢圓振盪；`LiquidShader` 把它們融合成一個有號距離場，
/// 逐像素找出表面，再反射程序化的攝影棚（柔光箱、燈管、地板、背光）。低音讓主體膨脹、把鄰近的液滴吸過來融合，
/// 大鼓送出一圈漣漪並拋出小水珠，高頻是細密的毛細波。
@MainActor
final class LiquidTheme: GPUTheme {
    private struct Ball: BitwiseCopyable {
        var body, shape, look: SIMD4<Float>
    }

    private struct Ripple: BitwiseCopyable {
        var ring = SIMD4<Float>(), wave = SIMD4<Float>(0, 1, 1, 0)
    }

    private struct Uniforms: BitwiseCopyable {
        var view, surface, lights, material, phase0, phase1: SIMD4<Float>
        var key, fill, rim, metal: SIMD4<Float>
        var ripple0 = Ripple(), ripple1 = Ripple(), ripple2 = Ripple(), ripple3 = Ripple()
        var ripple4 = Ripple(), ripple5 = Ripple(), ripple6 = Ripple(), ripple7 = Ripple()
    }

    /// 配色換算成的燈光與材質（線性色彩）。
    private struct Look {
        var key = SIMD3<Float>(repeating: 1), fill = SIMD3<Float>(repeating: 1), rim = SIMD3<Float>(repeating: 1)
        var metal = SIMD3<Float>(0.80, 0.81, 0.83)
        var roughness: Float = 0, exposure: Float = 1, tint: Float = 0.2, film: Float = 0.42
    }

    private let context: GPUContext
    private let glow: GlowPass
    private var settings = SceneSettings()
    private var look = Look()
    private var beat = BeatField()
    private var pool = LiquidPool()
    private var scene = LiquidDrop()
    private var fingers: [SIMD4<Float>] = []
    private var balls: [Ball] = []
    private var highlights: (any MTLTexture)?
    private var highlightsSmall: (any MTLTexture)?

    init(context: GPUContext) {
        self.context = context
        glow = GlowPass(context: context)
        balls.reserveCapacity(32)
        fingers.reserveCapacity(LiquidDrop.fingerLimit)
    }

    var isAtRest: Bool { beat.isAtRest && pool.isSettled && scene.isSettled }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        look = Self.look(for: settings.palette)
    }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        pool.update(beat: beat, values: frame.values, amount: settings.effects.amount)
        scene.update(beat: beat, amount: settings.effects.amount)
    }

    func encode(_ pass: GPUPass) {
        prepareTargets(pass)
        // 王冠的 pipeline 每次都要求（有快取）：爆點那一幀才編譯會停頓。
        let crown = context.renderPipeline(LiquidShader.source, fragment: "liquid_crown", extraFormats: [.rgba16Float])
        let normal = context.renderPipeline(LiquidShader.source, fragment: "liquid_fragment", extraFormats: [.rgba16Float])
        let pipeline = scene.isActive ? crown : normal
        guard let highlights, let pipeline else {
            pass.encoder()?.endEncoding()
            return
        }
        // 構圖固定 2.6 : 1；更寬的視窗把液滴稍微拉開，較窄的整體縮小。
        let width = Float(pass.width), height = Float(pass.height)
        let unit = max(1, min(height, width / 2.6))
        let spread = 1 + 0.75 * (min(2, width / (2.6 * unit)) - 1)
        let cohesion = gather(spread: spread)
        // 超大視窗的 px 本來就夠密，不必再超取樣。
        let detail: Float = switch settings.quality {
        case .low: 0
        case .medium: 1
        case .high: pass.width * pass.height < 1_000_000 ? 3 : 2
        }
        let still = 1 - scene.gather
        var uniforms = Uniforms(
            view: SIMD4(width / 2, height / 2, 1 / unit, min(0.09, 10 * pass.scale / unit)),
            surface: SIMD4(cohesion, Float(balls.count), Float(pool.ripples.count), detail),
            lights: SIMD4(0.30 * beat.wave(0.23) * still, 0.10 * beat.wave(0.17) * still, 0.45 * beat.kick * min(1, settings.effects.amount), look.film),
            material: SIMD4(look.roughness, look.exposure * (1 - 0.26 * scene.gather), look.tint, 0.34),
            phase0: SIMD4(beat.wave(8.7), beat.wave(10.1, 1.3), beat.wave(11.9, 2.6), 0.9 * scene.gather),
            phase1: SIMD4(beat.wave(14.3), beat.wave(16.9, 0.8), beat.wave(19.1, 2.1), 0),
            key: SIMD4(look.key, 1), fill: SIMD4(look.fill, 1), rim: SIMD4(look.rim, 1), metal: SIMD4(look.metal, 1))
        setRipples(&uniforms, spread: spread)
        // 圓球砸進水池之後有幾幀一顆液滴也沒有：緩衝區仍然要綁定。
        if balls.isEmpty { balls.append(Ball(body: .zero, shape: .zero, look: .zero)) }

        let descriptor = MTLRenderPassDescriptor()
        var index = 0
        while index < 2 {
            descriptor.colorAttachments[index].texture = index == 0 ? pass.target : highlights
            descriptor.colorAttachments[index].loadAction = .dontCare
            descriptor.colorAttachments[index].storeAction = .store
            index += 1
        }
        guard let encoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = "liquid"
        encoder.setRenderPipelineState(pipeline)
        encoder.setUniforms(uniforms, index: 0, vertex: false)
        balls.withUnsafeBytes { raw in
            if let base = raw.baseAddress { encoder.setFragmentBytes(base, length: raw.count, index: 1) }
        }
        if scene.isActive { setCrown(encoder) }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()

        guard !pass.isThumbnail, let highlightsSmall else { return }
        pass.fullscreen(context.renderPipeline(LiquidShader.source, fragment: "liquid_highlights", format: .rgba16Float), to: highlightsSmall,
                        label: "liquid highlights") { $0.setFragmentTexture(highlights, index: 0) }
        if let light = glow.blur(highlightsSmall, commandBuffer: pass.commandBuffer, levels: 4, spread: 0.5) {
            glow.composite(light, over: pass.target, commandBuffer: pass.commandBuffer,
                           intensity: 0.34 * (0.7 + 0.3 * settings.effects.amount), haze: 0.3)
        }
    }

    // MARK: - 每幀資料

    /// 把模擬狀態轉成 shader 的液滴陣列，回傳融合寬度。
    private func gather(spread: Float) -> Float {
        balls.removeAll(keepingCapacity: true)
        // 張力與爆點期間平常的晃動收起來；平常 calm 是 1，算出來的值與沒有這個場面時相同。
        let calm = scene.calm
        let capillary = 0.085 * pool.motion * (0.6 + 0.4 * settings.effects.amount) * (1 - 0.72 * scene.gather) * scene.landed
        var index = 0
        while index < pool.bodies.count {
            let body = pool.bodies[index], shown = scene.place(body, index: index, beat: beat)
            let ripple = capillary * (index == LiquidPool.main ? 0.15 * beat.mid + 0.45 * beat.treble : 0.4 * body.level + 1.25 * beat.treble)
            if shown.radius > 0.004 {
                append(shown.position, z: 0, radius: shown.radius, stretch: shown.wobble + flow(body.velocity * calm, 0.10), tone: body.tone, ripple: ripple, spread: spread)
            }
            index += 1
        }
        // 主體內部兩顆副球：有低中頻時沿著慢速軌道探出，讓主體是有機的一團；安靜時完全縮回球內。
        if scene.isActive {
            appendDroplets(spread: spread)
            return 0.0115
        }
        var core = pool.bodies[LiquidPool.main]
        let merged = scene.place(core, index: LiquidPool.main, beat: beat)
        (core.position, core.radius, core.wobble) = merged
        let push = core.radius * pool.motion * (0.16 + 0.08 * core.level + 0.22 * core.surge) * calm
        let turn = Float(beat.angle(0.62))
        append(core.position + SIMD2(cos(turn), 0.62 * sin(turn)) * push, z: 0, radius: core.radius * 0.76, stretch: core.wobble,
               tone: core.tone, ripple: capillary * 0.5 * beat.treble, spread: spread)
        append(core.position - SIMD2(cos(turn * 2 + 0.9) * 0.9, 0.5 * sin(turn + 0.9)) * push, z: 0, radius: core.radius * 0.70, stretch: core.wobble,
               tone: core.tone + 0.1, ripple: capillary * 0.5 * beat.treble, spread: spread)
        index = 0
        while index < pool.droplets.count {
            let drop = pool.droplets[index], end = pool.bodies[drop.target].position
            let radius = drop.visibleRadius * calm
            if radius > 0.002 {
                append(drop.position(toward: end), z: 0, radius: radius, stretch: flow(drop.velocity(toward: end), 0.16), tone: drop.tone, ripple: 0, spread: spread)
            }
            index += 1
        }
        return 0.0115 + 0.030 * pool.pull * (1 - 0.8 * scene.gather) * scene.landed
    }

    /// 爆點甩出去的水珠。
    private func appendDroplets(spread: Float) {
        var index = 0
        while index < LiquidDrop.droplets, balls.count < 32 {
            let drop = scene.droplet(index)
            if drop.radius > 0.003 {
                append(SIMD2(drop.position.x, drop.position.y), z: drop.position.z, radius: drop.radius, stretch: drop.stretch,
                       tone: 0.5 + 0.42 * drop.position.x, ripple: 0, spread: spread)
            }
            index += 1
        }
    }

    private func setCrown(_ encoder: any MTLRenderCommandEncoder) {
        encoder.setUniforms(scene.crown(beat: beat), index: 2, vertex: false)
        fingers.removeAll(keepingCapacity: true)
        let count = scene.fingers
        while fingers.count < count {
            fingers.append(scene.finger(fingers.count) { position in
                // 左低右高：取負責那一段的液滴目前的音量。
                pool.bodies[min(pool.bodies.count - 1, max(1, 1 + Int(position * 7.99)))].level
            })
        }
        fingers.withUnsafeBytes { raw in
            if let base = raw.baseAddress { encoder.setFragmentBytes(base, length: raw.count, index: 3) }
        }
    }

    /// 速度方向的拉長（兩倍角表示）。
    private func flow(_ velocity: SIMD2<Float>, _ gain: Float) -> SIMD2<Float> {
        let speed = simd_length(velocity)
        guard speed > 1e-4 else { return .zero }
        return SIMD2(velocity.x * velocity.x - velocity.y * velocity.y, 2 * velocity.x * velocity.y) / speed * gain
    }

    private func append(_ position: SIMD2<Float>, z: Float, radius: Float, stretch: SIMD2<Float>, tone: Float, ripple: Float, spread: Float) {
        let amount = min(0.34, simd_length(stretch))
        let angle = amount > 1e-5 ? 0.5 * atan2(stretch.y, stretch.x) : 0
        // 體積不變：長軸 × 短軸² = 半徑³。
        let long = radius * exp(amount), short = radius * exp(-0.5 * amount)
        balls.append(Ball(body: SIMD4(position.x * spread, position.y, z, radius), shape: SIMD4(cos(angle), sin(angle), 1 / long, 1 / short),
                          look: SIMD4(tone, ripple, long, min(1, max(0, (radius - 0.045) / 0.075)))))
    }

    private func setRipples(_ uniforms: inout Uniforms, spread: Float) {
        let list = pool.ripples, calm = 0.25 + 0.75 * scene.calm
        func pack(_ i: Int) -> Ripple {
            guard i < list.count else { return Ripple() }
            let ripple = list[i], t = ripple.age / ripple.life
            let fade = (1 - t) * (1 - t) * min(1, 0.15 + ripple.age / 0.09) * calm
            return Ripple(ring: SIMD4(ripple.center.x * spread, ripple.center.y, 0.06 + ripple.age * ripple.speed, ripple.strength * fade),
                          wave: SIMD4(ripple.frequency, 8.0 / ripple.frequency, 3.0 / ripple.frequency, 6.5 / ripple.frequency))
        }
        uniforms.ripple0 = pack(0); uniforms.ripple1 = pack(1); uniforms.ripple2 = pack(2); uniforms.ripple3 = pack(3)
        uniforms.ripple4 = pack(4); uniforms.ripple5 = pack(5); uniforms.ripple6 = pack(6); uniforms.ripple7 = pack(7)
    }

    private func prepareTargets(_ pass: GPUPass) {
        guard highlights?.width != pass.width || highlights?.height != pass.height else { return }
        highlights = context.texture(width: pass.width, height: pass.height, format: .rgba16Float, label: "liquid light")
        highlightsSmall = context.texture(width: pass.width / 4, height: pass.height / 4, format: .rgba16Float, label: "liquid light small")
    }

    // MARK: - 配色

    private static func look(for id: PaletteID) -> Look {
        let colors = Palette(id).simd
        var look = Look()
        look.key = light(colors.0)
        look.fill = light(colors.1)
        look.rim = light(colors.2)
        switch id {
        case .mono:
            // 純鉻：幾乎無色、反差最高。
            look.metal = SIMD3(0.86, 0.87, 0.89)
            look.film = 0.08
        case .graphite:
            // 白鑞：較暗、反射略微散開。
            look.metal = SIMD3(0.52, 0.52, 0.53)
            look.roughness = 0.055
            look.film = 0.05
        case .lab:
            // 珍珠：暖白、柔和、帶一點虹彩。
            look.metal = SIMD3(0.93, 0.90, 0.85)
            look.roughness = 0.085
            look.film = 0.75
            look.rim = simd_mix(look.rim, SIMD3(repeating: 1), SIMD3(repeating: 0.5))
        default:
            break
        }
        return look
    }

    /// sRGB 配色 → 線性燈光色，最大分量正規化成 1：暗色配色也有足夠的光。
    private static func light(_ color: SIMD3<Float>) -> SIMD3<Float> {
        let top = max(0.05, color.max())
        let c = color / top
        return SIMD3(linear(c.x), linear(c.y), linear(c.z))
    }

    private static func linear(_ c: Float) -> Float { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
}
