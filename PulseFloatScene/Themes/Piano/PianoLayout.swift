import Foundation
import simd

/// 鋼琴的幾何。單位是一個白鍵的寬度：x 向右、y 向上、z 朝向彈琴的人；琴鍵根部在 z = 0。
enum PianoLayout {
    struct Key {
        /// 0 是 A0。
        let index: Int
        let isBlack: Bool
        /// 中心與半寬。
        let x, halfWidth: Float
        /// 左右兩側黑鍵伸進白鍵上方多少（影子用）；沒有時為 0。
        let left, right: Float
        /// 在配色裡的位置：低音 0、高音 1。
        var tone: Float { Float(index) / 87 }
        /// 橫向位置 0...1。
        var along: Float { (x + 26) / 52 }
    }

    struct Wire {
        let start, end: SIMD2<Float>
        let radius: Float
        /// 纏銅線的低音弦疊在其他弦上面。
        let isWound: Bool
    }

    static let keyCount = 88
    static let keys: [Key] = makeKeys()
    static let wires: [Wire] = keys.map(makeWire)
    /// 先畫白鍵再畫黑鍵。
    static let drawOrder: [Int] = keys.filter { !$0.isBlack }.map(\.index) + keys.filter(\.isBlack).map(\.index)

    static let whiteLength: Float = 6.4, blackLength: Float = 4.15
    /// 整台琴在畫面上佔的範圍（同一單位）；`base` 是琴鍵中線到下緣的距離。
    static let span = SIMD2<Float>(56, 21.4), base: Float = 5.2
    static let pitch: Float = 0.977, distance: Float = 92, target: Float = 3.2

    /// 八度之內，黑鍵相對於左邊白鍵右緣的偏移（C♯ D♯ F♯ G♯ A♯）；不是黑鍵時為 nil。
    private static func blackOffset(_ index: Int) -> Float? {
        switch (index + 9) % 12 {
        case 1: -0.08
        case 3: 0.08
        case 6: -0.10
        case 8: 0
        case 10: 0.10
        default: nil
        }
    }

    private static func makeKeys() -> [Key] {
        let half: Float = 0.29
        var result: [Key] = [], whites: Float = 0
        for index in 0..<keyCount {
            if let offset = blackOffset(index) {
                result.append(Key(index: index, isBlack: true, x: whites - 26 + offset, halfWidth: half, left: 0, right: 0))
            } else {
                let before = index > 0 ? blackOffset(index - 1) : nil, after = index < keyCount - 1 ? blackOffset(index + 1) : nil
                result.append(Key(index: index, isBlack: false, x: whites - 25.5, halfWidth: 0.472,
                                  left: before.map { half + $0 } ?? 0, right: after.map { half - $0 } ?? 0))
                whites += 1
            }
        }
        return result
    }

    /// 琴身的外緣（琴尾）離琴鍵根部多遠：左邊低音弦長，往右沿著 S 形彎進來。與 MSL 的 `piano_tail` 相同。
    static func tail(_ x: Float) -> Float {
        let u = (x + 27.5) / 55, t = min(1, max(0, (u - 0.26) / 0.64)), side = min(x + 27.5, 27.5 - x)
        var depth = 14.4 + (5.6 - 14.4) * t * t * (3 - 2 * t)
        let corner: Float = x < 0 ? 5 : 2.2, d = max(0, side)
        if d < corner { depth -= corner * (1 - max(0, 1 - pow((corner - d) / corner, 2)).squareRoot()) }
        return depth
    }

    /// 一個單位在畫面上多大，和琴鍵中線的高度；整台琴置中，下緣在琴鍵中線以下 `base` 的地方。
    static func unit(_ size: SIMD2<Float>) -> Float { max(0.05, min(size.x / span.x, size.y / span.y)) }
    static func line(_ height: Float, unit: Float) -> Float { height * 0.5 + (span.y * 0.5 - base) * unit }

    private static func makeWire(_ key: Key) -> Wire {
        let isWound = key.index < 20
        let lean: Float = switch key.index {
        case 0..<20: 5.2
        case 20..<43: -1.5
        case 43..<65: -0.8
        default: -0.25
        }
        let from = key.x * 0.965, to = from + lean
        return Wire(start: SIMD2(from, -2.75), end: SIMD2(to, -(tail(to) - 1.55)),
                    radius: isWound ? 0.085 - 0.0015 * Float(key.index) : 0.045 - 0.0002 * Float(key.index), isWound: isWound)
    }

    /// 琴鍵平面上（y = 0）某個深度在畫面上的高度，單位相同、往上為正。
    static func screenHeight(y: Float, z: Float) -> Float {
        let up = y * cos(pitch) - (z - target) * sin(pitch), away = distance - y * sin(pitch) - (z - target) * cos(pitch)
        return up * distance / away
    }
}
