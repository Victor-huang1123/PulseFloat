import Metal
import PulseFloatCore
import simd

/// 直條：裝著發光氣體的玻璃管、峰值帽與倒影。
/// 大鼓推出一道由低音掃向高音的行進波：光竄上管子、柱子抬起、帽子被拋起，並甩出幾顆火花；
/// 高頻打擊只在柱頂擦出閃光。每種打擊各用一種動作，音樂再密也看得清楚。
@MainActor
final class BarsTheme: GPUTheme {
    struct Band: BitwiseCopyable {
        var shape = SIMD4<Float>(), state = SIMD4<Float>()
        var body = SIMD4<Float>(), hot = SIMD4<Float>(), wall = SIMD4<Float>(), deep = SIMD4<Float>(), glow = SIMD4<Float>()
        var place = SIMD4<Float>(), touch = SIMD4<Float>()
    }

    struct Uniforms: BitwiseCopyable {
        var view = SIMD4<Float>(), grid = SIMD4<Float>(), rail = SIMD4<Float>(), gas = SIMD4<Float>(), cap = SIMD4<Float>()
        var wave0 = SIMD4<Float>(), wave1 = SIMD4<Float>(), wave2 = SIMD4<Float>()
        var wave3 = SIMD4<Float>(), wave4 = SIMD4<Float>(), wave5 = SIMD4<Float>()
        var tail0 = SIMD4<Float>(), tail1 = SIMD4<Float>(), tail2 = SIMD4<Float>()
        var tail3 = SIMD4<Float>(), tail4 = SIMD4<Float>(), tail5 = SIMD4<Float>()
        var shock = SIMD4<Float>(), foot = SIMD4<Float>()
    }

    static let waveSlots: [WritableKeyPath<Uniforms, SIMD4<Float>>] = [\.wave0, \.wave1, \.wave2, \.wave3, \.wave4, \.wave5]
    static let tailSlots: [WritableKeyPath<Uniforms, SIMD4<Float>>] = [\.tail0, \.tail1, \.tail2, \.tail3, \.tail4, \.tail5]

    struct Mote: BitwiseCopyable {
        var a, b, c, hot, edge, glow: SIMD4<Float>
    }

    /// 高音柱峰值帽上的一個閃點。
    struct Twinkle {
        var band: Int
        var age: Float
        var life: Float
        var size: Float
    }

    /// 柱子的排列（pt）。`group` 個頻段合併成一柱。
    struct Grid {
        var left, pitch, barWidth: Float
        var count, group: Int
        var width: Float { pitch * Float(max(1, count)) }
        /// 第 index 柱在中央的哪一側、離多遠（-1...1）。
        func side(_ index: Int) -> Float { count > 1 ? ((Float(index) + 0.5) / Float(count) - 0.5) * 2 : 0 }
    }

    let context: GPUContext
    let glow: GlowPass
    let bandRing: GPURing
    let moteRing: GPURing
    var lightTexture: (any MTLTexture)?
    var haloTexture: (any MTLTexture)?

    var settings = SceneSettings()
    var colors = BarsPalette(.aurora)
    var beat = BeatField()
    var values: [Float] = []
    var peaks: [Float] = []
    var caps: [BarsCap] = []
    private var locator = BarsOriginLocator()
    private var kicks: [BarsKick] = []
    var waves: [BarsWave] = []
    var glints: [BarsGlint] = []
    /// 火花活在高 100 單位的空間裡（x 0 是最左柱的左緣、`stageWidth` 是最右柱的右緣），
    /// 繪製時才換算成 pt：update 不知道視窗尺寸。
    let sparks = SparkPool(capacity: 48)
    static let gravity: Float = 190
    /// 可用的火花額度：隨時間補充，鼓點密集時每一下就少甩幾顆。
    private var sparkBudget: Float = 0
    var drop = BarsDrop()
    var twinkles: [Twinkle] = []
    private var twinkleDebt: Float = 0
    /// 滑鼠撥動的弦；沒有人碰過時完全不運作。
    var touch = BarsTouch()
    private var pointer = PointerField()
    /// 最近一次畫出來的排列：要知道每一柱在哪裡，才知道滑鼠碰到哪幾柱。
    var layout: Grid?

    var bands: [Band] = []
    var motes: [Mote] = []
    /// `bands` 裡的顏色是哪一組設定算出來的。
    var toneCount = -1

