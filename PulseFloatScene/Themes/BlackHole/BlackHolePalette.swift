import PulseFloatCore
import simd

/// 黑洞在 8 種雕塑風格下的顏色：hot（內緣）→ mid（主體）→ cool（外緣）是盤面的溫度漸層，dust 是吸光的塵帶，nebula 是背景的星雲。
struct BlackHolePalette: Equatable {
    var hot, mid, cool, dust, nebula: SIMD3<Float>
    /// 最熱處走向白色的比例（0 保持色相）。
    var whiteHot: Float = 0.8
    /// 盤面的不透明度（淺色桌布上靠它站得住）。
    var opacity: Float = 0.96

    static func make(style: SculptureStyle, palette: PaletteID) -> BlackHolePalette {
        func tone(_ red: Float, _ green: Float, _ blue: Float) -> SIMD3<Float> { SIMD3(red, green, blue) / 255 }
        switch style {
        case .amber:
            return BlackHolePalette(hot: tone(255, 196, 104), mid: tone(255, 126, 34), cool: tone(170, 44, 12), dust: tone(44, 16, 4),
                                    nebula: tone(120, 128, 190), whiteHot: 0.7)
        case .graphite:
            return BlackHolePalette(hot: tone(232, 240, 206), mid: tone(168, 174, 176), cool: tone(82, 84, 94), dust: tone(12, 12, 15),
                                    nebula: tone(120, 126, 140), whiteHot: 0.55, opacity: 0.95)
        case .porcelain:
            return BlackHolePalette(hot: tone(255, 236, 206), mid: tone(255, 176, 104), cool: tone(176, 122, 92), dust: tone(48, 34, 28),
                                    nebula: tone(196, 186, 190), whiteHot: 0.75, opacity: 0.94)
        case .aurora:
            return BlackHolePalette(hot: tone(92, 246, 214), mid: tone(48, 140, 255), cool: tone(112, 46, 230), dust: tone(6, 10, 36),
                                    nebula: tone(130, 92, 240), whiteHot: 0.72)
        case .sakura:
            return BlackHolePalette(hot: tone(255, 190, 212), mid: tone(255, 96, 156), cool: tone(166, 36, 110), dust: tone(66, 12, 42),
                                    nebula: tone(214, 130, 200), whiteHot: 0.65, opacity: 0.93)
        case .jade:
            return BlackHolePalette(hot: tone(196, 255, 196), mid: tone(48, 204, 136), cool: tone(12, 104, 82), dust: tone(4, 30, 24),
                                    nebula: tone(70, 170, 160), whiteHot: 0.68)
        case .neon:
            return BlackHolePalette(hot: tone(40, 250, 222), mid: tone(248, 72, 184), cool: tone(108, 40, 224), dust: tone(16, 6, 36),
                                    nebula: tone(150, 80, 240), whiteHot: 0.45, opacity: 0.88)
        case .palette:
            // 配色的低／中／高：內緣用低頻端提亮，外緣用高頻端壓深。
            let colors = luminous(palette, saturation: 0.66, boost: 0.35, light: 0.9)
            return BlackHolePalette(hot: lifted(colors.0, 0.42), mid: colors.0 * 0.45 + colors.1 * 0.55, cool: colors.2 * 0.66, dust: colors.2 * 0.13,
                                    nebula: colors.2, whiteHot: 0.75, opacity: 0.91)
        }
    }
}
