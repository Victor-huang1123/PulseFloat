import PulseFloatCore
import simd

/// 書裡用的紙。配色決定色相；飽和度與明度收在真的色紙做得到的範圍，另外配一張對比色與一張燙金。
enum PopupPaper: Int {
    case cream, low, mid, high, deep, pale, accent, foil, shade, ink
}

struct PopupTones {
    /// 線性值，順序同 `PopupPaper`。
    private(set) var papers = [SIMD4<Float>](repeating: SIMD4(1, 1, 1, 1), count: 10)
    /// 四章的頁面底色（線性）。
    private(set) var pages = [SIMD4<Float>](repeating: SIMD4(1, 1, 1, 1), count: 4)

    init(_ id: PaletteID) {
        let colors = Palette(id).simd, isNeutral = id == .mono || id == .graphite || id == .lab
        // 保留色相，換成指定的飽和度與明度；中性配色只留一點點原本的色偏。
        func paper(_ color: SIMD3<Float>, _ saturation: Float, _ value: Float) -> SIMD3<Float> {
            let high = max(1e-3, color.max()), unit = color / high, range = 1 - unit.min()
            guard range > 0.004 else { return SIMD3(repeating: value) }
            let wanted = isNeutral ? min(range, 0.14) : saturation
            return (SIMD3(repeating: 1) - (SIMD3(repeating: 1) - unit) * (wanted / range)) * value
        }
        let warmth = colors.1.x - colors.1.z, isWarm = !isNeutral && warmth > 0.12
        let cream: SIMD3<Float> = id == .mono ? [0.95, 0.95, 0.945] : [0.965, 0.94, 0.885]
        let accent: SIMD3<Float> = id == .mono ? [0.30, 0.30, 0.32] : (isNeutral ? [0.80, 0.45, 0.37] : (isWarm ? [0.16, 0.50, 0.55] : [0.93, 0.44, 0.33]))
        let foil: SIMD3<Float> = id == .mono ? [0.76, 0.77, 0.80] : [0.93, 0.72, 0.34]
        let list: [SIMD3<Float>] = [
            cream, paper(colors.0, 0.30, 0.86), paper(colors.1, 0.52, 0.80), paper(colors.2, 0.60, 0.66), paper(colors.2, 0.58, 0.27),
            simd_mix(paper(colors.1, 0.17, 0.95), cream, SIMD3(repeating: 0.25)), accent, foil, paper(colors.1, 0.56, 0.50), [0.13, 0.12, 0.16],
        ]
        for (i, c) in list.enumerated() { papers[i] = SIMD4(Self.linear(c), 1) }
        let grounds: [SIMD3<Float>] = [simd_mix(cream, paper(colors.0, 0.22, 0.92), SIMD3(repeating: 0.55)), paper(colors.1, 0.40, 0.66), paper(colors.2, 0.50, 0.62), paper(colors.2, 0.50, 0.33)]
        for (i, c) in grounds.enumerated() { pages[i] = SIMD4(Self.linear(c), 1) }
    }

    private static func linear(_ c: SIMD3<Float>) -> SIMD3<Float> {
        func one(_ v: Float) -> Float { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return SIMD3(one(c.x), one(c.y), one(c.z))
    }
}
