import Foundation
import PulseFloatCore
import simd

/// 爆點的大場面：晶片打開成三層，由 `age` 直接算出來，一定會回到平常的樣子。
///
/// 0 秒：晶粒炸出光，第一圈光環沿著板子掃出去，蓋板與晶粒浮起。0.5...1.45 秒：三層懸空、蓋板慢慢轉過 90 度（四邊的紋理相同，轉完和原來一樣）。
/// 1.92 秒：加速落下、一起扣上，縫裡噴出一圈火花，第二圈光環掃過。
struct BoardDrop {
    var age: Float = 0
    var strength: Float = 0
    var seed: Float = 0

    init(_ pulse: BeatPulse) {
        age = pulse.age
        strength = min(1, pulse.strength / 0.8)
        seed = pulse.seed
    }

    /// 三層扣上的時刻。
    static let landing: Float = 1.92
    private static let fall: Float = 1.42

    var isPlaying: Bool { strength > 0 }

    /// 打開的程度 0...1：很快浮起、慢慢停住，最後加速落下。
    var open: Float {
        guard isPlaying, age < Self.landing else { return 0 }
        let up = 1 - pow(1 - min(1, age / 0.85), 3), down = max(0, (age - Self.fall) / (Self.landing - Self.fall))
        return strength * up * (1 - pow(down, 2.4))
    }

    /// 蓋板轉過的角度（弧度）；扣上之前剛好轉完 90 度。
    var turn: Float {
        guard isPlaying, age < Self.landing else { return 0 }
        let t = min(1, max(0, (age - 0.04) / (Self.landing - 0.10)))
        return t * t * t * (t * (t * 6 - 15) + 10) * .pi / 2
    }

    /// 蓋板的光有多不分頻段：轉過 90 度之後每條線對到的是別的接腳，扣上之後才慢慢分回各自的頻段。
    var blended: Float {
        guard isPlaying else { return 0 }
        return BoardMotion.smooth(age / 0.12) * (1 - BoardMotion.smooth((age - Self.landing) / 0.4))
    }

    /// 鏡頭退開並抬高，容得下打開的晶片。
    private var wide: Float { isPlaying ? strength * BoardMotion.smooth(age / 0.48) * (1 - BoardMotion.smooth((age - 1.40) / 0.95)) : 0 }
    var zoom: Float { 1 - 0.20 * wide }
    var raise: Float { 34 * wide }

    /// 晶粒炸出的光，與扣上那一下的閃光。
    var burst: Float {
        guard isPlaying else { return 0 }
        let snap = age >= Self.landing ? 0.7 * exp(-(age - Self.landing) / 0.09) * (1 - BoardMotion.smooth((age - Self.landing) / 0.42)) : 0
        return strength * (exp(-age / 0.34) * (1 - BoardMotion.smooth((age - 0.9) / 0.6)) + snap)
    }

    /// 兩圈光環：半徑與強度。
    var rings: SIMD4<Float> {
        guard isPlaying else { return .zero }
        let late = age - Self.landing
        return SIMD4(46 + 380 * age, late > 0 ? 62 + 420 * late : 0,
                     strength * (1 - BoardMotion.smooth(age / 0.62)), late > 0 ? 0.75 * strength * (1 - BoardMotion.smooth(late / 0.44)) : 0)
    }
}
