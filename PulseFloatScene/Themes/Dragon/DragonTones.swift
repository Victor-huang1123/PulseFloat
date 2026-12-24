import PulseFloatCore
import simd

/// 配色決定牠是誰：鱗、發光色、鬃毛、雲與一種貴金屬。都是線性色彩。
struct DragonTones: BitwiseCopyable {
    var deep, main, glow, metal, mane, cloudLow, cloudHigh, gold: SIMD4<Float>
    var pearl: SIMD4<Float>

    init(_ palette: PaletteID) {
        let c: [UInt32] = switch palette {
        // 順序：鱗的暗部、鱗、發光、金屬、鬃毛、雲的暗部、雲的亮部、金箔、龍珠
        case .glacier: [0x0A2A52, 0x2C82C9, 0x5FD8FF, 0xDCE9F5, 0xD6E8FF, 0x1A3270, 0xC2DCFF, 0xFFCB6B, 0xFFE2A6]
        case .ember: [0x4C0A08, 0xC9301A, 0xFF9A2E, 0xFFC457, 0xFFB46A, 0x4A1B26, 0xF7B894, 0xFFC24A, 0xFFD87A]
        case .matcha: [0x0B3D2C, 0x36A074, 0x9BF0A8, 0xEBCB76, 0xE4F2D2, 0x1F4A3C, 0xC4E6C6, 0xFFD062, 0xFFEDAE]
        case .aurora: [0x07323F, 0x12A08E, 0x3FF2CF, 0xD3DCFF, 0xA98CFF, 0x23306B, 0x9CB9FA, 0xFFD27A, 0xD8C2FF]
        case .mono: [0x07080B, 0x343A45, 0xEAF0F8, 0xD6DCE6, 0xE4E8EE, 0x474D59, 0xE6EAF1, 0xF4EFE2, 0xFFFFFF]
        case .lab: [0x38301F, 0x8E8058, 0xD6EC62, 0xDDBB6C, 0xF2ECDD, 0x686051, 0xF0E9D8, 0xEFC870, 0xEFF7B0]
        case .sakura: [0x55153C, 0xD8507F, 0xFF9DC6, 0xF3CDA4, 0xFFDDE8, 0x5E3260, 0xFFC9DC, 0xFFCF90, 0xFFE4C4]
        case .sunset: [0x47103E, 0xD6430F, 0xFFB01A, 0xFFCB55, 0xA46BF0, 0x4B2465, 0xF9AC86, 0xFFC547, 0xFFE08A]
        case .neotokyo: [0x1C1050, 0x5A36C8, 0x10F0D2, 0xC9D6FF, 0xF067BC, 0x2C1D66, 0xB88AF8, 0xFFB6E4, 0xFFA6DC]
        case .graphite: [0x0E0E0F, 0x4A4B4E, 0xE8E8E8, 0xCDBB92, 0xBDBDBD, 0x3C3C3E, 0xD0D0D0, 0xD9C08A, 0xF6EEDC]
        }
        func linear(_ i: Int) -> SIMD4<Float> {
            let hex = i < c.count ? c[i] : 0
            let rgb = SIMD3<Float>(Float((hex >> 16) & 255), Float((hex >> 8) & 255), Float(hex & 255)) / 255
            func channel(_ v: Float) -> Float { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return SIMD4(channel(rgb.x), channel(rgb.y), channel(rgb.z), 1)
        }
        deep = linear(0)
        main = linear(1)
        glow = linear(2)
        metal = linear(3)
        mane = linear(4)
        cloudLow = linear(5)
        cloudHigh = linear(6)
        gold = linear(7)
        pearl = linear(8)
    }
}
