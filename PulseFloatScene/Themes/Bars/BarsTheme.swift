import Metal
import PulseFloatCore
import simd

/// 直條：裝著發光氣體的玻璃管、峰值帽與倒影。
/// 大鼓推出一道由低音掃向高音的行進波：光竄上管子、柱子抬起、帽子被拋起，並甩出幾顆火花；
/// 高頻打擊只在柱頂擦出閃光。每種打擊各用一種動作，音樂再密也看得清楚。
@MainActor
final class BarsTheme: GPUTheme {
    private struct Band: BitwiseCopyable {
        var shape = SIMD4<Float>(), state = SIMD4<Float>()
        var body = SIMD4<Float>(), hot = SIMD4<Float>(), wall = SIMD4<Float>(), deep = SIMD4<Float>(), glow = SIMD4<Float>()
        var place = SIMD4<Float>()
    }

    private struct Uniforms: BitwiseCopyable {
        var view = SIMD4<Float>(), grid = SIMD4<Float>(), rail = SIMD4<Float>(), gas = SIMD4<Float>(), cap = SIMD4<Float>()
        var wave0 = SIMD4<Float>(), wave1 = SIMD4<Float>(), wave2 = SIMD4<Float>()
        var wave3 = SIMD4<Float>(), wave4 = SIMD4<Float>(), wave5 = SIMD4<Float>()
        var tail0 = SIMD4<Float>(), tail1 = SIMD4<Float>(), tail2 = SIMD4<Float>()
        var tail3 = SIMD4<Float>(), tail4 = SIMD4<Float>(), tail5 = SIMD4<Float>()
    }

    private static let waveSlots: [WritableKeyPath<Uniforms, SIMD4<Float>>] = [\.wave0, \.wave1, \.wave2, \.wave3, \.wave4, \.wave5]
    private static let tailSlots: [WritableKeyPath<Uniforms, SIMD4<Float>>] = [\.tail0, \.tail1, \.tail2, \.tail3, \.tail4, \.tail5]

    private struct Mote: BitwiseCopyable {
        var a, b, c, hot, edge, glow: SIMD4<Float>
    }

    /// 高音柱峰值帽上的一個閃點。
    private struct Twinkle {
        var band: Int
        var age: Float
        var life: Float
        var size: Float
    }

    /// 柱子的排列（pt）。`group` 個頻段合併成一柱。
    private struct Grid {
        var left, pitch, barWidth: Float
        var count, group: Int
        var width: Float { pitch * Float(max(1, count)) }
    }

    private let context: GPUContext
    private let glow: GlowPass
    private let bandRing: GPURing
    private let moteRing: GPURing
    private var lightTexture: (any MTLTexture)?
    private var haloTexture: (any MTLTexture)?

    private var settings = SceneSettings()
    private var colors = BarsPalette(.aurora)
    private var beat = BeatField()
    private var values: [Float] = []
    private var peaks: [Float] = []
    private var caps: [BarsCap] = []
    private var locator = BarsOriginLocator()
    private var kicks: [BarsKick] = []
    private var waves: [BarsWave] = []
    private var glints: [BarsGlint] = []
    /// 火花活在高 100 單位的空間裡（x 0 是最左柱的左緣、`stageWidth` 是最右柱的右緣），
    /// 繪製時才換算成 pt：update 不知道視窗尺寸。
    private let sparks = SparkPool(capacity: 48)
    private static let gravity: Float = 190
    /// 可用的火花額度：隨時間補充，鼓點密集時每一下就少甩幾顆。
    private var sparkBudget: Float = 0
    private var drop = BarsDrop()
    private var twinkles: [Twinkle] = []
    private var twinkleDebt: Float = 0

    private var bands: [Band] = []
    private var motes: [Mote] = []
    /// `bands` 裡的顏色是哪一組設定算出來的。
    private var toneCount = -1

    init(context: GPUContext) {
        self.context = context
        glow = GlowPass(context: context)
        bandRing = GPURing(device: context.device, label: "bars bands")
        moteRing = GPURing(device: context.device, label: "bars motes")
        kicks.reserveCapacity(6)
        waves.reserveCapacity(6)
        glints.reserveCapacity(6)
        twinkles.reserveCapacity(12)
        motes.reserveCapacity(300)
    }

