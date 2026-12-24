import Foundation
import PulseFloatCore
import simd

/// 一次打擊留下的脈衝；主題用 `age` 推動波前、水滴、光環。
public struct BeatPulse: Sendable, Equatable {
    /// 打下後經過的秒數。
    public var age: Float = 0
    /// 強度 0...1（相對於最近幾秒最重的一下）；0 表示這一格沒有脈衝。
    public var strength: Float = 0
    /// 這一下固定的亂數 0...1（決定位置、方向）。
    public var seed: Float = 0

    public init(age: Float = 0, strength: Float = 0, seed: Float = 0) {
        self.age = age
        self.strength = strength
        self.seed = seed
    }

    /// 0...1 的進度（以 duration 秒為全長）；沒有脈衝或已結束時為 nil。
    public func progress(_ duration: Float) -> Float? {
        strength > 0 && duration > 0 && age < duration ? age / duration : nil
    }
}

/// 最近幾下打擊。滿了以後取代目前最不顯眼的一格（弱而且快結束的），重拍不會被密集的輕拍擠掉。
public struct BeatPulses: Sendable, Equatable {
    /// 順序不固定；strength 為 0 的是空格。
    public private(set) var slots: [BeatPulse]
    /// 脈衝的最長壽命（秒）。
    public let lifetime: Float

    init(count: Int, lifetime: Float) {
        slots = [BeatPulse](repeating: BeatPulse(), count: count)
        self.lifetime = lifetime
    }

    public var isEmpty: Bool {
        var index = 0
        while index < slots.count {
            if slots[index].strength > 0 { return false }
            index += 1
        }
        return true
    }

    mutating func advance(_ dt: Float) {
        var index = 0
        while index < slots.count {
            if slots[index].strength > 0 {
                slots[index].age += dt
                if slots[index].age >= lifetime { slots[index] = BeatPulse() }
            }
            index += 1
        }
    }

    mutating func insert(_ pulse: BeatPulse) {
        var target = 0, least = Float.infinity, index = 0
        while index < slots.count {
            let weight = slots[index].strength * (1 - slots[index].age / lifetime)
            if weight < least { least = weight; target = index }
            index += 1
        }
        if target < slots.count { slots[target] = pulse }
    }
}

/// 所有 Metal 主題共用的節拍狀態：清理過的音訊特徵、大鼓與高頻打擊的包絡和脈衝。
/// 打擊由 `DrumDetector` 直接從聲音樣本偵測，貝斯持續時 hi-hat 不會被當成大鼓；主題不必再自己猜。
/// 值型別；靜音後脈衝最長 `dropLifetime` 秒就清空，之後 `isAtRest` 為 true 且內容不再改變。
public struct BeatField: Sendable {
    public private(set) var time: Double = 0
    public private(set) var dt: Float = 0
    public private(set) var activity: Float = 0
    public private(set) var bass: Float = 0
    public private(set) var mid: Float = 0
    public private(set) var treble: Float = 0
    public private(set) var energy: Float = 0
    public private(set) var level: Float = 0
    public private(set) var centroid: Float = 0.5
    public private(set) var balance: Float = 0
    public private(set) var stereoWidth: Float = 0
    public private(set) var flux: Float = 0
    /// 起音包絡 0...1（任何樂器的起音）。
    public private(set) var onset: Float = 0
    /// 大鼓包絡 0...1：打下的那一幀跳到該下的強度，約 0.3 秒衰減。
    public private(set) var kick: Float = 0
    /// 高頻打擊包絡 0...1：小鼓、拍手、hi-hat 打下時跳起，約 0.15 秒衰減。
    public private(set) var snap: Float = 0
    /// 這一幀剛打下的大鼓（沒有時為 nil）。很重的貝斯起音也算，但強度通常只有大鼓的一半。
    public private(set) var kickHit: BeatPulse?
    /// 這一幀剛打下的小鼓、拍手或 hi-hat（沒有時為 nil）；可以與 `kickHit` 同時發生。
    public private(set) var snapHit: BeatPulse?
    /// 最近六下大鼓（1.6 秒內）。
    public private(set) var kicks = BeatPulses(count: 6, lifetime: 1.6)
    /// 最近六下高頻打擊（0.8 秒內）。
    public private(set) var snaps = BeatPulses(count: 6, lifetime: 0.8)
    /// 大鼓累計次數（決定每一下的變化）。
    public private(set) var kickCount = 0
    private var snapCount = 0
    private var dropCount = 0
    private var silent = true

