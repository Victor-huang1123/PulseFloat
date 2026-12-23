import PulseFloatCore
import simd

/// 由配色推出的水、石、苔、花與魚的顏色（sRGB）。池水完全跟著配色，錦鯉只往配色偏一點，才仍是錦鯉。
struct KoiTones {
    var deep, shallow, sky, glint, stone, moss, lotus, gold: SIMD3<Float>
    /// 配色有多少色相可用 0...1；單色配色的魚也跟著褪色，只留一點朱紅。
    private let chroma: Float
    private let tint: SIMD3<Float>

    init(_ palette: PaletteID) {
        let (low, mid, high) = Palette(palette).simd
        func hue(_ c: SIMD3<Float>) -> SIMD3<Float> { c / max(0.05, c.max()) }
        let spread = mid.max() > 0.02 ? (mid.max() - mid.min()) / mid.max() : 0
        chroma = min(1, spread * 1.8)
        tint = hue(mid)
        let water = hue(low * 0.6 + mid * 0.4)
        // 暖色的池水會變成泥水：往暮色的紫靠過去，暖意留給光與倒影。
        let warmth = max(0, water.x - water.z) * chroma
        let natural = SIMD3<Float>(0.30, 0.78, 0.86) * (1 - warmth) + SIMD3(0.44, 0.36, 0.80) * warmth, keep = 0.28 * chroma + 0.50 * warmth
        let base = water * (1 - keep) + natural * keep
        deep = base * base * SIMD3(0.070, 0.105, 0.135) + SIMD3(0.004, 0.010, 0.016)
        shallow = base * SIMD3(0.36, 0.44, 0.48)
        sky = lifted(hue(mid * 0.5 + high * 0.5), 0.28) * 0.92
        glint = lifted(hue(high * 0.55 + mid * 0.45), 0.45)
        let neutral = SIMD3<Float>(repeating: 1)
        stone = (SIMD3(0.46, 0.45, 0.44) * 0.72 + hue(low) * 0.10) * neutral
        let green = SIMD3<Float>(0.22, 0.40, 0.20)
        let grey = SIMD3<Float>(repeating: 0.32)
        moss = (green * (0.35 + 0.65 * chroma) + grey * 0.65 * (1 - chroma)) * 0.76 + tint * 0.075
        let pink = SIMD3<Float>(0.95, 0.42, 0.58)
        lotus = pink * (0.72 - 0.42 * (1 - chroma)) + hue(high) * (0.26 + 0.40 * (1 - chroma))
        gold = SIMD3<Float>(1.0, 0.70, 0.24) * (0.92 - 0.52 * (1 - chroma)) + hue(high) * (0.08 + 0.48 * (1 - chroma))
    }

    private func shifted(_ c: SIMD3<Float>, _ amount: Float) -> SIMD3<Float> {
        let grey = SIMD3<Float>(repeating: (c * SIMD3(0.30, 0.59, 0.11)).sum())
        let faded = c + (grey - c) * (1 - chroma) * 0.55
        return faded * (1 - amount) + faded * tint * amount * 1.15
    }

    /// 底色、斑紋、第三色。
    func fish(_ pattern: KoiBreed.Pattern) -> (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>) {
        let white = shifted(SIMD3(0.97, 0.94, 0.90), 0.14), red = shifted(SIMD3(0.93, 0.25, 0.10), 0.10)
        let ink = shifted(SIMD3(0.075, 0.08, 0.10), 0.2)
        return switch pattern {
        case .kohaku, .sanke, .showa, .tancho: (white, red, ink)
        case .ogon: (shifted(SIMD3(1.0, 0.74, 0.26), 0.06), shifted(SIMD3(0.92, 0.48, 0.10), 0.06), ink)
        case .asagi: (white * 0.95, shifted(SIMD3(0.90, 0.38, 0.17), 0.10), shifted(SIMD3(0.34, 0.47, 0.60), 0.25))
        case .utsuri: (shifted(SIMD3(0.98, 0.80, 0.40), 0.08), shifted(SIMD3(0.98, 0.72, 0.24), 0.08), ink)
        }
    }

    static func packed(_ c: SIMD3<Float>) -> SIMD4<Float> { SIMD4(c, 1) }
}
