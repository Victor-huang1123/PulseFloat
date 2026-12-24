import PulseFloatCore
import simd

/// 爆點的大場面在 CPU 這邊的部分：金屬層怎麼展開、鏡頭怎麼動、整座城怎麼升起。全部由 `age` 直接算出來，一定會回到平常的樣子。
///
/// 0 秒：整顆晶片由中央上電，0.1 秒內全亮，金屬層與每一棟同時升起。0.12...0.45 秒：舊的繞線由中央往外拆掉，
/// 緊跟著每條線從起點沿著真正的路徑重新長出來。1.3 秒：最後一條接通，一道柔光掃過整顆晶片，金屬層慢慢疊回原位。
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

    static func smooth(_ x: Float) -> Float { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }

    /// 張力時金屬層往下沉的比例。
    private var squash: Float { 1 - 0.36 * gate }

    /// 各層高度的倍率。
    func stretch(amount: Float) -> Float {
        guard strength > 0 else { return squash }
        let open = 1 + (0.45 + 0.40 * amount) * strength * (1 - 0.20 * Self.smooth(age / 1.3)) * (1 - Self.smooth((age - 1.15) / 1.0))
        return squash + (open - squash) * Self.smooth(age / (0.24 + 0.06 * amount))
    }

    /// 各區的供電 0...1：張力越高城市越低越暗，爆點時一起恢復。
    var supply: Float { 1 - 0.7 * gate * (strength > 0 ? 1 - Self.smooth(age / 0.12) : 1) }

    /// 演奏時整疊金屬浮高多少單位，底下的樓才有升起的空間。
    func hover(playing: Float) -> Float { 0.9 * playing * supply }

    /// 這個距離（0...1）的一棟在爆點時升起多少。
    func surge(reach: Float) -> Float {
        guard strength > 0 else { return 0 }
        let t = age - 0.04 * reach
        return 0.9 * strength * Self.smooth(t / 0.11) * (1 - Self.smooth((t - 0.15) / 1.1))
    }

    /// 大場面的包絡 0...1：鏡頭拉遠、繞一點角度。
    private var sweep: Float { strength * Self.smooth(age / 0.8) * (1 - Self.smooth((age - 1.1) / 1.25)) }

    /// 可見高度的倍率：張力時慢慢推近根節點，爆點時退開看整顆晶片。
    var zoom: Float {
        guard strength > 0 else { return 1 - 0.12 * gate }
        return 1 - 0.12 * gate * (1 - Self.smooth(age / 0.5)) + 0.13 * sweep
    }

    var yaw: Float { (seed < 0.5 ? 0.11 : -0.11) * sweep }
}
