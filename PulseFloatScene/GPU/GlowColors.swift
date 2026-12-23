import PulseFloatCore
import simd

/// 配色的低／中／高三色，整理成適合發光的版本：飽和度至少 floor（冰川、櫻花、抹茶的淡色端在淺色桌布上才看得出色相），
/// 本來就鮮豔的再依 boost 推得更純（白熱的光芯會沖淡顏色），太暗的提亮到 light。單色、石墨、實驗室米白本來就是中性色，不加色。
func luminous(_ id: PaletteID, saturation floor: Float, boost: Float, light: Float) -> (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>) {
    let neutral = id == .mono || id == .graphite || id == .lab
    let colors = Palette(id).simd
    func tone(_ color: SIMD3<Float>) -> SIMD3<Float> {
        guard !neutral else { return brightened(color, floor: light) }
        let now = color.max() > 1e-3 ? 1 - color.min() / color.max() : 0
        let strong = min(1, max(0, (now - 0.35) / 0.35))
        return brightened(saturated(color, floor: max(floor, now + (1 - now) * boost * strong)), floor: light)
    }
    return (tone(colors.0), tone(colors.1), tone(colors.2))
}

/// 飽和度低於 floor 時去掉一部分的白，亮度（最大通道）與色相不變；中性灰不變。
func saturated(_ color: SIMD3<Float>, floor: Float) -> SIMD3<Float> {
    let high = color.max(), range = high - color.min()
    guard range > 1e-3, range < high * floor else { return color }
    let white = high - range / floor
    return (color - white) / (high - white) * high
}

/// 太暗的顏色（石墨、抹茶的高頻端）提亮到最亮通道至少為 floor，色相不變。
func brightened(_ color: SIMD3<Float>, floor: Float) -> SIMD3<Float> {
    let high = color.max()
    return high >= floor ? color : (high > 1e-3 ? color * (floor / high) : SIMD3(repeating: floor))
}