    init(context: GPUContext) {
        self.context = context
        glow = GlowPass(context: context)
        bandRing = GPURing(device: context.device, label: "bars bands")
        moteRing = GPURing(device: context.device, label: "bars motes")
        kicks.reserveCapacity(6)
        waves.reserveCapacity(6)
        glints.reserveCapacity(6)
        twinkles.reserveCapacity(12)
        motes.reserveCapacity(512)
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

    func setPointer(_ pointer: PointerField) { self.pointer = pointer }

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
        if !pointer.isIdle || touch.isActive { updateTouch(step) }
        var moving = false
        var index = 0
        while index < count {
            values[index] = Self.settled(BeatField.sample(frame.values, index))
            peaks[index] = max(values[index], Self.settled(BeatField.sample(frame.peaks, index)))
            if touch.isActive {
                values[index] = max(values[index], touch.wires[index].rise.value)
                peaks[index] = max(peaks[index], touch.wires[index].crest)
            }
            caps[index].update(peak: peaks[index], dt: step)
            if !caps[index].isAtRest { moving = true }
            index += 1
        }
        locator.update(values, dt: step)
        updateKicks(step)
        updateGlints(step)
        updateTwinkles(step)
        sparks.update(dt: step, gravity: Self.gravity, drag: 0.5)
        isAtRest = beat.isAtRest && !drop.isActive && !moving && kicks.isEmpty && glints.isEmpty && sparks.isEmpty && twinkles.isEmpty && !touch.isActive
    }

    /// 爆點短片進行中撥得動，但不搶戲。
    private func updateTouch(_ dt: Float) {
        let size = pointer.size, rail = size.y * railFraction, tension = drop.isBursting ? 0.75 : 0.5 * drop.squeeze
        let grid = layout ?? Grid(left: size.x * 0.05, pitch: size.x * 0.9 / Float(max(1, caps.count)), barWidth: size.x * 0.65 / Float(max(1, caps.count)), count: caps.count, group: 1)
        let stage = BarsTouch.Stage(left: grid.left, pitch: grid.pitch / Float(grid.group), width: grid.width, rail: rail, maxHeight: size.y * heightFraction,
                                    gap: max(0.08 * grid.pitch, 0.8 * (grid.pitch - grid.barWidth)) / Float(grid.group),
                                    unit: min(1.8, max(0.9, (size.y / 155).squareRoot())), silence: 1 - BarsWave.smooth(0.03, 0.2, beat.activity),
                                    strength: (1 - tension) * settings.effects.amount.squareRoot())
        touch.update(pointer, stage: stage, dt: dt, caps: &caps)
        if let press = pointer.press, !pointer.calm { throwChips(at: (press.x - grid.left) / max(1, grid.width), height: rail - press.y, stage) }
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

    var railFraction: Float { settings.mirror ? 0.5 : (settings.reflection ? 0.74 : 0.88) }
    var heightFraction: Float { settings.mirror ? 0.38 : railFraction - 0.12 }
    var stageWidth: Float { 90 * Float(settings.aspect) }

    /// 按下時從手指下的柱頂（靜音時從手指下）濺出幾顆，往兩側散開。
    private func throwChips(at x: Float, height: Float, _ stage: BarsTouch.Stage) {
        let index = min(peaks.count - 1, max(0, Int(x * Float(peaks.count))))
        guard index >= 0 else { return }
        let top = max(peaks[index] * heightFraction * 100, min(0.8 * heightFraction, max(0.05, height / stage.maxHeight * heightFraction)) * 100)
        var left = Int((3.5 + 2.5 * settings.effects.amount) * stage.strength)
        while left > 0 {
            left -= 1
            let side: Float = left % 2 == 0 ? 1 : -1, rise = min(100 * railFraction - top - 3, sparks.random(9, 30))
            guard rise > 2 else { continue }
            let speed = (2 * Self.gravity * rise).squareRoot()
            sparks.emit(at: SIMD2(x * stageWidth + side * sparks.random(1, 6), 100 * railFraction - top), velocity: SIMD2(side * sparks.random(14, 62), -speed),
                        life: 1.9 * speed / Self.gravity, radius: sparks.random(1.6, 2.2), color: .one)
        }
    }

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
}
