import PulseFloatCore
import simd

/// 爆點的大場面在 CPU 這邊的部分：金屬層怎麼展開、鏡頭怎麼動。全部由 `age` 直接算出來，一定會回到平常的樣子。
///
/// 0 秒：根節點上電、舊的繞線由中央往外拆掉、金屬層像爆炸圖一樣拉開。0.26 秒：時脈同時到達所有葉節點，各區上電。
/// 0.15...1.3 秒：每條線從起點沿著真正的路徑重新長出來。1.3 秒：最後一條接通，一道光掃過整顆晶片，金屬層疊回原位。
struct ChipDrop {
    /// 張力 0...1（低通過；爆點時停在當下的值）。
    var gate: Float = 0
    var age: Float = 0
    var strength: Float = 0
    var seed: Float = 0

    init(gate: Float, drop: BeatPulse) {
        self.gate = gate
        age = drop.age
        strength = drop.strength
        seed = drop.seed
    }

    private static func smooth(_ x: Float) -> Float { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }

    /// 張力時金屬層往下沉的比例。
    private var squash: Float { 1 - 0.36 * gate }

    /// 各層高度的倍率。
    func stretch(amount: Float) -> Float {
        guard strength > 0 else { return squash }
        let open = 1 + (0.55 + 0.45 * amount) * strength * (1 - 0.22 * Self.smooth(age / 1.3)) * (1 - Self.smooth((age - 1.28) / 0.46))
        // 疊回去的時候壓過頭一點再彈回來。
        let bounce = age > 1.6 ? 0.10 * strength * sin(min(1, (age - 1.6) / 0.5) * .pi) : 0
        let rise = min(1, age / 0.26), ease = 1 - (1 - rise) * (1 - rise) * (1 - rise)
        return squash + (open - bounce - squash) * ease
    }

    /// 大場面的包絡 0...1：鏡頭拉遠、繞一點角度。
    private var sweep: Float { strength * Self.smooth(age / 0.55) * (1 - Self.smooth((age - 1.25) / 1.05)) }

    /// 可見高度的倍率：張力時慢慢推近根節點，爆點時退開看整顆晶片。
    var zoom: Float {
        guard strength > 0 else { return 1 - 0.12 * gate }
        return 1 - 0.12 * gate * (1 - Self.smooth(age / 0.4)) + 0.13 * sweep
    }

    var yaw: Float { (seed < 0.5 ? 0.13 : -0.13) * sweep }
}