    /// 這一幀剛發生的爆點（見 `AudioFeatures.drop`）；沒有時為 nil。
    public private(set) var dropHit: BeatPulse?
    /// 最近一次爆點，`age` 走到 `dropLifetime` 秒為止；沒有時 strength 為 0。
    public private(set) var drop = BeatPulse()
    /// 爆點之前累積的張力 0...1；平常是 0。
    public private(set) var tension: Float = 0
    /// 爆點的大場面最多演多久（秒）。
    public static let dropLifetime: Float = 2.4

    public init() {}

    /// 爆點的力道 0...1：偵測到的爆點都是 1，跳動力度調低時才變小。鏡頭的震動乘上它。
    public var dropPunch: Float { min(1, drop.strength / 0.8) }

    /// 這一幀大鼓的強度 0...1；沒有時為 0。
    public var kickNow: Float { kickHit?.strength ?? 0 }
    /// 這一幀高頻打擊的強度 0...1；沒有時為 0。
    public var snapNow: Float { snapHit?.strength ?? 0 }

    /// 所有包絡都回到 0、沒有脈衝，而且沒有聲音。
    public var isAtRest: Bool {
        silent && kick == 0 && snap == 0 && kickHit == nil && snapHit == nil && kicks.isEmpty && snaps.isEmpty
            && drop.strength == 0 && tension == 0
    }

    /// `time` 每六小時回到 0。
    private static let wrap = 21_600.0

    /// 跟著音訊時鐘轉的角度（弧度，0..<2π）。轉速取成六小時內整數圈，`time` 回到 0 時不會跳；慢速的漂移與擺動都用它。
    public func angle(_ speed: Double) -> Double {
        let turn = 2 * Double.pi / Self.wrap
        return (time * (speed / turn).rounded() * turn).truncatingRemainder(dividingBy: 2 * .pi)
    }

    /// 同一個時鐘的正弦波 -1...1。
    public func wave(_ speed: Double, _ phase: Double = 0) -> Float { Float(sin(angle(speed) + phase)) }

    /// 前進一幀；非有限值一律當成 0。
    public mutating func update(frame: SpectrumFrame, dt rawDT: Double) {
        let step = rawDT.isFinite ? Float(min(0.05, max(0, rawDT))) : 0
        let f = frame.features
        dt = step
        // Float 的 uniform 在六小時後仍有 2 ms 以下的解析度。
        time = f.time.isFinite ? f.time.truncatingRemainder(dividingBy: Self.wrap) : 0
        activity = Self.unit(f.activity)
        bass = Self.unit(f.bass)
        mid = Self.unit(f.mid)
        treble = Self.unit(f.treble)
        energy = Self.unit(f.energy)
        level = Self.unit(f.level)
        centroid = Self.unit(f.centroid)
        balance = f.balance.isFinite ? min(1, max(-1, f.balance)) : 0
        stereoWidth = Self.unit(f.stereoWidth)
        flux = Self.unit(f.flux)
        onset = Self.unit(f.onsetEnvelope)
        silent = frame.isVisuallySilent

        kick *= exp(-step / 0.11)
        if kick < 0.002 { kick = 0 }
        snap *= exp(-step / 0.055)
        if snap < 0.002 { snap = 0 }
        kicks.advance(step)
        snaps.advance(step)
        kickHit = nil
        snapHit = nil
        dropHit = nil
        tension = Self.unit(f.tension)
        if drop.strength > 0 {
            drop.age += step
            if drop.age >= Self.dropLifetime { drop = BeatPulse() }
        }
        guard activity > 0 else { return }
        let low = Self.unit(f.kick), high = Self.unit(f.snap), big = Self.unit(f.drop)
        if big > 0 {
            dropCount &+= 1
            drop = BeatPulse(strength: big, seed: Self.golden(dropCount))
            dropHit = drop
        }
        if low > 0 {
            kickCount &+= 1
            let pulse = BeatPulse(strength: low, seed: Self.golden(kickCount))
            kicks.insert(pulse)
            kickHit = pulse
            kick = max(kick, low)
        }
        if high > 0 {
            snapCount &+= 1
            let pulse = BeatPulse(strength: high, seed: Self.golden(snapCount))
            snaps.insert(pulse)
            snapHit = pulse
            snap = max(snap, high)
        }
    }

    /// 黃金比例序列 0...1：相鄰的值自然錯開，不會連續落在同一處。
    private static func golden(_ count: Int) -> Float {
        let value = Double(count) * 0.618_033_988_75
        return Float(value - value.rounded(.down))
    }

    /// 0...1，非有限值為 0。
    public static func unit(_ value: Float) -> Float { value.isFinite ? min(1, max(0, value)) : 0 }