    func apply(_ settings: SceneSettings) {
        if settings.palette != self.settings.palette || toneCount < 0 {
            colors = BarsPalette(settings.palette)
            toneCount = -1
        }
        self.settings = settings
    }

    // MARK: - 狀態

    private(set) var isAtRest = false
    var ownsDrop: Bool { true }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        drop.update(beat, amount: settings.effects.amount)
        let step = beat.dt, count = frame.values.count
        if caps.count != count {
            caps = [BarsCap](repeating: BarsCap(), count: count)
            values = [Float](repeating: 0, count: count)
            peaks = values
            twinkles.removeAll(keepingCapacity: true)
        }
        var moving = false
        var index = 0
        while index < count {
            values[index] = Self.settled(BeatField.sample(frame.values, index))
            peaks[index] = max(values[index], Self.settled(BeatField.sample(frame.peaks, index)))
            caps[index].update(peak: peaks[index], dt: step)
            if !caps[index].isAtRest { moving = true }
            index += 1
        }
        locator.update(values, dt: step)
        updateKicks(step)
        updateGlints(step)
        updateTwinkles(step)
        sparks.update(dt: step, gravity: Self.gravity, drag: 0.5)
        isAtRest = beat.isAtRest && !drop.isActive && !moving && kicks.isEmpty && glints.isEmpty && sparks.isEmpty && twinkles.isEmpty
    }

    /// 看不見的尾音直接歸零，靜音畫面才會逐像素相同。
    private static func settled(_ value: Float) -> Float { value < 2e-5 ? 0 : value }

    private func updateKicks(_ dt: Float) {
        let amount = settings.effects.amount
        sparkBudget = min(3 * amount, sparkBudget + dt * 5 * amount * amount)
        // 爆點的那一下由中央往兩側的光波代替。
        if let hit = beat.kickHit, beat.dropHit == nil {
            if kicks.count >= 6 { kicks.removeFirst() }
            var kick = BarsKick(strength: hit.strength)
            // 火花只留給真正的大鼓。
            let force = BarsWave.force(hit.strength)
            if force > 0.5 {
                kick.embers = min(Int((0.6 + 2.4 * amount) * force), Int(sparkBudget))
                kick.nextEmber = sparks.random(0.03, 0.1)
                sparkBudget -= Float(kick.embers)
            }
            kicks.append(kick)
        }
        waves.removeAll(keepingCapacity: true)
        var index = 0
        while index < kicks.count {
            let before = BarsWave.front(kicks[index].age)
            kicks[index].age += dt
            guard let wave = BarsWave(age: kicks[index].age, strength: kicks[index].strength, amount: amount) else {
                kicks.remove(at: index)
                continue
            }
            waves.append(wave)
            tossCaps(wave, from: before)
            while kicks[index].embers > 0, wave.front > kicks[index].nextEmber {
                throwEmber(at: kicks[index].nextEmber)
                kicks[index].embers -= 1
                kicks[index].nextEmber += sparks.random(0.05, 0.16)
            }
            index += 1
        }
    }

    /// 波峰這一幀走過的柱子，把帽子拋起來；帽子落下得比波慢，波後面就拖著一道弧。
    private func tossCaps(_ wave: BarsWave, from before: Float) {
        let velocity = 1.1 * wave.lift.squareRoot()
        var index = 0
        while index < caps.count {
            let reached = (Float(index) + 0.5) / Float(caps.count) + BarsWave.slant * peaks[index]
            if reached > before, reached <= wave.front, peaks[index] > 0.02 { caps[index].toss(velocity) }
            index += 1
        }
    }

    private func updateGlints(_ dt: Float) {
        var index = 0
        while index < glints.count {
            glints[index].age += dt
            if glints[index].origin == nil, dt > 0 {
                let origin = locator.origin, strength = glints[index].strength
                glints[index].origin = origin
                twinkleDebt += 1.2 * strength * settings.effects.amount
                var band = 0
                while band < caps.count {
                    let d = ((Float(band) + 0.5) / Float(caps.count) - origin) / 0.09
                    if abs(d) < 2, peaks[band] > 0.02 { caps[band].toss(0.55 * strength * settings.effects.amount.squareRoot() * exp(-d * d)) }
                    band += 1
                }
            }
            if glints[index].age < BarsGlint.duration { index += 1 } else { glints.remove(at: index) }
        }
        if let hit = beat.snapHit {
            if glints.count >= 6 { glints.removeFirst() }
            glints.append(BarsGlint(strength: hit.strength, seed: hit.seed))
        }
    }

    private func updateTwinkles(_ dt: Float) {
        var index = 0
        while index < twinkles.count {
            twinkles[index].age += dt
            if twinkles[index].age >= twinkles[index].life {
                twinkles.swapAt(index, twinkles.count - 1)
                twinkles.removeLast()
                continue
            }
            index += 1
        }
        let count = values.count
        guard count > 3, beat.activity > 0.1 else { twinkleDebt = 0; return }
        twinkleDebt += beat.treble * beat.treble * settings.effects.amount * 5 * dt
        while twinkleDebt >= 1 {
            twinkleDebt -= 1
            let band = min(count - 1, Int(Float(count) * sparks.random(0.55, 1)))
            guard twinkles.count < 12, values[band] > 0.1 else { continue }
            twinkles.append(Twinkle(band: band, age: 0, life: sparks.random(0.2, 0.4), size: sparks.random(6, 10.5)))
        }
    }

    // MARK: - 火花

    private var railFraction: Float { settings.mirror ? 0.5 : (settings.reflection ? 0.74 : 0.88) }
    private var heightFraction: Float { settings.mirror ? 0.38 : railFraction - 0.12 }
    private var stageWidth: Float { 90 * Float(settings.aspect) }

    /// 從 x（0...1）處的峰值帽拋出一顆：飛過柱頂、畫一道弧線，回到柱頂前熄滅。
    private func throwEmber(at x: Float) {
        guard !peaks.isEmpty else { return }
        let index = min(peaks.count - 1, Int(x * Float(peaks.count)))
        guard peaks[index] > 0.12 else { return }
        // 不論柱子多高，弧頂都落在視窗上緣的留白裡；柱子矮時弧線最多 32 單位高。
        let crown = 100 * (railFraction - peaks[index] * heightFraction) - 2
        let rise = max(6, crown - max(sparks.random(4, 9), crown - 32))
        // 上方沒多少空間時就飛得平一點、快一點。
        let speed = (2 * Self.gravity * rise).squareRoot(), flat = 1 + 0.5 * BarsWave.smooth(20, 6, rise)
        let drift = sparks.random() < 0.8 ? sparks.random(38, 84) * flat : -sparks.random(16, 44)
        sparks.emit(at: SIMD2(x * stageWidth, crown), velocity: SIMD2(drift, -speed), life: 2 * speed / Self.gravity * sparks.random(0.95, 1.15),
                    radius: sparks.random(1.7, 2.3), color: .one)
    }

    // MARK: - 繪製

    /// 間距與柱寬對齊整數像素，每一柱的邊緣和管壁才會一樣銳利；視窗很小、對齊會讓整排縮窄一成以上時就不對齊。
    private func makeGrid(_ pass: GPUPass) -> Grid {
        // 縮圖放不下所有柱子時，相鄰的合併成一柱（取最大值）。
        let room = max(1, Int(Float(pass.width) * 0.9 / (pass.isThumbnail ? 6 : 3.2)))
        let group = max(1, (values.count + room - 1) / room), count = (values.count + group - 1) / group
        let slots = Float(max(1, count)), wanted = Float(pass.width) * 0.9 / slots, whole = wanted.rounded(.down)
        let isAligned = whole >= 3 && whole >= wanted * 0.9
        let pitch = isAligned ? whole : wanted
        var bar = max(1, pitch * (1 - Float(settings.barGap))), left = (Float(pass.width) - pitch * slots) / 2
        if isAligned {
            bar = min(whole - 1, bar.rounded())
            left = left.rounded(.down) + ((whole - bar).truncatingRemainder(dividingBy: 2) == 0 ? 0 : 0.5)
        }
        return Grid(left: left / pass.scale, pitch: pitch / pass.scale, barWidth: bar / pass.scale, count: count, group: group)
    }

    func encode(_ pass: GPUPass) {
        // 縮圖的帽子相對較厚，上方多留一點。
        let size = pass.size, grid = makeGrid(pass), maxHeight = size.y * heightFraction * (pass.isThumbnail ? 0.9 : 1)
        // 線條與帽子以 402×155 pt 為準，視窗放大時跟著變粗一點（不是等比）。
        let unit = pass.isThumbnail ? 1 : min(1.8, max(0.9, (size.y / 155).squareRoot()))
        let rail = (size.y * railFraction * pass.scale).rounded() / pass.scale
        // 帽子要維持扁平：柱子很細時跟著變薄，不然會變成一顆圓點。
        let cap = pass.isThumbnail ? 1.5 : min(2.5 * unit, max(1.2, 0.62 * grid.barWidth))

        var uniforms = Uniforms()
        let light = lightQuality(pass)
        uniforms.view = SIMD4(size.x, size.y, pass.scale, (0.5 + 0.4 * settings.effects.amount) * light.gain)
        uniforms.grid = SIMD4(grid.left, grid.pitch, grid.barWidth, Float(grid.count))
        uniforms.rail = SIMD4(rail, maxHeight, settings.mirror ? 2 : (settings.reflection ? 1 : 0), pass.isThumbnail ? 0 : 1)
        uniforms.gas = SIMD4(Float(beat.time), beat.activity, unit, Float(waves.count))
        let burst = drop.wave
        uniforms.cap = SIMD4(cap, burst.x, burst.y, 0)
        var index = 0
        while index < waves.count {
            let wave = waves[index]
            uniforms[keyPath: Self.waveSlots[index]] = SIMD4(wave.front, wave.light, wave.climb, 0)
            uniforms[keyPath: Self.tailSlots[index]] = SIMD4(1 / wave.lead, 1 / wave.trail, BarsWave.slant, 0)
            index += 1
        }

        fillBands(grid, maxHeight: maxHeight, thumbnail: pass.isThumbnail)
        fillMotes(pass, grid, rail: rail, cap: cap)
        // 沒有柱子時 shader 只畫基線，但仍要綁一個 buffer。
        let bandBuffer = bandRing.upload(bands.isEmpty ? [toned(Band(), at: 0.5)] : bands), moteBuffer = moteRing.upload(motes)

        let bloom = encodeLight(pass, light, uniforms: uniforms, bands: bandBuffer, motes: moteBuffer)
        guard let pipeline = context.renderPipeline(BarsShaders.source, fragment: "bars_main_\(settings.quality.rawValue)\(variant)", format: pass.target.pixelFormat),
              let encoder = pass.encoder(label: "bars") else { return }
        encoder.setUniforms(uniforms, index: 0)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBuffer(bandBuffer, offset: 0, index: 1)
        encoder.setFragmentTexture(bloom, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        drawMotes(encoder, moteBuffer, fragment: "mote_main", format: pass.target.pixelFormat, blend: .premultiplied)
        encoder.endEncoding()
    }

    /// 光暈來源的精細程度。低畫質用八分之一解析度、一個 pass 的光暈（render pass 的數量才是 GPU 成本的大宗）；
    /// 高畫質用完整解析度，亮邊旁多一圈細而乾淨的光。gain 讓三種畫質的光暈總量相近。
    private struct LightQuality {
        var divisor: Int, levels: Int, spread: Float, gain: Float
    }

    private func lightQuality(_ pass: GPUPass) -> LightQuality {
        if pass.isThumbnail { return LightQuality(divisor: 2, levels: 3, spread: 0.55, gain: 1) }
        return switch settings.quality {
        case .low: LightQuality(divisor: 8, levels: 0, spread: 0, gain: 1)
        case .medium: LightQuality(divisor: 2, levels: 5, spread: 0.55, gain: 1)
        case .high: LightQuality(divisor: 1, levels: 7, spread: 0.72, gain: 0.8)
        }
    }

    /// 柱子離開等距的位置時用另一組 shader；平常的那一組完全不受影響。
    private var variant: String { drop.isActive ? "_drop" : "" }

    private func encodeLight(_ pass: GPUPass, _ quality: LightQuality, uniforms: Uniforms, bands: (any MTLBuffer)?,
                             motes: (any MTLBuffer)?) -> (any MTLTexture)? {
        let width = max(1, pass.width / quality.divisor), height = max(1, pass.height / quality.divisor)
        if lightTexture?.width != width || lightTexture?.height != height {
            lightTexture = context.texture(width: width, height: height, label: "bars light")
            haloTexture = nil
        }
        guard let lightTexture, let pipeline = context.renderPipeline(BarsShaders.source, fragment: "bars_light\(variant)", format: .rgba16Float),
              let encoder = pass.encoder(to: lightTexture, label: "bars light") else { return nil }
        var small = uniforms
        small.view.z = pass.scale / Float(quality.divisor)
        encoder.setUniforms(small, index: 0)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBuffer(bands, offset: 0, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        drawMotes(encoder, motes, fragment: "mote_light", format: .rgba16Float, blend: .additive)
        encoder.endEncoding()
        guard quality.levels == 0 else {
            return glow.blur(lightTexture, commandBuffer: pass.commandBuffer, levels: quality.levels, spread: quality.spread)
        }
        if haloTexture == nil { haloTexture = context.texture(width: width, height: height, label: "bars halo") }
        guard let haloTexture else { return nil }
        pass.fullscreen(context.renderPipeline(BarsShaders.source, fragment: "bars_halo", format: .rgba16Float), to: haloTexture, label: "bars halo") {
            $0.setFragmentTexture(lightTexture, index: 0)
        }
        return haloTexture
    }

    private func drawMotes(_ encoder: any MTLRenderCommandEncoder, _ buffer: (any MTLBuffer)?, fragment: String, format: MTLPixelFormat,
                           blend: GPUContext.Blend) {
        guard let buffer, !motes.isEmpty,
              let pipeline = context.renderPipeline(BarsShaders.source, vertex: "mote_vertex", fragment: fragment, format: format, blend: blend)
        else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(buffer, offset: 0, index: 1)
        encoder.setFragmentBuffer(buffer, offset: 0, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 18, instanceCount: motes.count)
    }

    private func toned(_ band: Band, at position: Float) -> Band {
        let tones = colors.tones(at: position)
        var band = band
        band.body = SIMD4(tones.body, 1)
        band.hot = SIMD4(tones.hot, 1)
        band.wall = SIMD4(tones.wall, colors.isNeutral ? 1 : 0)
        band.deep = SIMD4(tones.deep, 1)
        band.glow = SIMD4(tones.glow, 1)
        return band
    }

    private func fillBands(_ grid: Grid, maxHeight: Float, thumbnail: Bool) {
        let count = grid.count
        if toneCount != count {
            toneCount = count
            bands = [Band](repeating: Band(), count: count)
            var index = 0
            while index < count {
                bands[index] = toned(bands[index], at: count > 1 ? Float(index) / Float(count - 1) : 0)
                index += 1
            }
        }
        // 靜音時每柱縮成一顆小圓珠。
        let dot = min(grid.barWidth, thumbnail ? 2 : 4.5)
        // 抬升與小跳可以用到上方留白的一半，越接近越壓縮，不會撞到視窗邊緣。
        let headroom = maxHeight / heightFraction * (thumbnail ? 0.03 : 0.055)
        let limited = { (height: Float) in height <= maxHeight ? height : maxHeight + headroom * (1 - exp((maxHeight - height) / headroom)) }
        var index = 0
        while index < count {
            var value: Float = 0, peak: Float = 0, hop: Float = 0, flare: Float = 0
            var source = index * grid.group
            while source < min(values.count, (index + 1) * grid.group) {
                value = max(value, values[source])
                peak = max(peak, peaks[source])
                hop = max(hop, caps[source].hop)
                flare = max(flare, caps[source].flare)
                source += 1
            }
            let x = (Float(index) + 0.5) / Float(count)
            var lift: Float = 0, bend: Float = 0, glint: Float = 0
            var item = 0
            while item < waves.count {
                bend += waves[item].lift(at: x)
                lift += waves[item].lift(at: x, delay: BarsWave.slant * value)
                item += 1
            }
            item = 0
            while item < glints.count {
                glint += glints[item].light(at: x, index: index)
                item += 1
            }
            lift = min(1.6, max(-0.6, lift))
            bend = min(1.6, max(-0.6, bend))
            let side = count > 1 ? (x - 0.5) * 2 : 0, home = grid.left + (Float(index) + 0.5) * grid.pitch
            bands[index].place = SIMD4(home, grid.barWidth, 0, 0)
            if drop.isActive {
                let scale = drop.height(abs(side))
                (value, peak) = (value * scale, peak * scale)
                bend += drop.bend(abs(side))
            }
            let height = max(dot * 0.75, limited(dot + value * (maxHeight - dot) + lift * 0.08 * maxHeight))
            var cap = max(height, limited(dot + peak * (maxHeight - dot) + (max(0, lift) * 0.05 + hop) * maxHeight)) + (thumbnail ? 1 : 2)
            bands[index].shape = SIMD4(height, cap, BarsWave.smooth(0.01, 0.045, peak), value * value)
            if drop.isActive {
                cap += (height + (thumbnail ? 1 : 2) - cap) * drop.sink
                bands[index].shape.y = cap
                if !thumbnail, drop.isAirborne(index, side: side) { bands[index].shape.z = 0 }
                place(index, side: side, home: home, grid)
            }
            bands[index].state = SIMD4(bend * min(5, maxHeight * 0.024), min(1, flare), min(1, glint * settings.effects.amount.squareRoot()), 0)
            index += 1
        }
    }

    private func fillMotes(_ pass: GPUPass, _ grid: Grid, rail: Float, cap: Float) {
        motes.removeAll(keepingCapacity: true)
        guard !pass.isThumbnail, grid.count > 0 else { return }
        let size = pass.size, unit = min(2, max(0.7, size.y / 155))
        // 柱子收攏時火花也跟著擠在一起。
        let stage = grid.width * drop.spread(1), left = grid.left + (grid.width - stage) / 2, step = stage / Float(grid.count)
        let toPoints = SIMD2(stage / stageWidth, size.y / 100)
        var index = 0
        while index < sparks.sparks.count {
            let spark = sparks.sparks[index], t = spark.life / spark.maxLife
            let head = SIMD2(left, 0) + spark.position * toPoints, velocity = spark.velocity * toPoints
            // 落到柱頂附近就熄掉，不會糊在柱子上。
            let under = min(grid.count - 1, max(0, Int((head.x - left) / step)))
            let clear = BarsWave.smooth(0, 5 * unit, rail - bands[under].shape.y - 2 - head.y)
            let bright = clear * BarsWave.smooth(0, 0.45, t), radius = spark.radius * unit * (0.5 + 0.5 * t)
            let trail = min(0.13, spark.maxLife - spark.life)
            add(Mote(a: SIMD4(lowHalf: head, highHalf: velocity), b: SIMD4(radius, bright, 0, 1.5 + 2.5 * t), c: SIMD4(trail, Self.gravity * toPoints.y, 0.4 + 0.6 * t, 0),
                     hot: SIMD4(repeating: 1), edge: bands[under].wall, glow: bands[under].glow), rail: rail)
            index += 1
        }
        index = 0
        while index < twinkles.count {
            let twinkle = twinkles[index], band = twinkle.band / grid.group
            if band < grid.count {
                let bright = sin(twinkle.age / twinkle.life * .pi), radius = twinkle.size * unit * (0.7 + 0.5 * bright)
                let center = SIMD2(bands[band].place.x, rail - bands[band].state.x - bands[band].shape.y - 1.5 - 0.5 * cap)
                add(Mote(a: SIMD4(lowHalf: center, highHalf: .zero), b: SIMD4(radius, bright, 1, 2.2), c: .zero,
                         hot: SIMD4(repeating: 1), edge: bands[band].glow, glow: bands[band].glow), rail: rail)
            }
            index += 1
        }
        if drop.strength > 0 { fillComets(size, grid, rail: rail, cap: cap, unit: unit) }
    }

    /// 鏡像模式下半部也畫一份。
    private func add(_ mote: Mote, rail: Float) {
        motes.append(mote)
        guard settings.mirror else { return }
        var below = mote
        below.a.y = 2 * rail - mote.a.y
        below.a.w = -mote.a.w
        below.c.y = -mote.c.y
        motes.append(below)
    }

    // MARK: - 爆點

    /// 張力與爆點期間每柱自己的位置、寬度、拖在後面的光與熱度。
    private func place(_ index: Int, side: Float, home: Float, _ grid: Grid) {
        let d = abs(side), center = grid.left + 0.5 * grid.width, spread = drop.spread(d)
        var x = center + (home - center) * spread + drop.tremble(index, beat: beat)
        // 外側的柱子飛得慢，中央的追上來時仍保留一點間距、順序不變。
        if index > 0 { x = max(x, bands[index - 1].place.x + 0.25 * grid.pitch) }
        bands[index].place = SIMD4(x, max(0.6, grid.barWidth * min(1, spread)), (side < 0 ? -1 : 1) * drop.trail(d, reach: 0.5 * grid.width), drop.heat(d))
    }

    private func fillComets(_ size: SIMD2<Float>, _ grid: Grid, rail: Float, cap: Float, unit: Float) {
        let center = grid.left + 0.5 * grid.width, sky = SIMD2(0.07, 0.4) * size.y * (settings.mirror ? 0.6 : 1)
        var index = 0, under = 0
        while index < grid.count {
            let band = bands[index], side = grid.count > 1 ? ((Float(index) + 0.5) / Float(grid.count) - 0.5) * 2 : 0
            let top = rail - band.state.x - band.shape.y - 1.5 - 0.5 * cap, home = grid.left + (Float(index) + 0.5) * grid.pitch
            if let comet = drop.comet(index, side: side, cap: top, center: center, home: home, sky: sky) {
                // 柱子已經往外飛、彗星還在路上：從別的柱子後面冒出來才亮，不會糊在柱身上。
                while under < grid.count - 1, bands[under + 1].place.x < comet.position.x { under += 1 }
                while under > 0, bands[under].place.x > comet.position.x { under -= 1 }
                let roof = rail - max(bands[under].shape.x, bands[min(grid.count - 1, under + 1)].shape.x)
                let radius = 1.6 * unit * comet.size, light = comet.light * BarsWave.smooth(-1, 10 * unit, roof - comet.position.y)
                let mote = Mote(a: SIMD4(lowHalf: comet.position, highHalf: comet.velocity), b: SIMD4(radius, light, 0.25, 2.8),
                                c: SIMD4(comet.trail, comet.pull.y, 1, comet.pull.x), hot: SIMD4(repeating: 1), edge: band.wall, glow: band.glow)
                add(mote, rail: rail)
                if settings.reflection, !settings.mirror {
                    // 地板上壓扁的映像。
                    var image = mote
                    image.a.y = rail + 0.4 * (rail - mote.a.y)
                    image.a.w = -0.4 * mote.a.w
                    image.c.y = -0.4 * mote.c.y
                    image.b.y = 0.22 * mote.b.y * (1 - BarsWave.smooth(0.3 * size.y, 0.6 * size.y, rail - mote.a.y) * 0.7)
                    image.b.w = 0.8
                    motes.append(image)
                }
            } else if let t = drop.landing(index, side: side), band.shape.z > 0 {
                let bright = (1 - t) * (1 - t) * drop.strength
                add(Mote(a: SIMD4(band.place.x, top, 0, 0), b: SIMD4((5 + 7 * t) * unit, bright, 1, 2.2), c: .zero,
                         hot: SIMD4(repeating: 1), edge: band.glow, glow: band.glow), rail: rail)
            }
            index += 1
        }
    }
}
