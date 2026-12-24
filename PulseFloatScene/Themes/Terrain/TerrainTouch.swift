import Foundation
import simd

/// 滑鼠碰到大地：手底下隆起一座山丘跟著走，按下像石頭丟進水裡，一圈圈浪往外傳；視窗被拖動時大地輕輕傾斜。
struct TerrainTouch {
    /// 按下的漣漪：x、深度、秒數、強度（負的只有光，「減少動態效果」用）；0 是空格。
    private(set) var rings = [SIMD4<Float>](repeating: .zero, count: 3)
    private var hill = TouchSpring()
    private var glow: Float = 0
    private var place = SIMD2<Float>(0, 0)
    private(set) var sway = SIMD2<Float>.zero
    private static let ringLife: Float = 1.35

    var isStill: Bool {
        var i = 0
        while i < rings.count {
            if rings[i].w != 0 { return false }
            i += 1
        }
        return hill.isStill && glow == 0 && sway == .zero
    }

    /// 山丘的 x、深度、高度、光。
    var packed: SIMD4<Float> { hill.isStill && glow == 0 ? .zero : SIMD4(place.x, place.y, hill.value, glow) }

    /// `reach` 是大地有多深；`calm` 只留光。`quiet` 是爆點短片進行中的收斂。
    mutating func advance(_ pointer: PointerField, lens: TerrainLens, reach: Float, block: Bool, dt: Float, quiet: Float) {
        var i = 0
        while i < rings.count {
            if rings[i].w != 0 {
                rings[i].z += dt
                if rings[i].z >= Self.ringLife { rings[i] = .zero }
            }
            i += 1
        }
        if pointer.presence > 0 { place = Self.ground(pointer.position / pointer.size, lens: lens, reach: reach, block: block) }
        if let press = pointer.press {
            let at = Self.ground(press / pointer.size, lens: lens, reach: reach, block: block)
            var oldest = 0
            i = 1
            while i < rings.count {
                if rings[i].w == 0 || (rings[oldest].w != 0 && rings[i].z > rings[oldest].z) { oldest = i }
                i += 1
            }
            rings[oldest] = SIMD4(at.x, at.y, 0, pointer.calm ? -quiet : quiet)
            if !pointer.calm { hill.velocity -= 9 * quiet }
        }
        let presence = pointer.presence * quiet
        hill.advance(dt: dt, to: pointer.calm ? 0 : presence * (0.85 + 0.5 * pointer.pace), frequency: 2.6, damping: 0.42, snap: 0.00015)
        glow = presence > 0 ? presence : 0
        sway = pointer.calm ? .zero : pointer.sway * quiet
    }

    /// 指著的地面：和高度 0.3 的平面相交；指向天空時落在遠方的山上。
    private static func ground(_ at: SIMD2<Float>, lens: TerrainLens, reach: Float, block: Bool) -> SIMD2<Float> {
        let ray = lens.ray(at), eye = SIMD3(lens.eye.x, lens.eye.y, lens.eye.z)
        let drop = max(1e-3, -ray.y), far = (eye.y - 0.3) / drop
        let ahead = max(1e-3, -ray.z), start = -eye.z
        var depth = start + ahead * far
        let limit: Float = block ? reach : 9
        if ray.y >= -1e-3 || !depth.isFinite || depth > limit { depth = limit }
        depth = max(0.12, depth)
        if block {
            let p = eye + ray * far
            return simd_clamp(SIMD2(p.x, -p.z), SIMD2(-2.7, 0), SIMD2(2.7, reach))
        }
        return SIMD2(eye.x + ray.x / ahead * (depth - start), depth)
    }
}
