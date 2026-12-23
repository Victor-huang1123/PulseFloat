import Metal
import PulseFloatCore
import simd

/// 直條：裝著發光氣體的玻璃管、峰值帽與倒影。每次起音推出一道行進波，經過的柱子亮起並微微抬起；
/// 強拍拋起的峰值帽放手時掉出火花，高音柱頂有細小閃光。
@MainActor
final class BarsTheme: GPUTheme {
    private struct Band: BitwiseCopyable {
        var shape = SIMD4<Float>(), state = SIMD4<Float>()
        var body = SIMD4<Float>(), hot = SIMD4<Float>(), deep = SIMD4<Float>(), glow = SIMD4<Float>()
    }

    private struct Uniforms: BitwiseCopyable {
        var view = SIMD4<Float>(), grid = SIMD4<Float>(), rail = SIMD4<Float>(), gas = SIMD4<Float>()
        var wave0 = SIMD4<Float>(), wave1 = SIMD4<Float>(), wave2 = SIMD4<Float>()
        var wave3 = SIMD4<Float>(), wave4 = SIMD4<Float>(), wave5 = SIMD4<Float>()
        var tail0 = SIMD4<Float>(), tail1 = SIMD4<Float>(), tail2 = SIMD4<Float>()
        var tail3 = SIMD4<Float>(), tail4 = SIMD4<Float>(), tail5 = SIMD4<Float>()
    }

    private static let waveSlots: [WritableKeyPath<Uniforms, SIMD4<Float>>] = [\.wave0, \.wave1, \.wave2, \.wave3, \.wave4, \.wave5]
    private static let tailSlots: [WritableKeyPath<Uniforms, SIMD4<Float>>] = [\.tail0, \.tail1, \.tail2, \.tail3, \.tail4, \.tail5]

    private struct Mote: BitwiseCopyable {
        var a, b, color, glow: SIMD4<Float>
    }

    /// 高音柱峰值帽上的一個閃點。
    private struct Twinkle {
        var band: Int
        var age: Float
        var life: Float
        var size: Float
    }

    private let context: GPUContext
    private let glow: GlowPass
    private let bandRing: GPURing
    private let moteRing: GPURing
    private var lightTexture: (any MTLTexture)?

