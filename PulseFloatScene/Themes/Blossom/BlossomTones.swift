import PulseFloatCore
import simd

/// 配色換算成夜櫻的顏色（sRGB 編碼值）：花瓣的主色由左到右走過配色的三色，陰影、夜色與樹皮都帶同一個色相。
struct BlossomTones: BitwiseCopyable {
    /// 花瓣主色（低／中／高）。
    var body0, body1, body2: SIMD4<Float>
    /// 被光打透時的淡色。
    var pale: SIMD4<Float>
    /// 沒有光的花。
    var shadow: SIMD4<Float>
    /// 花心。
    var heart: SIMD4<Float>
    /// 花蕊。
    var gold: SIMD4<Float>
    /// 地燈。
    var lamp: SIMD4<Float>
    /// 樹冠裡的夜色與水。
    var night: SIMD4<Float>
    /// 樹皮。
    var bark: SIMD4<Float>
    /// 青苔與葉子。
    var moss: SIMD4<Float>

    init(_ id: PaletteID) {
        let c = luminous(id, saturation: 0.36, boost: 0.1, light: 0.82)
        let neutral = id == .mono || id == .graphite || id == .lab
        var body = c
        var pale = lifted(c.0 * 0.5 + c.1 * 0.5, 0.80)
        var heart = SIMD3<Float>(0.86, 0.20, 0.42), gold = SIMD3<Float>(1.0, 0.84, 0.50)
        var lamp = lifted(c.0, 0.35), moss = SIMD3<Float>(0.20, 0.27, 0.15)
        var deep = saturated(c.2, floor: neutral ? 0 : 0.6)
        switch id {
        case .sakura:
            body = (SIMD3(1.0, 0.67, 0.78), SIMD3(1.0, 0.62, 0.755), SIMD3(0.97, 0.62, 0.85))
            pale = SIMD3(1.0, 0.92, 0.945)
            lamp = SIMD3(1.0, 0.76, 0.66)
            deep = SIMD3(0.52, 0.25, 0.52)
        case .glacier:
            body = (SIMD3(0.70, 0.88, 1.0), SIMD3(0.56, 0.79, 1.0), SIMD3(0.50, 0.66, 1.0))
            pale = SIMD3(0.92, 0.975, 1.0)
            heart = SIMD3(0.88, 0.42, 0.62)
            lamp = SIMD3(0.78, 0.90, 1.0)
            deep = SIMD3(0.24, 0.40, 0.90)
        case .ember:
            body = (SIMD3(1.0, 0.70, 0.26), SIMD3(1.0, 0.48, 0.24), SIMD3(1.0, 0.36, 0.44))
            pale = SIMD3(1.0, 0.90, 0.66)
            heart = SIMD3(0.80, 0.10, 0.12)
            deep = SIMD3(0.75, 0.16, 0.20)
        case .matcha:
            body = (SIMD3(0.80, 0.93, 0.66), SIMD3(0.62, 0.88, 0.68), SIMD3(0.42, 0.78, 0.60))
            pale = SIMD3(0.96, 1.0, 0.90)
            heart = SIMD3(0.90, 0.46, 0.52)
            deep = SIMD3(0.16, 0.44, 0.34)
        case .mono, .graphite, .lab:
            body = (c.0 * 0.80, c.0 * 0.76, c.0 * 0.72)
            pale = lifted(c.0, 0.5)
            heart = c.0 * 0.26
            gold = lifted(c.0, 0.3)
            deep = c.1 * 0.62
            moss = SIMD3(repeating: 0.22)
            if id == .lab { gold = SIMD3(0.89, 0.94, 0.55) }
        default: break
        }
        if neutral { lamp = lifted(c.0, 0.4) }
        func pack(_ v: SIMD3<Float>) -> SIMD4<Float> { SIMD4(v, 1) }
        (body0, body1, body2) = (pack(body.0), pack(body.1), pack(body.2))
        self.pale = pack(pale)
        shadow = pack(deep * 0.34 + SIMD3(0.02, 0.02, 0.045))
        self.heart = pack(heart)
        self.gold = pack(gold)
        self.lamp = pack(lamp)
        night = pack(deep * 0.115 + SIMD3(0.014, 0.016, 0.030))
        bark = pack(SIMD3(0.27, 0.20, 0.17) * 0.75 + deep * 0.10)
        self.moss = pack(moss)
    }
}
