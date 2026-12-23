import Foundation
import PulseFloatCore

/// 爆點的大場面，完全由經過的秒數算出來，所以中途停下也一定演完、接得回來：
/// 雨停在半空、五道閃電由左到右落下、震波推開一個洞露出月亮；0.9 秒後雨珠一起墜地，雲再合攏。
struct StormDrop {
    /// 雨珠開始墜落、碰到地面的時刻（秒）。
    static let release: Float = 0.90, landing: Float = 1.05
    static let boltCount = 5

    /// 洞的半徑與裡面的光。
    var hole: Float = 0, light: Float = 0
    /// 震波的半徑、推力與亮度。
    var wave: Float = 0, push: Float = 0, flash: Float = 0
    /// 雨滴凝成珠的程度、至少要有的雨量、落下的速度倍率。
    var bead: Float = 0, rain: Float = 0, speed: Float = 1
    /// 雨珠墜地後的秒數；負的表示還沒有。
    var splash: Float = -1

    init() {}

    init(_ pulse: BeatPulse, amount: Float) {
        guard pulse.strength > 0 else { return }
        let t = pulse.age, power = pulse.strength * (0.55 + 0.45 * min(1.4, amount))
        let open = Self.overshoot((t - 0.08) / 0.42), close = 1 - Self.smooth(1.02, 2.05, t)
        hole = 0.150 * (0.75 + 0.25 * power) * open * close
        light = Self.smooth(0.08, 0.26, t) * (1 - Self.smooth(1.45, 2.05, t))
        wave = max(0, t - 0.05) * 1.75
        push = 0.058 * power * Self.smooth(0.03, 0.10, t) * exp(-t / 0.42) * (1 - Self.smooth(1.4, 2.0, t))
        flash = power * Self.smooth(0.05, 0.12, t) * exp(-t / 0.28) * (1 - Self.smooth(0.8, 1.1, t))
        bead = Self.smooth(0, 0.075, t) * (1 - Self.smooth(Self.release, Self.release + 0.14, t))
        rain = 1 - Self.smooth(1.25, 1.75, t)
        speed = t < Self.release ? 0 : min(2.2, (t - Self.release) * 12) * (1 - Self.smooth(1.25, 1.8, t)) + Self.smooth(1.25, 1.8, t)
        splash = t < Self.landing || t > Self.landing + 0.75 ? -1 : t - Self.landing
    }

    private static func smooth(_ low: Float, _ high: Float, _ value: Float) -> Float {
        let t = min(1, max(0, (value - low) / (high - low)))
        return t * t * (3 - 2 * t)
    }

    /// 0...1，途中略為超過 1 再收回。
    private static func overshoot(_ value: Float) -> Float {
        let t = min(1, max(0, value)) - 1
        return 1 + 2.4 * t * t * t + 1.4 * t * t
    }
}
