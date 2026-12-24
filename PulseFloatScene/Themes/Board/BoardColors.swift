import Foundation
import PulseFloatCore
import simd

/// 脈動晶片的兩種光：晶片用配色，走線用相對的冷暖。全部是線性的顏色。
struct BoardColors {
    /// 晶片的光由核心到邊緣的三色、板子的底色。
    let core, glow, rim, deep: SIMD3<Float>
    /// 走線的光、最亮處、金屬本色。
    let warm, hot, metal: SIMD3<Float>
    /// 走線是冷色的（配色本身是暖色）。
    let isCool: Bool

    init(_ palette: PaletteID) {
        let tones = luminous(palette, saturation: 0.62, boost: 0.25, light: 0.92), plain = Palette(palette).simd
        isCool = plain.1.x > plain.1.z
        core = Self.linear(lifted(tones.0, 0.45))
        glow = Self.linear(tones.1)
        rim = Self.linear(tones.2)
        deep = rim * 0.006 + glow * 0.004 + SIMD3(0.0022, 0.0036, 0.0085)
        warm = isCool ? SIMD3(0.03, 0.42, 1.0) : SIMD3(1.0, 0.27, 0.035)
        hot = isCool ? SIMD3(0.50, 0.90, 1.0) : SIMD3(1.0, 0.62, 0.24)
        metal = isCool ? SIMD3(0.50, 0.62, 0.78) : SIMD3(0.95, 0.42, 0.18)
    }

    /// sRGB 編碼值轉線性。
    static func linear(_ color: SIMD3<Float>) -> SIMD3<Float> {
        func channel(_ x: Float) -> Float { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        return SIMD3(channel(color.x), channel(color.y), channel(color.z))
    }
}
