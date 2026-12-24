import PulseFloatCore
import simd

/// 地形在某個雕塑風格與配色下的顏色（sRGB 編碼值）。
///
/// 深色風格（石墨、極光、霓虹、配色）是夜裡的發光地景；亮色風格（白瓷、櫻花、琥珀、翡翠）是有月光照著的實體，線條改用墨色，只有峰頂發光。
struct TerrainTones: BitwiseCopyable {
    /// 谷底與峰頂的地面；w 是不透明度。
    var ground, summit: SIMD4<Float>
    /// 稜線沿頻率軸低／中／高的顏色；low.w 是 1 表示亮色風格。
    var low, middle, high: SIMD4<Float>
    /// 最高的稜線、大鼓的浪；w 是峰頂混入的比例。
    var hot, pulse: SIMD4<Float>
    /// 谷裡的霧；w 是濃度。
    var mist: SIMD4<Float>
    /// 地平線的光沿方位左／中／右。
    var skyLow, skyMiddle, skyHigh: SIMD4<Float>
    /// 月亮（爆點時的太陽）；w 沒有用到。
    var moon: SIMD4<Float>

    static func make(style: SculptureStyle, palette: PaletteID, surface: TerrainSurface) -> TerrainTones {
        let colors = SculptureStyleColors.of(style), look = SceneMaterials.look(style: style, palette: palette)
        let isSurface = surface == .surface
        var sky = luminous(palette, saturation: 0.62, boost: 0.5, light: 0.85)
        if case .gradient = colors.fill { sky = vivid(look) }
        if case .glow = colors.fill { sky = vivid(look) }
        let mist = saturated(sky.1, floor: 0.45)
        let ink = colors.ink.0.simd, accent = colors.accent.simd
        if look.isLight {
            let base = look.baseColor(at: 0.55).simd, white = SIMD3<Float>(repeating: 1)
            let shade = mix(base * 0.62, sky.1, 0.12)
            return TerrainTones(
                ground: SIMD4(shade, isSurface ? 0.88 : 0.96), summit: SIMD4(mix(look.baseColor(at: 0.2).simd, white, 0.35), isSurface ? 0.86 : 0.97),
                low: SIMD4(ink, 1), middle: SIMD4(ink, 0), high: SIMD4(ink, 0),
                hot: SIMD4(accent, 0.6), pulse: SIMD4(accent, 1),
                mist: SIMD4(mix(mist, base, 0.45), 0.72), skyLow: SIMD4(sky.0, 0), skyMiddle: SIMD4(sky.1, 0), skyHigh: SIMD4(sky.2, 0),
                moon: SIMD4(mix(accent, SIMD3(1, 0.98, 0.94), 0.86), 0))
        }
        var lines = sky, hot = colors.pulse.simd, isSolid = false
        if case .solid = colors.fill { (lines, hot, isSolid) = ((ink, ink, ink), accent, true) }
        if case .palette = colors.fill { hot = lifted(sky.0, 0.55) }
        let deep = mix(isSolid ? look.baseColor(at: 0.5).simd * 0.22 : sky.1 * 0.05, SIMD3(0.02, 0.025, 0.04), 0.4)
        let tall = isSolid ? look.baseColor(at: 0.5).simd * 0.55 : sky.1 * 0.13
        return TerrainTones(
            ground: SIMD4(isSurface ? mix(deep, sky.2, 0.16) : deep, isSurface ? 0.84 : 0.88), summit: SIMD4(isSurface ? mix(tall, sky.1, 0.4) : tall, isSurface ? 0.78 : 0.86),
            low: SIMD4(lines.0, 0), middle: SIMD4(lines.1, 0), high: SIMD4(lines.2, 0),
            hot: SIMD4(hot, 0.6), pulse: SIMD4(isSolid ? accent : lifted(sky.0, 0.45), 1),
            mist: SIMD4(mist, 0.5), skyLow: SIMD4(sky.0, 0), skyMiddle: SIMD4(sky.1, 0), skyHigh: SIMD4(sky.2, 0),
            moon: SIMD4(isSolid ? mix(accent, SIMD3(1, 0.98, 0.9), 0.6) : lifted(sky.0, 0.62), 0))
    }

    /// 漸層風格自己的三個光色，整理成適合發光的飽和度。
    private static func vivid(_ look: SceneLook) -> (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>) {
        func tone(_ t: Double) -> SIMD3<Float> { brightened(saturated(look.glowColor(at: t).simd, floor: 0.6), floor: 0.85) }
        return (tone(0), tone(0.5), tone(1))
    }

    private static func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> { a + (b - a) * t }
}
