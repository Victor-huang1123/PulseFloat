import Foundation
import PulseFloatCore
import simd

/// 爆點的大場面：一筆橫掃整幅手卷，收筆處積墨、甩出墨點，鶴群從濕墨裡飛起來，橫越畫面往左上方去。
/// 全部由爆點的 `age` 與種子直接算出來，沒有自己的狀態；座標與 `InkMarks` 相同（畫心 0...1，大小是畫紙高度的比例）。
struct InkDrop {
    /// 一隻鶴：place 是 x、y、大小、俯仰；look 是振翅相位、濃度、墨色 1...0（剛從墨裡出來時整隻是墨）、種子。
    struct Crane: BitwiseCopyable {
        var place = SIMD4<Float>.zero, look = SIMD4<Float>.zero
    }

    /// 起筆與收筆的 x（與 MSL 的 inkStrokeSpan 相同）。
    static let span = SIMD2<Float>(0.085, 0.885)
    /// 筆尖走到收筆處的時間（秒）。
    static let strokeTime: Float = 0.25
    static let mostCranes = 9, mostSplashes = 44

    let age: Float, strength: Float, seed: Float

    init(_ drop: BeatPulse) {
        age = drop.age
        strength = drop.strength
        seed = drop.seed
    }

    /// 筆勢：y = x + y·t + z·sin(πt) + w·sin(2πt)。三種輪流：由低往高挑起、往下沉再揚起、拱過天空。
    var path: SIMD4<Float> {
        switch Int(seed * 2.999) {
        case 0: SIMD4(0.60, -0.23, 0.03, 0.075)
        case 1: SIMD4(0.27, 0.08, 0.24, 0.03)
        default: SIMD4(0.57, -0.13, -0.17, 0.02)
        }
    }

    func point(_ t: Float) -> SIMD2<Float> {
        let k = path
        return SIMD2(Self.span.x + (Self.span.y - Self.span.x) * t, k.x + k.y * t + k.z * sin(.pi * t) + k.w * sin(2 * .pi * t))
    }

    private static func smooth(_ x: Float) -> Float { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }

    private func dice(_ i: Int, _ salt: Float) -> Float {
        let y = (seed + 0.137) * 91.345 + Float(i) * 0.618_034 + salt * 7.31, z = (y - y.rounded(.down)) * 47.853
        return z - z.rounded(.down)
    }

    // MARK: 墨點

    /// 沿路甩出的墨點，大多集中在收筆的轉折處；飛一下就落在紙上，慢慢乾掉。
    func splashes(into sprites: inout [InkMarks.Sprite], aspect: Float, amount: Float) {
        sprites.removeAll(keepingCapacity: true)
        guard strength > 0 else { return }
        let count = min(Self.mostSplashes, Int(20 + 15 * amount))
        var i = 0
        while i < count {
            let a = dice(i, 1), b = dice(i, 2), c = dice(i, 3), isTurn = i % 4 != 0
            let t = isTurn ? 1 : 0.12 + 0.75 * a, since = age - Self.strokeTime * (isTurn ? 0.86 : t * 0.86)
            i += 1
            guard since > 0 else { continue }
            let from = point(t)
            // 轉折處往前上方甩成扇形；沿路的墨點貼著筆勢的上下兩側。
            let angle: Float = isTurn ? -2.5 + 3.4 * a : (b < 0.5 ? -0.9 : 0.75) + 0.5 * (c - 0.5)
            let reach = (isTurn ? 0.13 + 0.24 * b * b : 0.13 + 0.10 * c) * (0.75 + 0.25 * amount) * strength
            let heading = SIMD2(cos(angle), sin(angle)), flown = 1 - exp(-since * 13)
            let place = from + heading * SIMD2(1 / aspect, 1) * reach * flown
            let size = (0.0032 + (isTurn ? 0.014 : 0.003) * c * c * c) * (1.2 - 0.6 * b)
            let dry = (1 - Self.smooth((age - 0.7) / 1.2))
            sprites.append(InkMarks.Sprite(place: SIMD4(place.x, place.y, size * (0.3 + 0.7 * flown), angle),
                                           look: SIMD4(1, 0, 0.95 * dry, 1.15 + 1.9 * (1 - flown) + 0.5 * a)))
        }
    }

    // MARK: 鶴

    func cranes(into cranes: inout [Crane], amount: Float) {
        cranes.removeAll(keepingCapacity: true)
        guard strength > 0 else { return }
        let start = point(1), end = SIMD2<Float>(-0.02, 0.20 + 0.16 * dice(0, 5))
        let up = SIMD2(start.x + 0.01, start.y - 0.24), turn = SIMD2<Float>(0.56, 0.17 + 0.08 * dice(0, 6))
        let count = min(Self.mostCranes, Int((4.6 + 2.6 * amount).rounded()))
        // 由遠到近畫，領頭的在最上面。
        var i = count - 1
        while i >= 0 {
            let rank = Float((i + 1) / 2), side: Float = i % 2 == 0 ? 1 : -1, a = dice(i, 8), b = dice(i, 9)
            let q = (age - 0.25 - 0.068 * Float(i)) / 1.92
            if q > 0 {
                let e = q * (0.86 + 0.14 * q), r = 1 - e
                let open = Self.smooth(q * 3.6)
                var at = start * (r * r * r) + up * (3 * r * r * e) + turn * (3 * r * e * e) + end * (e * e * e)
                let slope = (up - start) * (r * r) + (turn - up) * (2 * r * e) + (end - turn) * (e * e)
                // 人字形：越後面離領頭的越遠，隊形邊飛邊張開。
                at += SIMD2(0.052 * rank + 0.018 * a, side * rank * (side > 0 ? 0.076 : 0.040) + 0.045 * (b - 0.5)) * open
                let phase = age * (10.6 + 1.6 * a) - 0.62 * rank + (side > 0 ? 0 : 0.5) + 6.283 * seed
                // 翅膀往下拍時身體往上浮。
                at.y += 0.010 * cos(phase) * open
                let size = (0.176 - 0.020 * rank + 0.020 * b) * (0.35 + 0.65 * Self.smooth(q * 4.5)) * (0.9 + 0.1 * strength)
                let edge = Self.smooth((at.x - 0.035) / 0.09) * Self.smooth((0.995 - at.x) / 0.06), fade = Self.smooth(q * 14) * edge * (1 - Self.smooth((age - 2.02) / 0.32))
                let climb = max(-0.55, min(0.35, atan2(slope.y, max(0.05, -slope.x) * 2.6)))
                cranes.append(Crane(place: SIMD4(at.x, at.y, size, climb), look: SIMD4(phase, fade, 1 - Self.smooth((q - 0.05) / 0.17), a)))
            }
            i -= 1
        }
    }
}
