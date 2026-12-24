import PulseFloatCore
import simd

/// 與 MSL 的 `TrainScene` 逐位元相同；欄位說明見 `TrainShaders`。
struct TrainScene: BitwiseCopyable {
    typealias F4 = SIMD4<Float>
    var eye = F4(), right = F4(), up = F4(), back = F4(), size = F4(), water = F4(), sky = F4(), light = F4()
    var lamp = F4(), beam = F4(), ring = F4(), axis = F4(), rail = F4(), arcs = F4(), drop = F4()
    var tint = (F4(), F4(), F4(), F4(), F4(), F4(), F4(), F4())
    var levels = (F4(), F4(), F4(), F4(), F4(), F4(), F4(), F4(), F4(), F4(), F4(), F4(), F4())
    var presence = (F4(), F4())
}

/// 夜色：由配色決定的天空、星雲、行星與光軌（線性光）。
struct TrainTones {
    private(set) var values = [SIMD3<Float>](repeating: .zero, count: 8)

    init(_ palette: PaletteID) {
        let c = luminous(palette, saturation: 0.55, boost: 0.25, light: 0.85)
        func linear(_ v: SIMD3<Float>) -> SIMD3<Float> { SIMD3(pow(v.x, 2.2), pow(v.y, 2.2), pow(v.z, 2.2)) }
        /// 色相不變、亮度調到 level。
        func tone(_ v: SIMD3<Float>, _ level: Float) -> SIMD3<Float> { v * (level / max(1e-3, simd_dot(v, SIMD3(0.2126, 0.7152, 0.0722)))) }
        func blend(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> { simd_mix(a, b, SIMD3(repeating: t)) }
        let low = linear(c.0), mid = linear(c.1), high = linear(c.2)
        let neutral = palette == .mono || palette == .graphite || palette == .lab
        let night = neutral ? SIMD3<Float>(0.80, 0.90, 1.15) : SIMD3<Float>(0.35, 0.60, 1.75)
        values[0] = tone(blend(tone(night, 1), tone(blend(low, mid, 0.3), 1), 0.35), 0.0050)
        values[1] = tone(blend(tone(night, 1), tone(blend(low, mid, 0.5), 1), 0.55), 0.0165)
        values[2] = tone(blend(tone(night, 1), tone(mid, 1), 0.58), 0.088)
        values[3] = tone(blend(low, mid, 0.5), 0.30)
        values[4] = tone(blend(tone(high, 1), SIMD3(repeating: 1), 0.28), 0.30)
        values[5] = tone(blend(tone(high, 1), SIMD3(1.15, 0.98, 0.78), 0.62), 0.60)
        values[6] = tone(blend(mid, high, 0.35), 0.75)
        // 車身是塗漆的木頭：暖棕裡帶一點配色。
        values[7] = tone(blend(SIMD3(1.9, 0.78, 0.42), tone(low, 1), neutral ? 0.45 : 0.22), 0.080)
    }
}
