import Foundation

/// 一個阻尼彈簧，用解析解前進：和幀率無關，dt 再大也不會發散，而且一定會停在平衡點上。被碰過會晃、會彈回來的東西都用它。
///
/// 要推一下就加在 `velocity` 上；手指按住時用 `target` 移動平衡點，放開時讓它回到 0。
public struct TouchSpring: Equatable, Sendable, BitwiseCopyable {
    public var value: Float
    /// 每秒走多遠。推一下讓它最遠晃到 A：加上 A × 2π × 頻率。
    public var velocity: Float

    public init(_ value: Float = 0, velocity: Float = 0) { (self.value, self.velocity) = (value, velocity) }

    /// 停在 0，一動也不動；主題的 `isAtRest` 要等所有彈簧都是 true。
    public var isStill: Bool { value == 0 && velocity == 0 }

    /// 前進一幀。
    ///
    /// - Parameters:
    ///   - target: 平衡點。
    ///   - frequency: 每秒晃幾次。重而鬆的東西 1...2，枝條與紙片 2...4，繃緊的弦 4...9。
    ///   - damping: 0.1 晃很久、0.3 晃兩三下、1 直接回去不過頭。頻率 f 的東西大約 1 ÷ (f × damping) 秒後停住。
    ///   - snap: 離平衡點這麼近而且幾乎不動時直接停住；設成畫面上看不出來的大小。
    public mutating func advance(dt: Float, to target: Float = 0, frequency: Float, damping: Float, snap: Float = 1e-3) {
        let offset = value - target
        guard dt > 0, offset != 0 || velocity != 0 else { return }
        let omega = 2 * Float.pi * max(0.01, frequency), pull = omega * min(0.98, max(0, damping))
        let ring = (omega * omega - pull * pull).squareRoot()
        let decay = exp(-pull * dt), c = cos(ring * dt), s = sin(ring * dt) / ring
        let next = decay * (offset * (c + pull * s) + velocity * s)
        let speed = decay * (velocity * (c - pull * s) - offset * omega * omega * s)
        guard next.isFinite, speed.isFinite else { (value, velocity) = (target.isFinite ? target : 0, 0); return }
        (value, velocity) = abs(next) < snap && abs(speed) < snap * omega ? (target, 0) : (target + next, speed)
    }
}
