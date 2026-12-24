import PulseFloatCore
import simd

/// 儀表的顏色：線與光用配色、字近白、玻璃是配色極深的一階。
struct HUDTones {
    var low = SIMD3<Float>(repeating: 1), mid = SIMD3<Float>(repeating: 1), high = SIMD3<Float>(repeating: 1)
    var text = SIMD3<Float>(repeating: 1), deep = SIMD3<Float>.zero, alarm = SIMD3<Float>(1, 0.24, 0.16)

    init(_ id: PaletteID = .aurora) {
        (low, mid, high) = luminous(id, saturation: 0.55, boost: 0.25, light: 0.86)
        text = lifted((low + mid) / 2, 0.78)
        let shade = (mid + high) / 2
        deep = shade * shade * 0.10 + SIMD3(0.012, 0.016, 0.030)
    }

    func color(at x: Float) -> SIMD3<Float> {
        let t = min(1, max(0, x)) * 2
        return t < 1 ? simd_mix(low, mid, SIMD3(repeating: t)) : simd_mix(mid, high, SIMD3(repeating: t - 1))
    }
}
