import Foundation
import simd

/// 一顆水滴的繪圖資料；與 MSL 的 `DropInstance` 相同。
struct RainDropInstance: BitwiseCopyable {
    /// x、y、橫向與縱向半徑。
    var place: SIMD4<Float>
    /// 亂數、尾巴長度 0...1、濺開的程度 0...1、保留。
    var shape: SIMD4<Float>
}

/// 水滴擦出來的一小段痕跡（膠囊形）；與 MSL 的 `TrackInstance` 相同。
struct RainTrackInstance: BitwiseCopyable {
    var ends: SIMD4<Float>
    /// 半徑、清楚的程度 0...1。
    var shape: SIMD4<Float>
}

/// 飛濺的小水珠或雨點的閃光；與 MSL 的 `SparkInstance` 相同。
struct RainSparkInstance: BitwiseCopyable {
    /// x、y、半徑、亮度。
    var place: SIMD4<Float>
    /// 速度方向（拉長用）。
    var motion: SIMD4<Float>
}

extension RainDrops {
    /// 小的先畫、滑動中的最後畫（蓋在上面）。
    func fill(_ list: inout [RainDropInstance], aspect shown: Float) {
        list.removeAll(keepingCapacity: true)
        let k = shown / aspect
        var layer = 0
        while layer < 2 {
            var i = 0
            while i < drops.count {
                let d = drops[i]
                i += 1
                guard d.r > 0, d.moving == (layer == 1) else { continue }
                var wide = d.r, tall = d.r * 1.06
                var spread: Float = 0
                if d.age < Self.splashTime, d.splash > 0 {
                    // 落下：先攤成兩倍大的薄片，再收攏、回彈兩下。
                    let open = exp(-d.age / 0.055) * d.splash
                    let ring = exp(-d.age / 0.13) * sin(d.age * 46) * 0.16 * d.splash
                    wide *= 1 + 1.15 * open + ring
                    tall *= 1 + 1.15 * open - ring
                    spread = min(1, open * 1.2)
                }
                var x = d.x, y = d.y
                if d.wobbleAge < 1, d.wobble > 0 {
                    let decay = exp(-d.wobbleAge / 0.16) * d.wobble * min(1, (1 - d.wobbleAge) * 5)
                    let pitch = min(70, max(24, 0.9 / d.r))
                    let swing = decay * cos(d.wobbleAge * pitch) * 0.26
                    wide *= 1 + swing
                    tall *= 1 - swing
                    let kick = exp(-d.wobbleAge / 0.09) * d.wobble * min(0.016, 0.004 + d.r * 0.35)
                    x += d.push.x * kick
                    y += d.push.y * kick
                }
                let tail = min(1, d.v * 0.9) * (d.moving ? 1 : 0)
                list.append(RainDropInstance(place: SIMD4(x * k, y, wide * (1 - 0.10 * tail), tall), shape: SIMD4(d.seed, tail, spread, 0)))
            }
            layer += 1
        }
    }

    func fill(_ list: inout [RainTrackInstance], aspect shown: Float) {
        list.removeAll(keepingCapacity: true)
        let scale = shown / aspect
        var i = 0
        while i < tracks.count {
            let t = tracks[i]
            if t.age < Self.fogAgain {
                let k = min(1, max(0, (Self.fogAgain - t.age) / (Self.fogAgain - 1.5)))
                list.append(RainTrackInstance(ends: SIMD4(t.a.x * scale, t.a.y, t.b.x * scale, t.b.y), shape: SIMD4(t.r, k * k * (3 - 2 * k), 0, 0)))
            }
            i += 1
        }
    }

    func fill(_ list: inout [RainSparkInstance], aspect shown: Float) {
        list.removeAll(keepingCapacity: true)
        let scale = shown / aspect
        var i = 0
        while i < sparks.count {
            let s = sparks[i]
            if s.life > 0 {
                let k = s.life / s.span
                list.append(RainSparkInstance(place: SIMD4(s.p.x * scale, s.p.y, s.r * (0.6 + 0.4 * k), s.light * k), motion: SIMD4(s.v.x, s.v.y, 0, 0)))
            }
            i += 1
        }
    }
}
