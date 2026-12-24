import PulseFloatCore
import simd

/// 一種雕塑風格的材質：八種都是同一團粒子，換的是顏色、受光的方式、顆粒大小與光暈。
struct ParticleSphereMaterial: Equatable {
    /// 低／中／高三色、熱色（大鼓、星芒）與它的份量、暗面。
    var low, mid, high, hot, shade: SIMD3<Float>
    var heat: Float = 0.8
    /// 粒子大小的倍率。
    var grain: Float = 1
    /// 粒子離開曲線多遠；小的線條像燈管，大的像絨毛。
    var spread: Float = 1
    /// 0 是純粹的光（淺色桌布上只留顏色），1 是不透明的實體。
    var solid: Float
    var bloom: Float
    /// 漫射、鏡面、邊緣透光、環境光。
    var light: SIMD4<Float>

    static func make(style: SculptureStyle, palette: PaletteID) -> ParticleSphereMaterial {
        func tone(_ red: Float, _ green: Float, _ blue: Float) -> SIMD3<Float> { SIMD3(red, green, blue) / 255 }
        let accent = SculptureStyleColors.of(style).accent.simd
        switch style {
        case .porcelain:
            // 白瓷珠：暖白的受光面、褐灰的暗面，琥珀色的熱。
            return .init(low: tone(246, 220, 186), mid: tone(238, 230, 218), high: tone(204, 216, 232), hot: accent, shade: tone(74, 60, 56),
                         heat: 0.9, grain: 1.12, solid: 0.95, bloom: 0.30, light: SIMD4(0.92, 0.20, -0.42, 0.05))
        case .graphite:
            // 鋼珠：冷灰、強鏡面，萊姆綠的能量。
            return .init(low: tone(140, 152, 178), mid: tone(172, 184, 208), high: tone(206, 214, 230), hot: tone(192, 228, 72), shade: tone(16, 18, 24),
                         heat: 1, grain: 1.05, solid: 0.95, bloom: 0.35, light: SIMD4(0.80, 1.20, 0.34, 0.08))
        case .aurora:
            return .init(low: tone(24, 236, 186), mid: tone(44, 142, 255), high: tone(172, 78, 255), hot: tone(214, 255, 244), shade: tone(8, 22, 84),
                         heat: 0.7, solid: 0.42, bloom: 0.95, light: SIMD4(0.62, 0.15, 0.55, 0.22))
        case .sakura:
            // 花瓣：大顆、柔軟、深玫瑰色的暗面。
            return .init(low: tone(255, 150, 184), mid: tone(255, 178, 202), high: tone(242, 160, 226), hot: tone(255, 66, 124), shade: tone(128, 24, 72),
                         heat: 0.95, grain: 1.34, spread: 1.7, solid: 0.8, bloom: 0.40, light: SIMD4(0.80, 0.05, 0.35, 0.16))
        case .amber:
            // 琥珀：光從裡面透出來，邊緣最亮。
            return .init(low: tone(255, 206, 92), mid: tone(255, 156, 38), high: tone(226, 92, 22), hot: tone(255, 240, 176), shade: tone(92, 28, 6),
                         heat: 0.8, grain: 1.05, solid: 0.7, bloom: 0.75, light: SIMD4(0.42, 0.55, 0.95, 0.24))
        case .jade:
            return .init(low: tone(184, 244, 196), mid: tone(82, 204, 146), high: tone(34, 140, 106), hot: tone(238, 255, 176), shade: tone(6, 52, 40),
                         heat: 0.85, grain: 1.16, solid: 0.85, bloom: 0.42, light: SIMD4(0.70, 0.45, 0.45, 0.14))
        case .neon:
            // 霓虹管：線條收得很緊，管子之間全黑。
            return .init(low: tone(0, 250, 220), mid: tone(255, 58, 176), high: tone(138, 72, 255), hot: tone(255, 226, 255), shade: tone(24, 6, 58),
                         heat: 0.6, grain: 0.98, spread: 0.35, solid: 0.35, bloom: 1.35, light: SIMD4(0.35, 0, 0.60, 0.42))
        case .palette:
            let colors = luminous(palette, saturation: 0.62, boost: 0.35, light: 0.86)
            let neutral = palette == .mono || palette == .graphite || palette == .lab
            return .init(low: colors.0, mid: colors.1, high: colors.2, hot: lifted(colors.0, 0.50), shade: (colors.1 * 0.22 + colors.2 * 0.08),
                         heat: 0.75, solid: neutral ? 0.85 : 0.45, bloom: neutral ? 0.5 : 0.85, light: SIMD4(0.66, 0.25, 0.45, 0.20))
        }
    }
}
