import Foundation
import PulseFloatCore
import simd

/// 爆點的短片。張力：一顆恆星靠近、被扯成光絲，盤面收縮、轉紅、變暗，鏡頭慢慢傾斜。
/// 爆點：光絲繃斷落入，盤面由內往外點燃，噴流射出兩極，時空震盪；鏡頭墜向視界、回頭看見天空縮成一個光點，
/// 光點炸開，外面的宇宙重新打開，退回平常的位置。
///
/// 全部是 `drop.age` 的函數；唯一的狀態是低通的張力與爆點那一刻的張力，所以一定會落地。
struct BlackHoleFilm: Equatable {
    private(set) var pull: Float = 0
    private(set) var held: Float = 0
    /// 爆點後的秒數（-1 是沒有）與強度。
    private(set) var age: Float = -1
    private(set) var strength: Float = 0

    /// 看不見的切換點：天空縮成一個光點的那一刻，鏡頭換回外面。
    static let burst: Float = 1.56
    static let end = BeatField.dropLifetime

    var isPlaying: Bool { age >= 0 }
    var isSettled: Bool { !isPlaying && pull == 0 }

    mutating func update(_ beat: BeatField) {
        if beat.dropHit != nil {
            held = max(pull, 0.3)
            pull = 0
        }
        strength = beat.drop.strength
        age = strength > 0 ? beat.drop.age : -1
        if !isPlaying { held = 0 }
        // 短片演完之前不理會新的張力，結束時才不會跳。
        pull = approach(pull, isPlaying ? 0 : beat.tension, dt: beat.dt, attack: 0.18, release: 0.3, snap: 4e-3)
    }

