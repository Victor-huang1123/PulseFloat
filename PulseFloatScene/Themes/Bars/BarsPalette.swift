import PulseFloatCore
import simd

/// 直條用的顏色：每柱五個色調（由配色推導）。sRGB 編碼 0...1。
///
/// 柱子像裝著光的玻璃管：芯可以很淡，管壁一定是飽和（中性配色則是較深）的顏色。
/// 深色桌布上看起來是冰亮的芯，淺色桌布上靠管壁分出輪廓，冰川、櫻花、抹茶的淡色端才不會消失。
struct BarsPalette {
    struct Tones: Equatable {
        /// 管芯、最亮的液面與反光、管壁與峰值帽的外緣、管底、光暈。
        var body, hot, wall, deep, glow: SIMD3<Float>
    }

    private let palette: Palette
    /// 單色、石墨、實驗室米白：沒有色相可用。
    let isNeutral: Bool
    /// 三個顏色裡最低與最高的飽和度。整組都鮮豔的配色（新東京）在兩色交界也要維持鮮豔，不能混成灰色；
    /// 柔和的配色（抹茶、櫻花）管底也不能比配色本身鮮豔太多。
    private let vividness: Float
    private let richness: Float

    init(_ id: PaletteID) {
        palette = Palette(id)
        isNeutral = id == .mono || id == .graphite || id == .lab
        let colors = palette.simd
        let saturations = SIMD3(Self.saturation(colors.0), Self.saturation(colors.1), Self.saturation(colors.2))
        vividness = saturations.min()
        richness = saturations.max()
    }

    func tones(at t: Float) -> Tones {
        let color = palette.simd(at: t)
        if isNeutral {
            // 沒有色相可用，靠明暗分出管壁。
            let base = brightened(color, floor: 0.62)
            return Tones(body: base * 0.92, hot: lifted(base, 0.8), wall: base * 0.6, deep: base * 0.48, glow: brightened(color, floor: 0.85))
        }
        // 管壁往配色的下一段借一點色相：黃、橘才不會顯得髒；下一段若是混濁的中間色就不借。
        let ahead = palette.simd(at: min(1, t + 0.35))
        let pale = 1 - BarsWave.smooth(0.35, 0.7, Self.saturation(color)), clean = BarsWave.smooth(0.35, 0.7, Self.saturation(ahead))
        let own = Self.vivid(color), next = Self.vivid(ahead)
        let rich = saturated(own + (next - own) * (0.22 * pale + 0.42 * (1 - pale) * clean), floor: Self.floor(color))
        let light = rich / rich.max()
        let body = brightened(saturated(color, floor: 0.17 + 0.55 * vividness), floor: 0.72)
        // 管底像光穿過厚冰：每個通道各自被吸收，越深越純，而不是單純變暗變灰；本來就很純的顏色少吸收一點。
        let absorbed = light * light + (light - light * light) * (0.12 + 0.38 * (1 - pale))
        let excess = Self.saturation(absorbed) / min(0.92, richness + 0.12)
        let deep = excess > 1 ? 1 - (1 - absorbed) / excess : absorbed
        return Tones(body: body, hot: lifted(body, 0.8), wall: Self.dimmed(rich * 0.97, 0.7), deep: Self.dimmed(deep * 0.8, 0.46), glow: light)
    }

    static func saturation(_ c: SIMD3<Float>) -> Float { c.max() > 0 ? (c.max() - c.min()) / c.max() : 0 }
    /// 管壁飽和度的下限。同樣的飽和度，綠色看起來比藍色、粉紅刺眼得多，所以綠色低一些。
    private static func floor(_ c: SIMD3<Float>) -> Float { 0.54 - 0.2 * max(0, c.y - max(c.x, c.z)) / max(c.max() - c.min(), 1e-3) }
    private static func vivid(_ c: SIMD3<Float>) -> SIMD3<Float> { brightened(saturated(c, floor: floor(c)), floor: 0.82) }
    /// 壓低到指定的亮度以下：黃、綠在淺色桌布上才有足夠的對比。
    private static func dimmed(_ c: SIMD3<Float>, _ ceiling: Float) -> SIMD3<Float> { c * min(1, ceiling / max(simd_dot(c, SIMD3(0.2126, 0.7152, 0.0722)), 1e-3)) }
}
