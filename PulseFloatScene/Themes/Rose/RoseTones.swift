import Foundation
import PulseFloatCore
import simd

/// 配色換算成玻璃的顏色：主色兩三種深淺，加上相鄰色與一點對比色，像一間玻璃坊手上的幾種色料。
/// 角色：0、1 深色主調，2 中間色，3 淺色，4 相鄰色，5 對比的寶石色，6 補色的小圓片。
struct RoseTones {
    /// 線性的穿透色。
    let glass: [SIMD3<Float>]
    /// 從後面照進來的光（線性）。
    let light: SIMD3<Float>
    /// 石材的底色（線性），帶一點配色。
    let stone: SIMD3<Float>

    init(_ id: PaletteID) {
        let base = luminous(id, saturation: 0.72, boost: 0.6, light: 0.9)
        if id == .mono || id == .graphite || id == .lab {
            // 中性配色對應歷史上的灰調花窗（grisaille）：煙灰、銀白，加一點銀黃。
            let tint: SIMD3<Float> = id == .lab ? SIMD3(1.0, 0.93, 0.76) : SIMD3(0.90, 0.96, 1.0)
            let spark: SIMD3<Float> = id == .lab ? Self.hsv(0.20, 0.82, 0.86) : (id == .mono ? SIMD3(0.98, 0.98, 1.0) : Self.hsv(0.58, 0.30, 0.95))
            glass = [tint * 0.44, tint * 0.58, tint * 0.72, tint, tint * 0.34, spark * 0.80, spark].map(Self.linear)
            light = Self.linear(SIMD3(1.0, 0.985, 0.95))
            stone = Self.linear(SIMD3(0.56, 0.55, 0.54))
            return
        }
        let low = Self.hue(base.0), mid = Self.hue(base.1), high = Self.hue(base.2)
        // 對比色往洋紅與紅寶石走；本來就在紅、粉紅的配色改往藍寶石走。
        let warm = mid < 0.17 || mid > 0.80
        let jewel: Float = warm ? 0.62 : 0.95
        let small: Float = warm ? 0.115 : 0.105
        glass = [
            Self.hsv(high, 0.93, 0.72), Self.hsv(mid, 0.93, 0.78), Self.hsv(low, 0.84, 0.90), Self.hsv(low, 0.40, 1.0),
            Self.hsv(high + (warm ? -0.07 : 0.09), 0.86, 0.72), Self.hsv(jewel, 0.90, 0.80), Self.hsv(small, 0.80, 1.0),
        ].map(Self.linear)
        light = Self.linear(lifted(SIMD3(1.0, 0.95, 0.86) * 0.7 + base.0 * 0.3, 0.45))
        stone = Self.linear(SIMD3(0.57, 0.54, 0.51) * 0.86 + base.1 * 0.10)
    }

    static func linear(_ c: SIMD3<Float>) -> SIMD3<Float> { SIMD3(channel(c.x), channel(c.y), channel(c.z)) }
    private static func channel(_ v: Float) -> Float { v <= 0.04045 ? max(0, v) / 12.92 : pow((v + 0.055) / 1.055, 2.4) }

    static func hue(_ c: SIMD3<Float>) -> Float {
        let high = c.max(), range = high - c.min()
        guard range > 1e-4 else { return 0.6 }
        let h: Float
        if high == c.x { h = (c.y - c.z) / range } else if high == c.y { h = 2 + (c.z - c.x) / range } else { h = 4 + (c.x - c.y) / range }
        return h < 0 ? h / 6 + 1 : h / 6
    }

    static func hsv(_ hue: Float, _ saturation: Float, _ value: Float) -> SIMD3<Float> {
        func channel(_ n: Float) -> Float {
            let k = (n + hue * 6 + 12).truncatingRemainder(dividingBy: 6)
            return value * (1 - saturation * max(0, min(1, min(k, 4 - k))))
        }
        return SIMD3(channel(5), channel(3), channel(1))
    }
}
