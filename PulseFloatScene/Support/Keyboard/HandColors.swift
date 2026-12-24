import PulseFloatCore
import simd

/// 左右手的顏色（sRGB）：右手取配色的亮端，左手取深端，色相與明度都分得開；低彩度的配色至少差在明度。
struct HandColors {
    let left, right: SIMD3<Float>

    init(_ id: PaletteID) {
        let colors = Palette(id).simd, weights = SIMD3<Float>(0.2126, 0.7152, 0.0722)
        // 單色、石墨、米白本來就是中性色，不加色。
        let tint: Float = id == .mono || id == .graphite || id == .lab ? 0 : 1
        let light = brightened(saturated(colors.0, floor: 0.46 * tint), floor: 0.98)
        let deep = brightened(saturated(colors.2, floor: 0.72 * tint), floor: 0.66)
        // 亮度最多是右手的六成。
        let ratio = simd_dot(deep, weights) / max(0.01, simd_dot(light, weights))
        (left, right) = (deep * min(1, 0.6 / max(0.01, ratio)), light)
    }

    func color(isLeft: Bool) -> SIMD3<Float> { isLeft ? left : right }

    /// 這隻手的音名：亮的顏色配深色的字，深的配白字；外框是手的顏色，像一小張標籤。lit 是還按著的程度 0...1。
    func tag(isLeft: Bool, lit: Float) -> (ink: SIMD3<Float>, rim: SIMD3<Float>) {
        let color = color(isLeft: isLeft)
        if simd_dot(color, SIMD3(0.2126, 0.7152, 0.0722)) > 0.58 { return (color * 0.11, lifted(color * (0.84 + 0.16 * lit), 0.35 * lit)) }
        return (lifted(color, 0.90 + 0.10 * lit), color * (0.62 + 0.30 * lit))
    }
}
