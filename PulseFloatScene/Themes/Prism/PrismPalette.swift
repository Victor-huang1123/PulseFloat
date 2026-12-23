import Foundation
import PulseFloatCore
import simd

/// 配色換算成的光譜、白光與玻璃（線性色彩）。
struct PrismPalette {
    /// 低／中／高三色（sRGB 編碼）。
    let stops: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)
    let white: SIMD3<Float>
    let glass: SIMD3<Float>
    /// 光的顏色保留多少（alpha 不變）：沒有色相的配色在淺色桌布上要比桌布暗一些才看得見。
    let ink: Float

    init(_ id: PaletteID) {
        let colors = luminous(id, saturation: 0.62, boost: 0.35, light: 0.85)
        switch id {
        case .mono:
            stops = (colors.0 * SIMD3(0.86, 0.93, 1), colors.1 * SIMD3(0.74, 0.86, 1), colors.2 * SIMD3(0.66, 0.78, 1))
            ink = 0.84
        case .graphite:
            stops = (colors.0 * SIMD3(1, 0.95, 0.89), colors.1 * SIMD3(0.93, 0.96, 1), colors.2 * SIMD3(0.80, 0.88, 1))
            ink = 0.74
        case .lab:
            stops = (saturated(colors.0, floor: 0.42), saturated(colors.1, floor: 0.42), saturated(colors.2, floor: 0.55))
            ink = 0.88
        default:
            stops = colors
            ink = 1
        }
        let middle = Self.linear(stops.1)
        // 白光帶一點點冷色，玻璃厚的地方透出配色。
        white = SIMD3(0.93, 0.97, 1.0)
        glass = lifted(middle / max(1e-3, middle.max()), 0.45)
    }

    /// 頻率位置 0...1 的線性顏色。
    func linear(at position: Float) -> SIMD3<Float> {
        let t = min(1, max(0, position)) * 2
        let a = Self.linear(t < 1 ? stops.0 : stops.1), b = Self.linear(t < 1 ? stops.1 : stops.2)
        return a + (b - a) * (t < 1 ? t : t - 1)
    }

    private static func linear(_ color: SIMD3<Float>) -> SIMD3<Float> {
        func channel(_ value: Float) -> Float { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        return SIMD3(channel(color.x), channel(color.y), channel(color.z))
    }
}
