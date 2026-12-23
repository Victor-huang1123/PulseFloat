import Foundation
import PulseFloatCore
import simd

/// 一次起音留下的脈衝；主題用 `age` 推動波前、水滴、光環。
public struct BeatPulse: Sendable, Equatable {
    /// 起音後經過的秒數。
    public var age: Float = 0
    /// 強度 0...1；0 表示這一格沒有脈衝。
    public var strength: Float = 0
    /// 低頻成分：1 是大鼓、0 是 hi-hat。
    public var lowness: Float = 0
    /// 這次起音固定的亂數 0...1（決定位置、方向）。
    public var seed: Float = 0

    /// 0...1 的進度（以 duration 秒為全長）；沒有脈衝或已結束時為 nil。
    public func progress(_ duration: Float) -> Float? {
        strength > 0 && duration > 0 && age < duration ? age / duration : nil
    }
}

/// 所有 Metal 主題共用的節拍狀態：清理過的音訊特徵、鼓點包絡與最近六次起音。
/// 值型別；靜音後 `BeatPulse` 最長 1.6 秒就清空，之後 `isAtRest` 為 true 且內容不再改變。
public struct BeatField: Sendable {
    /// 脈衝的最長壽命（秒）。
    public static let pulseLifetime: Float = 1.6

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
    /// 起音包絡 0...1（任何起音）。
    public private(set) var onset: Float = 0
    /// 鼓點包絡 0...1：以低頻為主的起音立即跳起，約 0.3 秒衰減。
    public private(set) var kick: Float = 0
    /// 這一幀剛發生的起音（沒有時為 nil）；用來噴火花、滴墨水。
    public private(set) var strike: BeatPulse?
    /// 最近六次起音，順序不固定；strength 為 0 的是空格。
    public private(set) var pulses = [BeatPulse](repeating: BeatPulse(), count: 6)
    private var nextPulse = 0
    private var count = 0
    private var silent = true

    public init() {}

    /// 所有包絡都回到 0、沒有脈衝，而且沒有聲音。
    public var isAtRest: Bool {
        guard silent, kick == 0, strike == nil else { return false }
        var index = 0
        while index < pulses.count {
            if pulses[index].strength > 0 { return false }
            index += 1
        }
        return true
    }

    /// 前進一幀；非有限值一律當成 0。
    public mutating func update(frame: SpectrumFrame, dt rawDT: Double) {
        let step = rawDT.isFinite ? Float(min(0.05, max(0, rawDT))) : 0
        let f = frame.features
        dt = step
        // Float 的 uniform 在六小時後仍有 2 ms 以下的解析度。
        time = f.time.isFinite ? f.time.truncatingRemainder(dividingBy: 21_600) : 0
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

        strike = nil
        kick *= exp(-step / 0.11)
        if kick < 0.002 { kick = 0 }
        var index = 0
        while index < pulses.count {
            if pulses[index].strength > 0 {
                pulses[index].age += step
                if pulses[index].age >= Self.pulseLifetime { pulses[index] = BeatPulse() }
            }
            index += 1
        }
        if f.onset, activity > 0 {
            count &+= 1
            // 低頻成分：bass 相對 treble 的比重。
            let low = Self.unit((bass - 0.55 * treble) * 1.5)
            var seed = Float(count) * 0.618_034
            seed -= seed.rounded(.down)
            let pulse = BeatPulse(age: 0, strength: max(0.15, onset), lowness: low, seed: seed)
            pulses[nextPulse] = pulse
            nextPulse = (nextPulse + 1) % pulses.count
            strike = pulse
            kick = max(kick, min(1, (0.35 + 0.65 * low) * (0.4 + 0.6 * pulse.strength)))
        }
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

    /// 給 shader 用的 uniform。colors 是配色低／中／高（sRGB）。
    @MainActor
    public func uniforms(_ pass: GPUPass, colors: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>), effects: EffectLevel) -> GPUAudio {
        func pulse(_ i: Int) -> SIMD4<Float> {
            let p = pulses[i]
            return SIMD4(p.age, p.strength, p.lowness, p.seed)
        }
        return GPUAudio(
            clock: SIMD4(Float(time), dt, activity, effects.amount),
            bands: SIMD4(bass, mid, treble, energy),
            tone: SIMD4(level, centroid, balance, stereoWidth),
            beat: SIMD4(kick, onset, flux, 0),
            view: SIMD4(Float(pass.width), Float(pass.height), pass.scale, Float(pass.width) / Float(max(1, pass.height))),
            color0: SIMD4(colors.0, 1), color1: SIMD4(colors.1, 1), color2: SIMD4(colors.2, 1),
            pulse0: pulse(0), pulse1: pulse(1), pulse2: pulse(2), pulse3: pulse(3), pulse4: pulse(4), pulse5: pulse(5))
    }
}

/// 與 MSL 的 `GPUAudio` 逐位元相同；說明見 `GPUShaders.common`。
public struct GPUAudio: BitwiseCopyable, Sendable {
    public var clock, bands, tone, beat, view: SIMD4<Float>
    public var color0, color1, color2: SIMD4<Float>
    public var pulse0, pulse1, pulse2, pulse3, pulse4, pulse5: SIMD4<Float>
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
