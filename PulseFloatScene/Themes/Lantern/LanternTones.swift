import PulseFloatCore
import simd

/// 配色換算成天燈的顏色（sRGB 編碼值）：夜色、霧與山帶著配色的色相，紙燈六種紙色裡一半是傳統的橘紅與琥珀，火永遠是火的顏色。
struct LanternTones: BitwiseCopyable {
    /// 天頂、地平線上方、霧、近山。
    var night, sky, haze, ridge: SIMD4<Float>
    var window: SIMD4<Float>
    var flame: SIMD4<Float>
    /// 燈聚成的月亮周圍的暈。
    var moon: SIMD4<Float>
    var paper0, paper1, paper2, paper3, paper4, paper5: SIMD4<Float>

    init(_ id: PaletteID) {
        let neutral = id == .mono || id == .graphite || id == .lab
        let c = luminous(id, saturation: 0.45, boost: 0.1, light: 0.85)
        // 夜色取配色裡最冷、最深的一色。
        var hue = saturated(c.2, floor: neutral ? 0 : 0.72)
        var classic = SIMD3<Float>(1.0, 0.36, 0.10), amber = SIMD3<Float>(1.0, 0.58, 0.17), red = SIMD3<Float>(1.0, 0.23, 0.12)
        var flame = SIMD3<Float>(1.0, 0.74, 0.34)
        // 染色的紙被暖光照透：往火的顏色靠一點。
        var dyed = (c.0, c.1, c.2)
        switch id {
        case .aurora:
            hue = SIMD3(0.10, 0.42, 0.62)
            dyed = (SIMD3(0.30, 0.90, 0.62), SIMD3(0.34, 0.62, 1.0), SIMD3(0.80, 0.42, 0.98))
        case .glacier:
            hue = SIMD3(0.17, 0.36, 0.78)
            dyed = (SIMD3(1.0, 0.80, 0.54), SIMD3(0.42, 0.68, 1.0), SIMD3(0.42, 0.48, 1.0))
        case .ember:
            hue = SIMD3(0.42, 0.20, 0.44)
            dyed = (SIMD3(1.0, 0.76, 0.22), SIMD3(1.0, 0.42, 0.20), SIMD3(1.0, 0.24, 0.46))
        case .sakura:
            hue = SIMD3(0.42, 0.26, 0.66)
            dyed = (SIMD3(1.0, 0.70, 0.76), SIMD3(1.0, 0.46, 0.62), SIMD3(0.80, 0.50, 1.0))
        case .sunset:
            hue = SIMD3(0.40, 0.20, 0.70)
            dyed = (SIMD3(1.0, 0.70, 0.12), SIMD3(1.0, 0.36, 0.10), SIMD3(0.70, 0.36, 1.0))
        case .matcha:
            hue = SIMD3(0.12, 0.42, 0.36)
            dyed = (SIMD3(0.94, 0.94, 0.66), SIMD3(0.58, 0.88, 0.50), SIMD3(0.34, 0.76, 0.52))
        case .neotokyo:
            hue = SIMD3(0.34, 0.20, 0.72)
            dyed = (SIMD3(0.16, 0.92, 0.80), SIMD3(1.0, 0.38, 0.72), SIMD3(0.64, 0.44, 1.0))
        case .mono, .graphite, .lab:
            // 低彩度的配色：白棉紙裡一點燭光的暖。
            hue = id == .lab ? SIMD3(0.42, 0.43, 0.38) : SIMD3(0.36, 0.40, 0.48)
            if id == .graphite { hue = SIMD3(repeating: 0.38) }
            classic = SIMD3(0.90, 0.66, 0.44)
            amber = SIMD3(0.92, 0.77, 0.56)
            red = SIMD3(0.82, 0.56, 0.38)
            flame = SIMD3(0.92, 0.76, 0.52)
            dyed = (SIMD3(0.88, 0.83, 0.74), SIMD3(0.74, 0.74, 0.75), id == .lab ? SIMD3(0.74, 0.82, 0.44) : SIMD3(0.62, 0.67, 0.76))
        }
        func pack(_ v: SIMD3<Float>) -> SIMD4<Float> { SIMD4(v, 1) }
        night = pack(hue * 0.075 + SIMD3(0.010, 0.012, 0.020))
        sky = pack(hue * 0.40 + SIMD3(0.012, 0.014, 0.022))
        haze = pack(hue * 0.62 + SIMD3(repeating: 0.17))
        ridge = pack(hue * 0.085 + SIMD3(0.012, 0.014, 0.020))
        window = pack(neutral ? SIMD3(1.0, 0.86, 0.64) : SIMD3(1.0, 0.70, 0.32))
        self.flame = pack(flame)
        moon = pack(neutral ? SIMD3(0.90, 0.82, 0.70) : SIMD3(1.0, 0.62, 0.26))
        paper0 = pack(classic)
        paper1 = pack(amber)
        paper2 = pack(dyed.1)
        paper3 = pack(red)
        paper4 = pack(dyed.0)
        paper5 = pack(dyed.2)
    }
}
