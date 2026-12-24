import Foundation
import simd

/// 碰過的玻璃交給 shader 的資料。
extension RainTouch {
    /// 擦過的地方：手指的痕跡與水流過的細痕；只有手指的痕跡外面有一圈白霧。
    func fill(_ list: inout [RainTrackInstance]) {
        list.removeAll(keepingCapacity: true)
        func shape(_ r: Float, _ age: Float, fresh: Float) -> SIMD4<Float> {
            let t = min(1, max(0, (age - 0.12) / 0.88)), wet = max(0, 1 - age / 0.42)
            return SIMD4(r, t * t * (3 - 2 * t), fresh * wet * wet, fresh < 1 ? 0 : 1)
        }
        var i = 0
        while i < marks.count {
            let mark = marks[i]
            list.append(RainTrackInstance(ends: SIMD4(lowHalf: mark.a, highHalf: mark.b), shape: shape(mark.r, mark.age, fresh: 1)))
            i += 1
        }
        i = 0
        while i < spill.tracks.count {
            let t = spill.tracks[i]
            if t.age < RainDrops.fogAgain { list.append(RainTrackInstance(ends: SIMD4(lowHalf: t.a, highHalf: t.b), shape: shape(t.r, t.age / RainDrops.fogAgain, fresh: 0.4))) }
            i += 1
        }
    }

    /// 與 MSL 的 `RainTouched` 相同。
    struct Uniforms: BitwiseCopyable {
        var finger = SIMD4<Float>.zero
        /// 窗外的街道慢半拍（xy，窗高的倍數）；z 是指印有幾個。
        var drift = SIMD4<Float>.zero
        /// 所有指印的範圍：左上（xy）、右下（zw）。
        var bounds = SIMD4<Float>.zero
        /// x、y、按下後的秒數（沒有時是 −1）、還剩多清楚 0...1。
        var print0 = SIMD4<Float>(0, 0, -1, 0), print1 = SIMD4<Float>(0, 0, -1, 0), print2 = SIMD4<Float>(0, 0, -1, 0), print3 = SIMD4<Float>(0, 0, -1, 0)
        /// 指腹的半寬（半高是 1.3 倍）、傾斜的 cos 與 sin、亂數。
        var pad0 = SIMD4<Float>.zero, pad1 = SIMD4<Float>.zero, pad2 = SIMD4<Float>.zero, pad3 = SIMD4<Float>.zero
    }

    func uniforms(height: Float, calm: Bool) -> Uniforms {
        var u = Uniforms()
        u.finger = finger
        u.drift = SIMD4(sway.x * 0.018, sway.y * 0.018, Float(prints.count), 0)
        let scale = min(1.15, max(0.55, pow(155 / max(1, height), 0.45)))
        func place(_ i: Int) -> SIMD4<Float> {
            guard i < prints.count else { return SIMD4(0, 0, -1, 0) }
            let print = prints[i], t = min(1, max(0, (print.age - 0.45) / 0.5)), landed = min(1, (print.time + 0.03) / 0.09)
            return SIMD4(print.place.x, print.place.y, calm ? 9 : print.time, landed * (1 - t * t * (3 - 2 * t)))
        }
        func pad(_ i: Int) -> SIMD4<Float> {
            guard i < prints.count else { return .zero }
            let tilt = -0.32 + 0.30 * prints[i].seed
            return SIMD4(Self.pad * scale, cos(tilt), sin(tilt), prints[i].seed)
        }
        if let first = prints.first {
            // shader 裡指印最遠畫到指腹半寬的 √5 倍。
            let margin = SIMD2(repeating: 2.25 * Self.pad * scale)
            var low = first.place, high = first.place, i = 1
            while i < prints.count { (low, high) = (simd_min(low, prints[i].place), simd_max(high, prints[i].place)); i += 1 }
            u.bounds = SIMD4(lowHalf: low - margin, highHalf: high + margin)
        }
        (u.print0, u.print1, u.print2, u.print3) = (place(0), place(1), place(2), place(3))
        (u.pad0, u.pad1, u.pad2, u.pad3) = (pad(0), pad(1), pad(2), pad(3))
        return u
    }
}
