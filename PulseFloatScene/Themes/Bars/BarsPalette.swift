import PulseFloatCore
import simd

/// 直條用的顏色：每柱四個色調（由配色推導）。sRGB 編碼 0...1。
struct BarsPalette {
    /// 柱身、上緣亮部、深而飽和的玻璃邊（淺色桌布靠它分出輪廓）、光暈。
    struct Tones {
        var body, hot, deep, glow: SIMD3<Float>
    }

    private let palette: Palette

    init(_ id: PaletteID) { palette = Palette(id) }

    func tones(at t: Float) -> Tones {
        var body = palette.simd(at: t)
        // 太暗的顏色（石墨、抹茶的高音端）在深色桌布上會消失。
        let floor: Float = 0.4, luma = Self.luma(body)
        if luma < floor { body = lifted(body, (floor - luma) / (1 - luma)) }
        // 管底與光暈往配色的下一段借色相：很淡的顏色（冰川、抹茶的低音端）才有顏色，
        // 黃、橘變暗時也才不會變成咖啡色。下一段若是混濁的中間色（新東京）就不借。
        let pale = 1 - BarsWave.smooth(0.35, 0.8, Self.saturation(body))
        let ahead = palette.simd(at: min(1, t + 0.3 + 0.42 * pale))
        let clean = BarsWave.smooth(0.35, 0.7, Self.saturation(ahead))
        let next = Self.saturated(ahead, 1.4)
        let rich = Self.saturated(body + (next - body) * (0.72 * pale + 0.4 * (1 - pale) * clean), 1.25)
        return Tones(body: body, hot: lifted(body, 0.78), deep: rich * 0.8, glow: Self.bright(rich))
    }

    static func luma(_ c: SIMD3<Float>) -> Float { simd_dot(c, SIMD3(0.2126, 0.7152, 0.0722)) }
    static func saturation(_ c: SIMD3<Float>) -> Float { c.max() > 0 ? (c.max() - c.min()) / c.max() : 0 }
    /// 以亮度為軸放大彩度。
    private static func saturated(_ c: SIMD3<Float>, _ amount: Float) -> SIMD3<Float> {
        let gray = SIMD3<Float>(repeating: luma(c))
        return simd_clamp(gray + (c - gray) * amount, SIMD3(repeating: 0), SIMD3(repeating: 1))
    }
    /// 保持色相，最亮的通道拉到 1。
    private static func bright(_ c: SIMD3<Float>) -> SIMD3<Float> { c / max(0.2, c.max()) }
}