    private var settings = SceneSettings()
    private var colors = BarsPalette(.aurora)
    private var beat = BeatField()
    private var values: [Float] = []
    private var peaks: [Float] = []
    private var caps: [BarsCap] = []
    private var locator = BarsOriginLocator()
    private var pulses: [BarsPulse] = []
    private var waves: [BarsWave] = []
    /// 火花活在高 100 單位、寬 100 × 視窗寬高比的空間裡，繪製時才換算成 pt（update 不知道視窗尺寸）。
    private let sparks = SparkPool(capacity: 96)
    private var twinkles: [Twinkle] = []
    /// 可用的火花額度：隨時間補充，避免很多帽子同時放手時灑成一片。
    private var sparkBudget: Float = 0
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
        pulses.reserveCapacity(6)
        waves.reserveCapacity(6)
        twinkles.reserveCapacity(24)
        motes.reserveCapacity(220)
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

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        let step = beat.dt, count = frame.values.count
        if caps.count != count {
            caps = [BarsCap](repeating: BarsCap(), count: count)
            values = [Float](repeating: 0, count: count)
            peaks = values
            twinkles.removeAll(keepingCapacity: true)
        }
        let amount = settings.effects.amount
        sparkBudget = min(4 + 6 * amount, sparkBudget + step * 13 * amount * amount)
        var moving = false
        var index = 0
        while index < count {
            values[index] = Self.settled(BeatField.sample(frame.values, index))
            peaks[index] = max(values[index], Self.settled(BeatField.sample(frame.peaks, index)))
            if let push = caps[index].update(peak: peaks[index], dt: step) { shed(from: index, push: push) }
            if !caps[index].isAtRest { moving = true }
            index += 1
        }
        advancePulses(step)
        updateTwinkles(step)
        sparks.update(dt: step, gravity: 330, drag: 0.5, floor: railFraction * 100)
        isAtRest = beat.isAtRest && !moving && pulses.isEmpty && sparks.isEmpty && twinkles.isEmpty
    }

    /// 看不見的尾音直接歸零，靜音畫面才會逐像素相同。
    private static func settled(_ value: Float) -> Float { value < 2e-5 ? 0 : value }

    /// 打擊變成行進波；波走完就移除，最多同時六道。
    private func advancePulses(_ dt: Float) {
        locator.update(values, dt: dt)
        waves.removeAll(keepingCapacity: true)
        var index = 0
        while index < pulses.count {
            pulses[index].age += dt
            if !pulses[index].isReady, dt > 0 {
                pulses[index].isReady = true
                pulses[index].origin = locator.origin
                react(to: pulses[index])
            }
            if let wave = BarsWave.make(pulses[index], amount: settings.effects.amount) {
                waves.append(wave)
                index += 1
            } else if pulses[index].isReady {
                pulses.remove(at: index)
            } else {
                index += 1
            }
        }
        if let hit = beat.kickHit {
            let pulse = BarsPulse(strength: hit.strength, isKick: true, origin: 0, isReady: true)
            add(pulse)
            react(to: pulse)
        }
        if let hit = beat.snapHit { add(BarsPulse(strength: hit.strength, isKick: false, origin: 0.8, isReady: false)) }
    }

    /// 滿了就擠掉最舊的高頻打擊；大鼓的波一定走完全程。
    private func add(_ pulse: BarsPulse) {
        if pulses.count >= 6 { pulses.remove(at: pulses.firstIndex { !$0.isKick } ?? 0) }
        pulses.append(pulse)
    }

    private var railFraction: Float { settings.mirror ? 0.5 : (settings.reflection ? 0.74 : 0.88) }
    private var heightFraction: Float { settings.mirror ? 0.38 : railFraction - 0.12 }
    private var stageWidth: Float { 100 * Float(settings.aspect) }

    /// 柱子 index 頂端在火花空間裡的位置。
    private func crown(_ index: Int) -> SIMD2<Float> {
        let x = (0.05 + 0.9 * (Float(index) + 0.5) / Float(max(1, caps.count))) * stageWidth
        return SIMD2(x, 100 * (railFraction - peaks[index] * heightFraction) - 2)
    }

    private func color(at index: Int) -> SIMD3<Float> {
        colors.tones(at: caps.count > 1 ? Float(index) / Float(caps.count - 1) : 0).glow
    }

    /// 被強拍拋起的帽子放手：只有局部最高的帽子會掉火花。
    private func shed(from index: Int, push: Float) {
        guard push > 0.3, peaks[index] > 0.22, peaks[index] >= BeatField.sample(peaks, index - 1), sparkBudget >= 1 else { return }
        let amount = settings.effects.amount
        guard sparks.random() < push * 0.55 * amount else { return }
        let wanted = min(1 + Int(sparks.random() * 2.6 * min(1.2, push * amount)), Int(sparkBudget))
        sparkBudget -= Float(wanted)
        let origin = crown(index), tone = color(at: index)
        var made = 0
        while made < wanted {
            let side: Float = sparks.random() < 0.5 ? -1 : 1
            sparks.emit(at: origin, velocity: SIMD2(side * sparks.random(14, 46), -sparks.random(22, 58)), life: sparks.random(0.65, 1),
                        radius: sparks.random(0.6, 0.85), color: tone)
            made += 1
        }
    }

    /// 高頻打擊多點一些閃光，強的大鼓從最高的低音柱噴出幾顆火花。
    private func react(to strike: BarsPulse) {
        guard strike.isKick else {
            twinkleDebt += 3.6 * strike.strength * strike.origin * settings.effects.amount
            return
        }
        guard strike.strength > 0.35, !peaks.isEmpty else { return }
        let last = max(1, peaks.count / 4)
        var tallest = 0, index = 1
        while index < min(last, peaks.count) {
            if peaks[index] > peaks[tallest] { tallest = index }
            index += 1
        }
        guard peaks[tallest] > 0.3 else { return }
        let wanted = min(Int(1.2 + 3.2 * strike.strength * settings.effects.amount * settings.effects.amount), Int(sparkBudget))
        guard wanted > 0, settings.effects.amount > 0.7 || strike.strength > 0.8 else { return }
        sparkBudget -= Float(wanted)
        index = 0
        while index < wanted {
            let from = min(peaks.count - 1, max(0, tallest + Int(sparks.random(-3, 4))))
            sparks.emit(at: crown(from), velocity: SIMD2(sparks.random(-24, 52), -sparks.random(48, 88)), life: sparks.random(0.8, 1.15),
                        radius: sparks.random(0.7, 1), color: color(at: from))
            index += 1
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
        let treble = beat.treble * beat.treble
        twinkleDebt += treble * settings.effects.amount * 12 * dt
        while twinkleDebt >= 1 {
            twinkleDebt -= 1
            let band = min(count - 1, Int(Float(count) * sparks.random(0.58, 1)))
            guard twinkles.count < 24, values[band] > 0.1 else { continue }
            twinkles.append(Twinkle(band: band, age: 0, life: sparks.random(0.18, 0.38), size: sparks.random(6, 10.5)))
        }
    }

    // MARK: - 繪製

    func encode(_ pass: GPUPass) {
        let size = pass.size
        // 縮圖放不下所有柱子時，相鄰的合併成一柱（取最大值）。
        let room = max(1, Int(Float(pass.width) * 0.9 / (pass.isThumbnail ? 6 : 3.2)))
        let group = max(1, (values.count + room - 1) / room)
        let count = (values.count + group - 1) / group
        let pitch = size.x * 0.9 / Float(max(1, count))
        let barWidth = max(1 / pass.scale, pitch * (1 - Float(settings.barGap)))
        let maxHeight = size.y * heightFraction
        // 線條與帽子以 402×155 pt 為準，視窗放大時跟著變粗一點（不是等比）。
        let unit = min(1.8, max(0.9, (size.y / 155).squareRoot()))

        var uniforms = Uniforms()
        uniforms.view = SIMD4(size.x, size.y, pass.scale, 0.5 + 0.4 * settings.effects.amount)
        uniforms.grid = SIMD4(size.x * 0.05, pitch, barWidth, Float(count))
        uniforms.rail = SIMD4(size.y * railFraction, 0, settings.mirror ? 2 : (settings.reflection ? 1 : 0), pass.isThumbnail ? 0 : 1)
        uniforms.gas = SIMD4(Float(beat.time.truncatingRemainder(dividingBy: 1024)), beat.activity, pass.isThumbnail ? 1 : unit, 0)
        var index = 0
        while index < waves.count {
            let wave = waves[index]
            uniforms[keyPath: Self.waveSlots[index]] = SIMD4(wave.origin, wave.radius, wave.light, 0)
            uniforms[keyPath: Self.tailSlots[index]] = SIMD4(1 / wave.lead, 1 / wave.wake, wave.climb, 0)
            index += 1
        }

        fillBands(count: count, group: group, barWidth: barWidth, maxHeight: maxHeight, thumbnail: pass.isThumbnail)
        fillMotes(pass, count: count, group: group, pitch: pitch, maxHeight: maxHeight)
        // 沒有柱子時 shader 只畫基線，但仍要綁一個 buffer。
        let bandBuffer = bandRing.upload(bands.isEmpty ? [toned(Band(), at: 0.5)] : bands), moteBuffer = moteRing.upload(motes)

        let bloom = encodeLight(pass, uniforms: uniforms, bands: bandBuffer, motes: moteBuffer)
        guard let pipeline = context.renderPipeline(BarsShaders.source, fragment: "bars_main", format: pass.target.pixelFormat),
              let encoder = pass.encoder(label: "bars") else { return }
        encoder.setUniforms(uniforms, index: 0)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBuffer(bandBuffer, offset: 0, index: 1)
        encoder.setFragmentTexture(bloom, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        drawMotes(encoder, moteBuffer, fragment: "mote_main", format: pass.target.pixelFormat, blend: .premultiplied)
        encoder.endEncoding()
    }

    private func encodeLight(_ pass: GPUPass, uniforms: Uniforms, bands: (any MTLBuffer)?, motes: (any MTLBuffer)?) -> (any MTLTexture)? {
        let width = max(1, pass.width / 2), height = max(1, pass.height / 2)
        if lightTexture?.width != width || lightTexture?.height != height {
            lightTexture = context.texture(width: width, height: height, label: "bars light")
        }
        guard let lightTexture, let pipeline = context.renderPipeline(BarsShaders.source, fragment: "bars_light", format: .rgba16Float),
              let encoder = pass.encoder(to: lightTexture, label: "bars light") else { return nil }
        var half = uniforms
        half.view.z = pass.scale / 2
        encoder.setUniforms(half, index: 0)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBuffer(bands, offset: 0, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        drawMotes(encoder, motes, fragment: "mote_light", format: .rgba16Float, blend: .additive)
        encoder.endEncoding()
        let levels = pass.isThumbnail ? 3 : (settings.quality == .low ? 4 : (settings.quality == .high ? 6 : 5))
        return glow.blur(lightTexture, commandBuffer: pass.commandBuffer, levels: levels, spread: 0.55)
    }

    private func drawMotes(_ encoder: any MTLRenderCommandEncoder, _ buffer: (any MTLBuffer)?, fragment: String, format: MTLPixelFormat,
                           blend: GPUContext.Blend) {
        guard let buffer, !motes.isEmpty,
              let pipeline = context.renderPipeline(BarsShaders.source, vertex: "mote_vertex", fragment: fragment, format: format, blend: blend)
        else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(buffer, offset: 0, index: 1)
        encoder.setFragmentBuffer(buffer, offset: 0, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: motes.count)
    }

    private func toned(_ band: Band, at position: Float) -> Band {
        let tones = colors.tones(at: position)
        var band = band
        band.body = SIMD4(tones.body, 1)
        band.hot = SIMD4(tones.hot, 1)
        band.deep = SIMD4(tones.deep, 1)
        band.glow = SIMD4(tones.glow, 1)
        return band
    }

    private func fillBands(count: Int, group: Int, barWidth: Float, maxHeight: Float, thumbnail: Bool) {
        if toneCount != count {
            toneCount = count
            bands = [Band](repeating: Band(), count: count)
            var index = 0
            while index < count {
                bands[index] = toned(bands[index], at: count > 1 ? Float(index) / Float(count - 1) : 0)
                index += 1
            }
        }
        // 靜音時每柱縮成一顆小膠囊。
        let dot = min(max(1, barWidth), thumbnail ? 2 : 4.5)
        // 抬升與小跳可以用到上方留白的一半，越接近越壓縮，不會撞到視窗邊緣。
        let headroom = maxHeight / heightFraction * (thumbnail ? 0.03 : 0.055)
        let limited = { (height: Float) in height <= maxHeight ? height : maxHeight + headroom * (1 - exp((maxHeight - height) / headroom)) }
        var index = 0
        while index < count {
            var value: Float = 0, peak: Float = 0, hop: Float = 0, flare: Float = 0
            var source = index * group
            while source < min(values.count, (index + 1) * group) {
                value = max(value, values[source])
                peak = max(peak, peaks[source])
                hop = max(hop, caps[source].hop)
                flare = max(flare, caps[source].flare)
                source += 1
            }
            let x = (Float(index) + 0.5) / Float(count)
            var lift: Float = 0, bend: Float = 0
            var wave = 0
            while wave < waves.count {
                bend += waves[wave].lift(at: x)
                lift += waves[wave].lift(at: x, delay: waves[wave].climb)
                wave += 1
            }
            lift = min(1.6, max(-0.6, lift))
            bend = min(1.6, max(-0.6, bend))
            let raised = dot + value * (maxHeight - dot) + lift * 0.08 * maxHeight
            let height = max(dot * 0.75, limited(raised))
            let capLift = max(0, lift) * 0.1 * maxHeight + hop * maxHeight
            let cap = max(height, limited(dot + peak * (maxHeight - dot) + capLift)) + (thumbnail ? 1 : 2)
            bands[index].shape = SIMD4(height, cap, BarsWave.smooth(0.01, 0.045, peak), value * value)
            bands[index].state.x = bend * min(5, maxHeight * 0.024)
            bands[index].state.y = min(1, flare)
            index += 1
        }
    }

    private func fillMotes(_ pass: GPUPass, count: Int, group: Int, pitch: Float, maxHeight: Float) {
        motes.removeAll(keepingCapacity: true)
        guard !pass.isThumbnail else { return }
        let size = pass.size, unit = min(2, max(0.7, size.y / 155))
        let toPoints = SIMD2(size.x / stageWidth, size.y / 100), rail = size.y * railFraction
        var index = 0
        while index < sparks.sparks.count {
            let spark = sparks.sparks[index]
            let t = spark.life / spark.maxLife, fade = min(1, t * 2.4)
            let head = spark.position * toPoints, tail = head - spark.velocity * toPoints * 0.042
            let color = SIMD4(lifted(spark.color, 0.2 + 0.6 * t), 1), halo = SIMD4(spark.color, 1), radius = spark.radius * unit * (0.55 + 0.45 * t)
            motes.append(Mote(a: SIMD4(lowHalf: tail, highHalf: head), b: SIMD4(radius, fade, 0, 3.4 * t), color: color, glow: halo))
            if settings.mirror || settings.reflection {
                // 鏡像：下半部對稱；倒影：壓縮後淡淡一筆。
                let squash: Float = settings.mirror ? 1 : 0.42
                let near = max(0, 1 - (rail - head.y) / (0.3 * maxHeight)), dim = settings.mirror ? 1 : 0.4 * near
                let flip = { (p: SIMD2<Float>) in SIMD2(p.x, rail + (rail - p.y) * squash) }
                motes.append(Mote(a: SIMD4(lowHalf: flip(tail), highHalf: flip(head)), b: SIMD4(radius, fade * dim, 0, settings.mirror ? 3.4 * t : 0), color: color, glow: halo))
            }
            index += 1
        }
        index = 0
        while index < twinkles.count {
            let twinkle = twinkles[index], band = twinkle.band / group
            if band < count {
                let phase = twinkle.age / twinkle.life, bright = sin(phase * .pi)
                let x = size.x * 0.05 + (Float(band) + 0.5) * pitch, y = rail - bands[band].state.x - bands[band].shape.y - 2.5
                let color = simd_mix(bands[band].hot, SIMD4(repeating: 1), SIMD4(repeating: 0.6)), halo = bands[band].glow, radius = twinkle.size * unit * (0.7 + 0.5 * bright)
                motes.append(Mote(a: SIMD4(x, y, radius, 0), b: SIMD4(0, bright, 1, 2.2), color: color, glow: halo))
                if settings.mirror { motes.append(Mote(a: SIMD4(x, 2 * rail - y, radius, 0), b: SIMD4(0, bright, 1, 2.2), color: color, glow: halo)) }
            }
            index += 1
        }
    }
}
