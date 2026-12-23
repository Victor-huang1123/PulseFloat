import PulseFloatCore
import simd

/// 示波器的兩種磷光：剛被打到時最亮的顏色，與慢慢褪去的另一個色相。
struct ScopeTones {
    let trace, afterglow, figure, figureGlow, glass: SIMD3<Float>

    init(_ id: PaletteID) {
        let c = luminous(id, saturation: 0.50, boost: 0.35, light: 0.85)
        func luma(_ v: SIMD3<Float>) -> Float { simd_dot(v, SIMD3(0.2126, 0.7152, 0.0722)) }
        // 光束用配色兩端較亮的一個，餘暉用另一端。
        let isLowBrighter = luma(c.0) >= luma(c.2)
        trace = isLowBrighter ? c.0 : c.2
        afterglow = saturated(isLowBrighter ? c.2 : c.0, floor: id == .mono || id == .graphite ? 0 : 0.6)
        figure = lifted(afterglow + (c.1 - afterglow) * 0.30, 0.06)
        figureGlow = afterglow
        glass = SIMD3(0.018, 0.022, 0.030) + afterglow * 0.016
    }
}
