import Foundation
import simd

/// 閃電的一段；與 MSL 的 `StormSegment` 逐位元相同。
struct StormSegment: BitwiseCopyable {
    /// 兩端的位置（視窗高為 1、x 置中、y 向上）。
    var line: SIMD4<Float>
    /// 兩端半寬、亮度、圖層（0 雲後、1 雲前）。
    var look: SIMD4<Float>
}

/// 一次放電：打下的那一幀決定整條通道，之後只有亮度在變。
struct StormStrike {
    enum Kind: Float {
        /// 悶在雲裡的亮光。
        case cloud = 0
        /// 由雲底劈到地面。
        case ground = 1
        /// 沿著雲底爬行。
        case spider = 2
    }

    let kind: Kind
    /// 雲裡的光源位置（x 是還沒依視窗伸縮的雲座標）。
    let place: SIMD3<Float>
    let radius: Float
    /// 強度 0...1.6（已乘上動態強度）。
    let power: Float
    /// 落地點（視窗座標）。
    let foot: Float
    /// 負的時候還沒開始。
    var age: Float
    let segments: [StormSegment]
    /// 小於 1 時明滅得慢一些（爆點的五道閃電）。
    var pace: Float = 1

    static let lifetime: Float = 0.62

    /// 亮度：打下時最亮，兩次較弱的回擊，再留一點餘光。
    var glow: Float {
        guard age >= 0 else { return 0 }
        func pulse(_ start: Float, _ tau: Float) -> Float { age < start ? 0 : exp(-(age - start) / tau) }
        let tail = min(1, max(0, (Self.lifetime - age) / 0.12))
        switch kind {
        case .ground: return min(1.1, (0.80 * pulse(0, 0.045) + 0.55 * pulse(0.075, 0.035) + 0.34 * pulse(0.142, 0.04) + 0.22 * pulse(0, 0.14))) * tail
        case .cloud: return (0.75 * pulse(0, 0.075) + 0.30 * pulse(0.09, 0.05) + 0.25 * pulse(0, 0.17)) * tail
        case .spider: return (0.85 * pulse(0, 0.06) + 0.25 * pulse(0.08, 0.05)) * tail
        }
    }
}

/// 決定性的亂數（SplitMix64），由每一下的種子展開。
struct StormDice {
    private var state: UInt64

    init(_ seed: Float) { state = UInt64(min(1, max(0, seed)) * 16_777_216) &* 0x9E37_79B9_7F4A_7C15 &+ 0x1234_5678_9ABC_DEF1 }

    mutating func next() -> Float {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Float((z ^ (z >> 31)) >> 40) / 16_777_216
    }

    mutating func spread(_ amount: Float) -> Float { (next() * 2 - 1) * amount }
}

/// 閃電通道的形狀：中點位移的主幹，加上往下分岔、越來越細的枝。
enum StormChannel {
    /// 由雲底到地面；strength 決定粗細與分岔數。
    static func ground(from root: SIMD2<Float>, to foot: SIMD2<Float>, strength: Float, dice: inout StormDice) -> [StormSegment] {
        let trunk = path(from: root, to: foot, sway: 0.135, levels: 5, dice: &dice)
        let width = 0.0042 + 0.0046 * strength
        var segments: [StormSegment] = []
        segments.reserveCapacity(112)
        append(trunk, from: width, to: width * 0.72, light: 1, layer: 0, into: &segments)
        let count = 2 + Int((strength * 3).rounded()), span = simd_length(foot - root)
        var index = 0, side: Float = dice.next() < 0.5 ? -1 : 1
        while index < count {
            let place = 0.10 + 0.62 * (Float(index) + dice.next() * 0.8) / Float(count)
            let start = trunk[min(trunk.count - 2, Int(place * Float(trunk.count - 1)))]
            let reach = span * (0.24 + 0.30 * dice.next()) * (1.1 - 0.6 * place), angle = side * (0.55 + 0.5 * dice.next())
            let end = start + SIMD2(sin(angle), -cos(angle)) * reach
            let branch = path(from: start, to: end, sway: 0.16, levels: 4, dice: &dice)
            append(branch, from: width * 0.55, to: width * 0.12, light: 0.72, layer: 0, into: &segments)
            // 枝上再分一根細的。
            let twig = branch[6], lean = angle * 0.2 - side * 0.35
            append(path(from: twig, to: twig + SIMD2(sin(lean), -cos(lean)) * reach * 0.42, sway: 0.16, levels: 3, dice: &dice),
                   from: width * 0.30, to: width * 0.08, light: 0.5, layer: 0, into: &segments)
            side = -side
            index += 1
        }
        return segments
    }

    /// 沿著雲底往兩側爬的細網。
    static func spider(at center: SIMD2<Float>, strength: Float, reach: Float, dice: inout StormDice) -> [StormSegment] {
        var segments: [StormSegment] = []
        segments.reserveCapacity(96)
        let width = 0.0017 + 0.0014 * strength
        var side: Float = -1
        while side <= 1 {
            let length = reach * (0.55 + 0.45 * dice.next())
            let end = center + SIMD2(side * length, dice.spread(0.020))
            let trunk = path(from: center, to: end, sway: 0.085, levels: 4, dice: &dice)
            append(trunk, from: width, to: width * 0.25, light: 1, layer: 1, into: &segments)
            var index = 0
            while index < 3 {
                let start = trunk[3 + index * 4 + Int(dice.next() * 2)]
                let tip = start + SIMD2(side * length * (0.16 + 0.18 * dice.next()), (index % 2 == 0 ? -1 : 1) * (0.014 + 0.030 * dice.next()))
                append(path(from: start, to: tip, sway: 0.13, levels: 3, dice: &dice), from: width * 0.55, to: width * 0.12, light: 0.65, layer: 1,
                       into: &segments)
                index += 1
            }
            side += 2
        }
        return segments
    }

    /// 中點位移：2^levels 段，每一層的偏移減半。
    private static func path(from a: SIMD2<Float>, to b: SIMD2<Float>, sway: Float, levels: Int, dice: inout StormDice) -> [SIMD2<Float>] {
        let count = 1 << levels, along = b - a
        let across = SIMD2(-along.y, along.x)
        var points = [SIMD2<Float>](repeating: a, count: count + 1)
        points[count] = b
        var step = count, amount = sway
        while step > 1 {
            let half = step / 2
            var index = half
            while index < count {
                points[index] = (points[index - half] + points[index + half]) / 2 + across * dice.spread(amount)
                index += step
            }
            step = half
            amount *= 0.56
        }
        return points
    }

    private static func append(_ points: [SIMD2<Float>], from start: Float, to end: Float, light: Float, layer: Float, into segments: inout [StormSegment]) {
        var index = 0
        let last = Float(points.count - 1)
        while index + 1 < points.count {
            let a = Float(index) / last, b = Float(index + 1) / last
            segments.append(StormSegment(line: SIMD4(points[index].x, points[index].y, points[index + 1].x, points[index + 1].y),
                                         look: SIMD4(start + (end - start) * a, start + (end - start) * b, light * (1 - 0.35 * a), layer)))
            index += 1
        }
    }
}
