import PulseFloatCore
import simd

/// 配色換算成的燈光：低／中／高頻側各一盞有色柔光箱，加上一盞接近白的主燈（線性色彩）。
struct FerroLook {
    var low, mid, high, key: SIMD3<Float>
    var exposure: Float = 1.15
    var film: Float = 0.32
    var halo: Float = 0.5

    init(_ id: PaletteID) {
        let colors = luminous(id, saturation: 0.55, boost: 0.35, light: 0.85)
        low = Self.linear(colors.0)
        mid = Self.linear(colors.1)
        high = Self.linear(colors.2)
        key = lifted(Self.linear(colors.1), 0.18)
        switch id {
        case .mono: film = 0.06
        case .graphite: film = 0.05
        case .lab: film = 0.18
        default: break
        }
    }

    private static func linear(_ c: SIMD3<Float>) -> SIMD3<Float> { SIMD3(linear(c.x), linear(c.y), linear(c.z)) }

    private static func linear(_ c: Float) -> Float { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
}
