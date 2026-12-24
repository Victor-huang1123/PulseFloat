import Foundation
import simd

/// 爆點的短片：翻頁、新的一章立起來、主角竄出書本再摺回去。全部是經過時間的函數，2.35 秒時每一項都剛好回到平常。
enum PopupDrop {
    static let landed: Float = 2.35
    /// 翻動的紙落到左邊的時刻。
    static let turned: Float = 0.47

    static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    /// 翻動的紙：根部與外緣的切線角、前角領先多少。爆點那一幀外緣已經掀到半空中。
    static func turn(_ age: Float) -> SIMD3<Float> {
        let base = Float.pi * smooth(0.03, 0.40, age), tip = 0.95 + (.pi - 0.95) * smooth(0.02, turned, age)
        return SIMD3(base, tip, 0.34 * (1 - smooth(0.10, 0.36, age)))
    }

    /// 舊的一章還剩多少沒摺下去的，在 0.16 秒內壓平。
    static func collapse(_ age: Float) -> Float { smooth(0, 0.16, age) }

    /// 新的一章：由後往前一層層立起來，左半邊等紙落下才開始。x 還有多少沒展開（1 平放、0 立直），y 站過頭時往前晃多少。
    static func rise(_ age: Float, layer: Int, x: Float) -> SIMD2<Float> {
        let delay = 0.27 + Float(PopupLayout.layers - 1 - layer) * 0.045 + (x < 0.3 ? 0.16 : 0) + abs(x) * 0.014
        let t = (age - delay) / 0.30
        guard t > 0 else { return SIMD2(1, 0) }
        let ring = exp(-2.9 * t) * cos(4.4 * t) * (1 - smooth(1.7, landed, age))
        return SIMD2(max(0, ring), max(0, -ring))
    }

    /// 主角離鏡頭多近：0 在書裡的位置，1 在最靠近觀看者的地方。
    static func approach(_ age: Float) -> Float {
        let out = min(1, max(0, (age - 0.52) / 0.40)), back = smooth(1.42, 2.20, age)
        return (1 - pow(1 - out, 3)) * (1 - back)
    }

    /// 由書背竄出來：0 還壓在書裡，1 完全打開。
    static func hatch(_ age: Float) -> Float { smooth(0.50, 0.86, age) }

    /// 轉一整圈，落地時正好轉完。
    static func spin(_ age: Float) -> Float { 2 * .pi * smooth(0.66, 2.05, age) }

    /// 收回原位時的一點回彈。
    static func settle(_ age: Float) -> Float {
        let t = age - 2.02
        return t > 0 ? sin(t * 19) * exp(-t * 9) * (1 - smooth(2.2, landed, age)) : 0
    }
}
