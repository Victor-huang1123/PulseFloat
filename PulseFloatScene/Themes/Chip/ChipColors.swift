import PulseFloatCore
import simd

/// 由三色配色推出晶片各部分的顏色：深色基板、四層金屬、時脈樹與重繞的強調色。
struct ChipColors {
    /// 熱圖低／中／高頻的顏色。
    let heat: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)
    /// 基板最暗處與被照亮處。
    let deep, tint: SIMD3<Float>
    let metal: [SIMD3<Float>]
    let clock, accent: SIMD3<Float>

    init(_ palette: PaletteID) {
        let glow = luminous(palette, saturation: 0.72, boost: 0.3, light: 0.86)
        // 沒有色相的配色只能靠亮度分層次：熱圖壓暗，時脈脈衝才跳得出來。
        let isNeutral = palette == .mono || palette == .graphite || palette == .lab, dim: Float = isNeutral ? 0.66 : 1
        heat = (glow.0 * dim, glow.1 * dim, glow.2 * dim)
        let middle = heat.1
        deep = middle * 0.055 + SIMD3(0.012, 0.014, 0.020)
        tint = middle * 0.64 + SIMD3(repeating: 0.08)
        metal = [lifted(heat.2, 0.05) * 0.72, lifted(heat.1, 0.05) * 0.80, lifted(heat.0, 0.05) * 0.90, lifted(heat.1, 0.18) * 0.95]
        clock = lifted(glow.0, 0.62)
        accent = lifted(glow.2, 0.30)
    }
}