    /// 0...1 的平滑階梯。
    static func ramp(_ from: Float, _ to: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - from) / (to - from)))
        return t * t * (3 - 2 * t)
    }

    // MARK: - 鏡頭

    struct Shot: Equatable {
        /// 距離、視角（半高的 tan）的倍率；仰角與側傾的增量（弧度）；回頭看的角度。
        var distance: Float, lens: Float = 1, elevation: Float = 0, roll: Float = 0, turn: Float = 0
    }

    /// base 是平常的鏡頭距離；墜落時直接給出距離（史瓦西半徑）。
    func shot(base: Float) -> Shot {
        guard isPlaying else { return Shot(distance: base * (1 - 0.10 * pull), elevation: 0.05 * pull, roll: 0.20 * pull) }
        let t = age, lean = 0.20 * held
        if t < Self.burst {
            let recoil = 1 - exp(-t * 9)
            var shot = Shot(distance: base * (1 - 0.10 * held) * (1 + 0.75 * recoil), elevation: 0.05 * held + 0.10 * recoil)
            shot.roll = lean + (0.92 + 0.22 * t - lean) * recoil * (1 + 0.16 * exp(-t * 6) * sin(t * 16))
            // 墜落：距離在對數上加速，最後懸在視界外一點點，整片天空縮到背後。
            let fall = Self.ramp(0.46, 1.24, t), sink = Self.ramp(1.10, Self.burst, t)
            let plunge = fall * fall
            shot.distance = exp(log(shot.distance) * (1 - plunge) + log(1.42) * plunge)
            shot.distance = 1 + (shot.distance - 1) * exp(-5.4 * sink)
            shot.lens = 1 + 2.4 * plunge
            shot.elevation += 0.42 * fall
            shot.roll += 1.5 * plunge
            shot.turn = Self.ramp(1.02, 1.36, t) * .pi
            return shot
        }
        let back = 1 - pow(1 - min(1, (t - Self.burst) / (Self.end - 0.04 - Self.burst)), 3.2)
        return Shot(distance: exp(log(5.5) * (1 - back) + log(base) * back), lens: 1 + 0.9 * (1 - back), elevation: 0.62 * (1 - back), roll: -0.9 * (1 - back))
    }

    // MARK: - 盤面與光

    /// 盤面收縮的倍率：爆點後像彈簧一樣彈開。
    var squeeze: Float {
        guard isPlaying else { return 1 + 0.42 * pull }
        return 1 + 0.42 * held * exp(-8 * age) * cos(11 * age) * (1 - Self.ramp(0.8, 1.4, age))
    }

    /// 視窗邊緣淡出的寬度：盤面立起來超出畫面時切得更柔。
    var softness: Float { isPlaying ? 1 + 0.7 * Self.ramp(0, 0.2, age) * (1 - Self.ramp(1.8, 2.3, age)) : 1 }

    /// 變暗轉紅。爆點之後還沒點燃的地方由點火波前處理。
    var dim: Float { isPlaying ? 0 : pull }

    /// 點火波前的半徑（0 是沒有）與熱度。
    var ignition: SIMD2<Float> {
        guard isPlaying else { return .zero }
        return SIMD2(3.1 + 25 * age, strength * (0.3 + 0.7 * exp(-age * 3)) * (1 - Self.ramp(1.5, Self.end - 0.03, age)))
    }

    /// 噴流的頭、尾、強度、時間。
    var jet: SIMD4<Float> {
        guard isPlaying, age < 1.12 else { return .zero }
        let t = age + 0.035
        return SIMD4(1.5 + 24 * (1 - exp(-t * 6.5)), 20 * Self.ramp(0.62, 1.15, age), (0.6 + 0.4 * strength) * (1 - Self.ramp(0.86, 1.1, age)), t)
    }

    /// 重力波：爆點一次，回到外面時再一次。
    var ripple: SIMD2<Float> {
        guard isPlaying else { return .zero }
        return age < 1.2 ? SIMD2(age + 0.02, strength) : (age >= Self.burst ? SIMD2(age - Self.burst, 0.7 * strength) : .zero)
    }

    var ring: Float {
        guard isPlaying else { return 0.25 * pull }
        return 2.2 * exp(-age * 5) + (age < Self.burst ? 1.4 * Self.ramp(0.7, 1.3, age) : 1.4 * exp(-(age - Self.burst) * 5) * (1 - Self.ramp(2.0, 2.36, age)))
    }

    /// 光圈：半徑、邊緣亮度、是否啟用、光點。
    var iris: SIMD4<Float> {
        guard isPlaying else { return .zero }
        if age < Self.burst {
            let spark = pow(Self.ramp(1.36, Self.burst, age), 2)
            return spark > 0 ? SIMD4(9, 0, 1, spark * 1.6) : .zero
        }
        let t = age - Self.burst
        guard t < 0.55 else { return .zero }
        return SIMD4(0.05 + 9 * pow(t / 0.5, 1.45), 2.8 * exp(-t * 6) * (1 - Self.ramp(0.35, 0.55, t)), 1, 1.6 * (1 - Self.ramp(0.02, 0.15, t)))
    }

    /// 頻譜的火舌：墜落時鏡頭會穿過它們，先收掉。
    var flames: Float {
        guard isPlaying else { return 1 - 0.55 * pull }
        return age < Self.burst ? (1 - 0.55 * held * exp(-age * 9)) * (1 - Self.ramp(0.55, 0.85, age)) : Self.ramp(1.75, 2.3, age)
    }

    // MARK: - 恆星

    /// 沿著螺旋的光絲：尾（星體）、頭、亮度、星體的大小。
    var star: SIMD4<Float> {
        if isPlaying {
            guard age < 0.24, held > 0.3 else { return .zero }
            // 繃緊的光絲在幾幀之內整條抽進黑洞。
            let snap = age / 0.24, tail = 0.05 * held + (1.02 - 0.05 * held) * snap * (2 - snap)
            return SIMD4(tail, 1.02, 1.6 * held * (1 - snap * snap), 0.5 * held * (1 - snap) * (1 - snap))
        }
        guard pull > 0 else { return .zero }
        let body = 0.05 * pull, stretch = Self.ramp(0.25, 0.95, pull)
        return SIMD4(body, body + 0.03 + (0.99 - body) * stretch, Self.ramp(0.02, 0.3, pull), 0.42 + 0.26 * pull)
    }
}