    /// 陣列第 index 格的 0...1 值；超出範圍或非有限值為 0。
    public static func sample(_ values: [Float], _ index: Int) -> Float {
        index >= 0 && index < values.count ? unit(values[index]) : 0
    }

    /// 在 0...1 的頻率位置取樣（線性內插）；空陣列為 0。
    public static func sample(_ values: [Float], at position: Float) -> Float {
        guard values.count > 0 else { return 0 }
        let x = unit(position) * Float(values.count - 1)
        let i = Int(x)
        let a = sample(values, i), b = sample(values, min(values.count - 1, i + 1))
        return a + (b - a) * (x - Float(i))
    }

    /// 把任意頻段數重新取樣成 count 格中的第 index 格：頻段比格子多時取最大值，否則線性內插。
    public static func resample(_ values: [Float], _ index: Int, of count: Int) -> Float {
        guard !values.isEmpty, count > 0 else { return 0 }
        if values.count <= count { return sample(values, at: (Float(index) + 0.5) / Float(count)) }
        let first = index * values.count / count, end = max(first + 1, (index + 1) * values.count / count)
        var best: Float = 0
        var i = first
        while i < end {
            best = max(best, sample(values, i))
            i += 1
        }
        return best
    }

    /// 給 shader 用的 uniform。colors 是配色低／中／高（sRGB）。
    @MainActor
    public func uniforms(_ pass: GPUPass, colors: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>), amount: Float) -> GPUAudio {
        func pack(_ pulses: BeatPulses, _ i: Int) -> SIMD4<Float> {
            guard i < pulses.slots.count else { return .zero }
            let p = pulses.slots[i]
            return SIMD4(p.age, p.strength, 0, p.seed)
        }
        return GPUAudio(
            clock: SIMD4(Float(time), dt, activity, amount),
            bands: SIMD4(bass, mid, treble, energy),
            tone: SIMD4(level, centroid, balance, stereoWidth),
            beat: SIMD4(kick, onset, flux, snap),
            view: SIMD4(Float(pass.width), Float(pass.height), pass.scale, Float(pass.width) / Float(max(1, pass.height))),
            color0: SIMD4(colors.0, 1), color1: SIMD4(colors.1, 1), color2: SIMD4(colors.2, 1),
            kick0: pack(kicks, 0), kick1: pack(kicks, 1), kick2: pack(kicks, 2), kick3: pack(kicks, 3), kick4: pack(kicks, 4), kick5: pack(kicks, 5),
            snap0: pack(snaps, 0), snap1: pack(snaps, 1), snap2: pack(snaps, 2), snap3: pack(snaps, 3), snap4: pack(snaps, 4), snap5: pack(snaps, 5),
            drop: SIMD4(drop.age, drop.strength, tension, drop.seed))
    }
}

/// 與 MSL 的 `GPUAudio` 逐位元相同；說明見 `GPUShaders.common`。
public struct GPUAudio: BitwiseCopyable, Sendable {
    public var clock, bands, tone, beat, view: SIMD4<Float>
    public var color0, color1, color2: SIMD4<Float>
    public var kick0, kick1, kick2, kick3, kick4, kick5: SIMD4<Float>
    public var snap0, snap1, snap2, snap3, snap4, snap5: SIMD4<Float>
    public var drop: SIMD4<Float>
}

extension RGB {
    /// 0...1 的 sRGB 編碼值（給 Metal 用，不轉線性）。
    public var simd: SIMD3<Float> { SIMD3(Float(red), Float(green), Float(blue)) / 255 }
}

extension Palette {
    /// 低／中／高三個顏色（0...1 sRGB）。
    public var simd: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>) {
        (color(at: 0).simd, color(at: 0.5).simd, color(at: 1).simd)
    }

    /// 位置 0...1 的顏色（0...1 sRGB）。
    public func simd(at position: Float) -> SIMD3<Float> { color(at: Double(position)).simd }
}

/// 往白色提亮 amount（0...1）。
public func lifted(_ color: SIMD3<Float>, _ amount: Float) -> SIMD3<Float> {
    color + (SIMD3(repeating: 1) - color) * min(1, max(0, amount))
}

/// 指數趨近：time constant 分上升與下降（秒）；目標為 0 且夠小時歸零，保證靜音後會收斂。
public func approach(_ value: Float, _ target: Float, dt: Float, attack: Float, release: Float, snap: Float = 1e-3) -> Float {
    let tau = target > value ? attack : release
    let next = tau <= 0 ? target : value + (target - value) * (1 - exp(-dt / tau))
    guard next.isFinite else { return target.isFinite ? target : 0 }
    return abs(next - target) < snap ? target : next
}
