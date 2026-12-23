import PulseFloatCore
import simd

/// 配色換算成火的溫度：羽根最深、羽身飽和、羽尖明亮、火芯最熱；金色只用在喙、眼與羽軸。
struct PhoenixTones {
    let deep, body, bright, hot, gold: SIMD3<Float>
    let isNeutral: Bool

    init(_ id: PaletteID) {
        let base = luminous(id, saturation: 0.55, boost: 0.35, light: 0.85), pale = luminous(id, saturation: 0.20, boost: 0.1, light: 0.92)
        isNeutral = id == .mono || id == .graphite || id == .lab
        switch id {
        case .mono, .graphite, .lab:
            // 中性配色是銀鳳凰：靠明暗分層，淺色桌布上羽根要夠深。
            let tint: SIMD3<Float> = id == .lab ? SIMD3(1.0, 0.955, 0.87) : SIMD3(0.93, 0.965, 1.0)
            let strength: Float = id == .graphite ? 0.86 : 1
            deep = tint * 0.17
            body = tint * 0.54 * strength
            bright = tint * 0.88 * strength
            hot = lifted(tint, 0.3)
            gold = id == .lab ? base.2 : (id == .mono ? SIMD3(0.98, 0.95, 0.88) : SIMD3(0.96, 0.86, 0.68))
        default:
            let warm = id == .ember || id == .sunset
            deep = (base.2 * 0.80 + base.1 * 0.20) * (warm ? 0.38 : 0.25)
            body = warm ? base.1 * 0.62 + base.2 * 0.34 : (id == .sakura ? base.1 * 0.74 + base.2 * 0.14 : base.1 * 0.50 + base.2 * 0.40)
            bright = warm ? base.0 * 0.80 + base.1 * 0.22 : pale.0 * 0.86 + base.1 * 0.14
            hot = warm ? lifted(base.0, 0.34) : lifted(pale.0, 0.45)
            gold = warm ? lifted(base.0, 0.30) : SIMD3(1.0, 0.84, 0.55)
        }
    }
}
