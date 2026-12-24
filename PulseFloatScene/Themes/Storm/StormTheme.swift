import Foundation
import Metal
import PulseFloatCore
import simd

/// 與 MSL 的 `StormUniforms` 逐位元相同；欄位說明見 `StormShaders`。
struct StormUniforms: BitwiseCopyable {
    var view, levels, phase, mood, hole, shock, shade, moon: SIMD4<Float>
    var tint0, tint1, tint2: SIMD4<Float>
    var bands0, bands1, bands2, bands3, bands4, bands5, bands6, bands7: SIMD4<Float>
    var towers0, towers1: SIMD4<Float>
}

/// 雲裡的光源；與 MSL 的 `StormLight` 逐位元相同。
struct StormLight: BitwiseCopyable {
    var place, color, life: SIMD4<Float>
}

/// 雷雲：浮在桌面上的積雨雲（體積光線步進）。每個頻段在雲裡有自己的一團光，低頻在左、高頻在右；
/// 重的大鼓劈下一道閃電，輕的悶在雲裡亮一下；小鼓沿著雲底爬行，hi-hat 是雨絲的反光。靜止時是月光下安靜的雲。
@MainActor
final class StormTheme: GPUTheme {
    static let strikeLimit = 8
    private static let columns = 32
    /// 兩道落地閃電至少隔這麼久：密集的鼓點其餘留在雲裡；明顯更重的一下可以提早（貝斯起音不能搶走大鼓的閃電）。
    private static let groundInterval: Float = 0.42, heavierInterval: Float = 0.20
    private static let base: Float = 0.42, ground: Float = 0.105

    private let context: GPUContext
    private let glow: GlowPass
    private let ring: GPURing
    private var noise: (any MTLTexture)?
    private var cloud: (any MTLTexture)?
    private var bolts: (any MTLTexture)?
    private var settings = SceneSettings()
    private var beat = BeatField()
    private(set) var levels = [Float](repeating: StormTheme.calmLevel, count: columns)
    /// 雲塔長高的程度：比亮度慢得多，相鄰的塔平順相接。
    private var towers = [Float](repeating: 0, count: 8)
    private var levelsAreCalm = true
    private(set) var strikes: [StormStrike] = []
    private var lastGround: Float = 0
    private var sinceGround: Float = 1, sinceSpider: Float = 1
    /// 飄移與翻湧（雜訊貼圖的圈數）、雨的相位（0...64）。
    private var drift: Double = 0, boil: Double = 0, fall: Double = 0
    private(set) var rain: Float = 0
    /// 跟著張力的陰沉程度，與雲裡下一個火花的倒數。
    private var gloom: Float = 0, sparkClock: Float = 0, sparkCount = 0
    private(set) var drop = StormDrop()
    /// 1 隨音樂起伏、0 靜止。
    private var live: Float = 0
    private var aspect: Float = 2.6
    private var segments: [StormSegment] = []
    private var lights: [StormLight] = []
    private var pointer = PointerField()
    private var touch: StormTouch?
    private var vapourRing: GPURing?

    private static let calmLevel: Float = 0.40
    /// 飄移與翻湧繞回 0 的圈數。雲的貼圖每圈都接得起來，低霧與雨幕的雜訊卻不重複，
    /// 歸零會換一個樣子，所以取得很長：連續播放好幾小時才一次。
    private static let phaseCycle = 256.0

    init(context: GPUContext) {
        self.context = context
        glow = GlowPass(context: context)
        ring = GPURing(device: context.device, label: "storm bolts")
        strikes.reserveCapacity(Self.strikeLimit)
        segments.reserveCapacity(1024)
        lights.reserveCapacity(Self.strikeLimit)
    }

    func setPointer(_ pointer: PointerField) { self.pointer = pointer }

