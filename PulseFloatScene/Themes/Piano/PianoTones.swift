import Foundation
import PulseFloatCore
import simd

/// 配色換算成光的顏色；琴身的材質（象牙、烤漆、青銅）固定，只有光、氈條和琴弦的亮色跟著配色走。
struct PianoTones {
    /// 低、中、高音的光（線性）。
    let low, mid, high: SIMD3<Float>
    /// 琴鍵根部的氈條（線性）。
    let felt: SIMD3<Float>
    /// 檯燈（線性）。
    let lamp: SIMD3<Float>

    init(_ id: PaletteID) {
        let glow = luminous(id, saturation: 0.72, boost: 0.45, light: 0.92)
        (low, mid, high) = (Self.linear(glow.0), Self.linear(glow.1), Self.linear(glow.2))
        let neutral = id == .mono || id == .graphite || id == .lab
        felt = neutral ? Self.linear(SIMD3(0.36, 0.06, 0.09)) : Self.linear(glow.1 * 0.40)
        lamp = Self.linear(SIMD3(1.0, 0.93, 0.82) * 0.86 + glow.0 * 0.14)
    }

    /// 位置 0...1（低音到高音）的光。
    func light(_ t: Float) -> SIMD3<Float> {
        let x = min(1, max(0, t)) * 2
        return x < 1 ? low + (mid - low) * x : mid + (high - mid) * (x - 1)
    }

    static func linear(_ c: SIMD3<Float>) -> SIMD3<Float> { SIMD3(channel(c.x), channel(c.y), channel(c.z)) }
    private static func channel(_ v: Float) -> Float { v <= 0.04045 ? max(0, v) / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
}
