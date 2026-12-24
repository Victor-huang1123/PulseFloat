import PulseFloatCore
import simd

/// 由配色推出的夜空、雲、月光與星雲。
struct WhaleTones {
    let low, mid, high: SIMD3<Float>
    let deep, mist, moon: SIMD3<Float>
    let isNeutral: Bool

    init(_ id: PaletteID) {
        isNeutral = id == .mono || id == .graphite || id == .lab
        let glow = luminous(id, saturation: 0.62, boost: 0.35, light: 0.92)
        (low, mid, high) = (glow.0, glow.1, glow.2)
        // 夜色取低頻端的色相，混一點深藍再拉回飽和度：暖色配色是梅紫的夜，不是灰褐。
        let blend = low * 0.6 + mid * 0.4, hue = blend / max(0.05, blend.max())
        let night = isNeutral ? SIMD3<Float>(0.72, 0.80, 1.0) : SIMD3<Float>(0.30, 0.42, 1.0)
        let mixed = hue + (night - hue) * (isNeutral ? 0.35 : 0.42), tint = isNeutral ? mixed : saturated(mixed, floor: 0.68)
        deep = tint * tint * 0.105 + SIMD3(0.004, 0.006, 0.014)
        mist = tint * 0.40 + SIMD3(0.02, 0.03, 0.05)
        moon = lifted(high + (SIMD3(0.86, 0.93, 1.0) - high) * 0.55, 0.30)
    }
}