    var isAtRest: Bool { touch == nil && beat.isAtRest && strikes.isEmpty && levelsAreCalm && rain == 0 && live == 0 && gloom == 0 }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        aspect = settings.aspect.isFinite ? Float(min(6, max(0.5, settings.aspect))) : 2.6
    }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        let dt = beat.dt
        updateLevels(frame.values, dt: dt)
        live = approach(live, beat.activity > 0.02 ? 1 : 0, dt: dt, attack: 0.25, release: 0.30, snap: 4e-3)
        drop = StormDrop(beat.drop, amount: settings.effects.amount)
        gloom = approach(gloom, beat.tension * beat.activity, dt: dt, attack: 0.12, release: 0.16, snap: 4e-3)
        let wanted = beat.activity * min(1, 0.34 + 0.75 * beat.energy + 0.6 * beat.tension)
        rain = approach(rain, wanted, dt: dt, attack: 0.45, release: 0.32, snap: 4e-3)
        // 縮時攝影：有音樂時雲才翻湧，越熱鬧越快。
        let pace = Double(beat.activity * (0.6 + 0.8 * beat.energy) * dt)
        drift = (drift + pace * 0.0045).truncatingRemainder(dividingBy: Self.phaseCycle)
        boil = (boil + pace * 0.0130).truncatingRemainder(dividingBy: Self.phaseCycle)
        if rain > 0 || drop.rain > 0 { fall = (fall + Double(dt * drop.speed) * 2.6).truncatingRemainder(dividingBy: 64) }

        var index = 0
        while index < strikes.count {
            strikes[index].age += dt * strikes[index].pace
            if strikes[index].age >= StormStrike.lifetime { strikes.remove(at: index) } else { index += 1 }
        }
        sinceGround = min(1, sinceGround + dt)
        sinceSpider = min(1, sinceSpider + dt)
        if let hit = beat.dropHit { salvo(hit) } else if let hit = beat.kickHit { thunder(hit) }
        if let hit = beat.snapHit { crawl(hit) }
        spark(dt: dt)
        react(dt: dt)
    }

    private func react(dt: Float) {
        guard touch != nil || !pointer.isIdle else { return }
        // 爆點的洞與張力的沉默留給劇情。
        let story = max(beat.tension, beat.drop.strength * max(0, 1 - beat.drop.age / BeatField.dropLifetime))
        var hand = touch ?? StormTouch()
        touch = nil
        hand.update(pointer, aspect: aspect, base: base, ground: Self.ground, weight: 1 - 0.6 * min(1, story * 1.5), amount: settings.effects.amount, dt: dt)
        if hand.isActive { touch = hand }
    }

    private func updateLevels(_ values: [Float], dt: Float) {
        let rise = 1 - exp(-dt / 0.030), fall = 1 - exp(-dt / 0.20)
        var index = 0, calm = beat.activity == 0
        while index < Self.columns {
            let x = Float(index) / Float(Self.columns - 1)
            // 高頻的能量天生較小，補償後右半邊也有份量。
            let playing = min(1, BeatField.resample(values, index, of: Self.columns) * (0.85 + 0.45 * x))
            let target = Self.calmLevel + (playing - Self.calmLevel) * beat.activity
            let next = levels[index] + (target - levels[index]) * (target > levels[index] ? rise : fall)
            levels[index] = abs(next - target) < 2e-3 ? target : next
            if levels[index] != Self.calmLevel { calm = false }
            index += 1
        }
        index = 0
        while index < towers.count {
            let first = index * 4
            let mean = (levels[first] + levels[first + 1] + levels[first + 2] + levels[first + 3]) / 4 * beat.activity
            towers[index] = approach(towers[index], mean, dt: dt, attack: 0.7, release: 0.36, snap: 4e-3)
            if towers[index] != 0 { calm = false }
            index += 1
        }
        levelsAreCalm = calm
    }

    // MARK: - 放電

    private var stretch: Float { aspect / 2.6 }
    /// 張力把雲壓低。
    private var base: Float { Self.base - 0.05 * gloom }

    private func add(_ strike: StormStrike) {
        if strikes.count >= Self.strikeLimit {
            // 滿了就讓最暗的先走。
            var least = 0, index = 1
            while index < strikes.count {
                if strikes[index].glow * strikes[index].power < strikes[least].glow * strikes[least].power { least = index }
                index += 1
            }
            strikes.remove(at: least)
        }
        strikes.append(strike)
    }

    private func thunder(_ hit: BeatPulse) {
        // 種子是黃金比例序列，相鄰兩下不會落在同一處。
        let x = -0.78 + 1.56 * hit.seed
        let wait = hit.strength > lastGround + 0.15 ? Self.heavierInterval : Self.groundInterval
        if hit.strength >= 0.55, sinceGround >= wait {
            sinceGround = 0
            lastGround = hit.strength
            bolt(at: x, strength: hit.strength, seed: hit.seed, delay: 0)
        } else {
            var dice = StormDice(hit.seed)
            let power = hit.strength * (0.75 + 0.55 * hit.strength) * settings.effects.amount
            add(StormStrike(kind: .cloud, place: SIMD3(x * 0.9, base + 0.10 + 0.13 * dice.next(), 0.05), radius: 0.13 + 0.14 * hit.strength,
                            power: power, foot: x * stretch, age: 0, segments: []))
        }
    }

    private func bolt(at x: Float, strength: Float, seed: Float, delay: Float, pace: Float = 1) {
        var dice = StormDice(seed)
        let root = SIMD2(x * stretch, base + 0.05)
        let foot = SIMD2(root.x + dice.spread(0.16), Self.ground - 0.004)
        let shape = StormChannel.ground(from: root, to: foot, strength: strength, dice: &dice)
        add(StormStrike(kind: .ground, place: SIMD3(x, base + 0.10, 0.06), radius: 0.20 + 0.06 * strength,
                        power: strength * settings.effects.amount, foot: foot.x, age: -delay, segments: shape, pace: pace))
    }

    /// 爆點：五道閃電在 0.1 秒內由左到右落下。
    private func salvo(_ hit: BeatPulse) {
        strikes.removeAll(keepingCapacity: true)
        sinceGround = 0
        lastGround = 1
        sinceSpider = 0
        var dice = StormDice(hit.seed), index = 0
        while index < StormDrop.boltCount {
            let x = -0.84 + 1.68 * Float(index) / Float(StormDrop.boltCount - 1) + dice.spread(0.06)
            bolt(at: x, strength: 0.85 + 0.3 * dice.next(), seed: dice.next(), delay: 0.0093 * Float(index), pace: 0.62)
            index += 1
        }
    }

    /// 張力：雲裡的靜電越來越密，偶爾沿著雲底竄一小段。
    private func spark(dt: Float) {
        guard beat.tension > 0.12, beat.dropHit == nil else { sparkClock = 0; return }
        sparkClock += dt * (0.4 + beat.tension)
        guard sparkClock > 0.13 else { return }
        sparkClock = 0
        sparkCount = (sparkCount + 1) % 4096
        var dice = StormDice((Float(sparkCount) * 0.618_034).truncatingRemainder(dividingBy: 1))
        let x = dice.spread(0.8), power = (0.20 + 0.45 * beat.tension) * (0.5 + 0.5 * dice.next()) * settings.effects.amount
        if sparkCount % 3 == 0 {
            let center = SIMD2(x * stretch, base + 0.01)
            add(StormStrike(kind: .spider, place: SIMD3(x, base + 0.02, 0.18), radius: 0.10, power: power, foot: center.x, age: 0,
                            segments: StormChannel.spider(at: center, strength: 0, reach: 0.10 + 0.08 * dice.next(), dice: &dice)))
        } else {
            add(StormStrike(kind: .cloud, place: SIMD3(x, base + 0.07 + 0.14 * dice.next(), 0.08), radius: 0.09, power: power, foot: x * stretch,
                            age: 0, segments: []))
        }
    }

    private func crawl(_ hit: BeatPulse) {
        guard hit.strength >= 0.45, sinceSpider >= 0.20 else { return }
        sinceSpider = 0
        var dice = StormDice(hit.seed)
        let x = -0.70 + 1.40 * hit.seed
        let center = SIMD2(x * stretch, base + 0.015 + dice.spread(0.012))
        let shape = StormChannel.spider(at: center, strength: hit.strength, reach: 0.18 + 0.22 * hit.strength, dice: &dice)
        add(StormStrike(kind: .spider, place: SIMD3(x, base + 0.02, 0.18), radius: 0.15, power: 0.7 * hit.strength * settings.effects.amount,
                        foot: center.x, age: 0, segments: shape))
    }

    // MARK: - 繪製

    func encode(_ pass: GPUPass) {
        let high = settings.quality == .high, low = settings.quality == .low
        // 大視窗的雲有上限：再細也看不出差別，成本卻跟著面積長。
        let scale: Float = pass.isThumbnail ? 1 : min(high ? 0.72 : low ? 0.36 : 0.5, (high ? 400 : low ? 200 : 290) / Float(max(1, pass.height)))
        guard let noise = bakeNoise(pass),
              let cloud = reuse(&self.cloud, width: Int(Float(pass.width) * scale), height: Int(Float(pass.height) * scale), label: "storm cloud") else {
            pass.encoder(label: "storm")?.endEncoding()
            return
        }
        collect()
        let shown = !segments.isEmpty
        let uniforms = makeUniforms(pass, steps: pass.isThumbnail ? 26 : high ? 56 : low ? 32 : 44, hasBolts: shown)
        if lights.isEmpty { lights.append(StormLight(place: .zero, color: .zero, life: .zero)) }

        var halo: (any MTLTexture)?
        if shown, let bolts = reuse(&self.bolts, width: pass.width, height: pass.height, label: "storm bolts"), let buffer = ring.upload(segments),
           let pipeline = context.renderPipeline(StormShaders.source, vertex: "storm_bolt_vertex", fragment: "storm_bolt", format: .rgba16Float,
                                                 blend: .premultiplied),
           let encoder = pass.encoder(to: bolts, label: "storm bolts") {
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBuffer(buffer, offset: 0, index: 0)
            encoder.setUniforms(uniforms, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: segments.count)
            encoder.endEncoding()
            halo = glow.blur(bolts, commandBuffer: pass.commandBuffer, levels: low ? 5 : 6, spread: 0.72)
        }

        let vapour = uploadVapour(), variant = vapour == nil ? "" : "_touch"
        pass.fullscreen(context.renderPipeline(StormShaders.source, fragment: "storm_cloud" + variant, format: .rgba16Float), to: cloud,
                        label: "storm cloud") { encoder in
            encoder.setUniforms(uniforms, index: 0, vertex: false)
            bindLights(encoder)
            bindTouch(encoder, vapour)
            encoder.setFragmentTexture(noise, index: 0)
        }
        let palette = (uniforms.tint0.xyz, uniforms.tint1.xyz, uniforms.tint2.xyz)
        let audio = beat.uniforms(pass, colors: palette, effects: settings.effects)
        pass.fullscreen(context.renderPipeline(StormShaders.source, fragment: "storm_scene" + variant), label: "storm") { encoder in
            encoder.setUniforms(uniforms, index: 0, vertex: false)
            bindLights(encoder)
            bindTouch(encoder, vapour)
            encoder.setUniforms(audio, index: 2, vertex: false)
            encoder.setFragmentTexture(cloud, index: 0)
            // 沒有閃電時 shader 不會取樣這兩張。
            encoder.setFragmentTexture(halo == nil ? cloud : bolts, index: 1)
            encoder.setFragmentTexture(halo ?? cloud, index: 2)
        }
    }

    private func bindLights(_ encoder: any MTLRenderCommandEncoder) {
        lights.withUnsafeBytes { raw in
            if let start = raw.baseAddress { encoder.setFragmentBytes(start, length: raw.count, index: 1) }
        }
    }

    private func uploadVapour() -> (any MTLBuffer)? {
        guard let touch else { return nil }
        let ring = vapourRing ?? GPURing(device: context.device, label: "storm vapour")
        vapourRing = ring
        return ring.upload(touch.vapour)
    }

    private func bindTouch(_ encoder: any MTLRenderCommandEncoder, _ vapour: (any MTLBuffer)?) {
        guard let vapour, let touch else { return }
        encoder.setUniforms(touch.uniforms, index: 3, vertex: false)
        encoder.setFragmentBuffer(vapour, offset: 0, index: 4)
    }

    /// 這一幀亮著的線段與光源。
    private func collect() {
        segments.removeAll(keepingCapacity: true)
        lights.removeAll(keepingCapacity: true)
        let colors = Self.colors(settings.palette)
        var index = 0
        while index < strikes.count {
            collect(strikes[index], colors)
            index += 1
        }
        guard let touch else { return }
        index = 0
        while index < touch.strikes.count {
            collect(touch.strikes[index], colors)
            index += 1
        }
    }

    private func collect(_ strike: StormStrike, _ colors: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)) {
        let light = strike.glow * strike.power
        guard light > 0.004 else { return }
        let t = min(1, max(0, (strike.place.x + 1.05) / 2.1)) * 2
        let tint = t < 1 ? simd_mix(colors.0, colors.1, SIMD3(repeating: t)) : simd_mix(colors.1, colors.2, SIMD3(repeating: t - 1))
        let hot = simd_mix(tint, SIMD3(repeating: 1), SIMD3(repeating: 0.35)) * light * (strike.kind == .spider ? 0.55 : 1.9)
        let swell = strike.kind == .spider ? 0 : 0.030 * strike.power * sin(min(1, max(0, strike.age) / 0.34 + 0.16) * .pi)
        lights.append(StormLight(place: SIMD4(strike.place, strike.radius), color: SIMD4(hot, strike.kind.rawValue),
                                 life: SIMD4(max(0, strike.age), strike.power, strike.foot, swell)))
        var piece = 0
        while piece < strike.segments.count {
            var segment = strike.segments[piece]
            segment.look.z *= strike.glow * min(1.25, 0.6 + 0.5 * strike.power)
            segments.append(segment)
            piece += 1
        }
    }

    private static func colors(_ id: PaletteID) -> (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>) {
        luminous(id, saturation: 0.55, boost: 0.25, light: 0.92)
    }

    private func makeUniforms(_ pass: GPUPass, steps: Float, hasBolts: Bool) -> StormUniforms {
        let height = Float(max(1, pass.height)), view = Float(pass.width) / height
        aspect = min(6, max(0.5, view))
        let colors = Self.colors(settings.palette)
        let mean = (colors.0 + colors.1 + colors.2) / 3
        let shade = simd_mix(SIMD3<Float>(0.095, 0.115, 0.165), mean * 0.16, SIMD3(repeating: 0.45))
        let moon = simd_mix(SIMD3<Float>(0.76, 0.81, 0.92), mean, SIMD3(repeating: 0.16))
        func smoothed(_ i: Int) -> Float { (levels[max(0, i - 1)] + 2 * levels[i] + levels[min(Self.columns - 1, i + 1)]) / 4 }
        func band(_ i: Int) -> SIMD4<Float> { SIMD4(smoothed(i), smoothed(i + 1), smoothed(i + 2), smoothed(i + 3)) }
        return StormUniforms(
            view: SIMD4(view, stretch, 1 / height, pass.scale / height),
            levels: SIMD4(base, Self.ground, live, settings.effects.amount),
            phase: SIMD4(Float(drift), Float(boil), Float(fall), pass.isThumbnail ? 0 : max(rain, drop.rain)),
            mood: SIMD4(gloom, drop.bead, steps, Float(lights.count)),
            hole: SIMD4(-0.20, 0.645, drop.hole, drop.light), shock: SIMD4(drop.wave, drop.push, drop.flash, drop.splash),
            shade: SIMD4(shade, 1), moon: SIMD4(moon, hasBolts ? 1 : 0),
            tint0: SIMD4(colors.0, 1), tint1: SIMD4(colors.1, 1), tint2: SIMD4(colors.2, 1),
            bands0: band(0), bands1: band(4), bands2: band(8), bands3: band(12), bands4: band(16), bands5: band(20), bands6: band(24), bands7: band(28),
            towers0: SIMD4(towers[0], towers[1], towers[2], towers[3]), towers1: SIMD4(towers[4], towers[5], towers[6], towers[7]))
    }

    // MARK: - 貼圖

    /// 尺寸不變時沿用；太小的視窗也至少有 1 像素。
    private func reuse(_ texture: inout (any MTLTexture)?, width: Int, height: Int, label: String) -> (any MTLTexture)? {
        let w = max(1, width), h = max(1, height)
        if let texture, texture.width == w, texture.height == h { return texture }
        texture = context.texture(width: w, height: h, label: label)
        return texture
    }

    /// 雲的 3D 雜訊只烘焙一次（GPU，幾毫秒）。
    private func bakeNoise(_ pass: GPUPass) -> (any MTLTexture)? {
        if let noise { return noise }
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type3D
        descriptor.pixelFormat = .rg8Unorm
        descriptor.width = 96
        descriptor.height = 96
        descriptor.depth = 96
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let made = context.device.makeTexture(descriptor: descriptor), let pipeline = context.computePipeline(StormShaders.source, "storm_noise"),
              let encoder = pass.commandBuffer.makeComputeCommandEncoder() else { return nil }
        made.label = "storm noise"
        encoder.label = "storm noise"
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(made, index: 0)
        encoder.dispatchThreadgroups(MTLSize(width: 24, height: 24, depth: 24), threadsPerThreadgroup: MTLSize(width: 4, height: 4, depth: 4))
        encoder.endEncoding()
        noise = made
        return made
    }
}
