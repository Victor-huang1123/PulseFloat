import Foundation
import PulseFloatCore
import simd

/// 與 MSL 的 `WatchStreak` 相同：面向鏡頭的細長亮線（火花、爆炸圖的軸線）。
struct WatchStreak: BitwiseCopyable {
    var a, b, color: SIMD4<Float>
}

/// 音梳撥出的火花、每一層落座的火花與爆炸圖的軸線；全部由脈衝的年齡算出，不留狀態。
enum WatchStreaks {
    private static let perSnap = 9, perSeat = 14

    /// 沒有東西要畫時回傳空陣列（out 保留容量重複使用）。
    static func collect(_ motion: WatchMotion, beat: BeatField, amount: Float, low: Bool, tones: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>),
                        into out: inout [WatchStreak]) {
        out.removeAll(keepingCapacity: true)
        var i = 0
        while i < beat.snaps.slots.count {
            let hit = beat.snaps.slots[i]
            if hit.strength > 0.12, hit.age < 0.42 {
                let u = WatchMotion.pluckedPosition(hit.seed), tip = motion.toothTip(Int(u * Float(WatchParts.toothCount - 1)))
                let tone = u < 0.5 ? simd_mix(tones.0, tones.1, SIMD3(repeating: u * 2)) : simd_mix(tones.1, tones.2, SIMD3(repeating: u * 2 - 1))
                spray(from: tip, age: hit.age, life: 0.40, speed: 7.5 * (0.5 + 0.5 * hit.strength), count: low ? 4 : perSnap, seed: hit.seed,
                      up: 0.75, tone: tone * (1.5 * hit.strength * amount), width: 0.030, into: &out)
            }
            i += 1
        }
        guard beat.drop.strength > 0 else { return }
        let age = beat.drop.age, parts = WatchParts.shared
        axes(parts, age: age, tone: tones.1, into: &out)
        // 每一層扣回去時，從那一層的零件邊緣迸出火花。
        i = 0
        while i <= WatchParts.layerCount {
            let last = i == WatchParts.layerCount
            let since = age - (last ? WatchDrop.screwSeat : WatchDrop.seat(i))
            if since >= 0, since < 0.34 {
                var k = 0
                while k < (last ? 1 : 3) {
                    let at = last ? parts.parts[parts.lastScrew].position : seatPoint(parts, layer: i, k)
                    spray(from: at + SIMD3(0, 0, 0.2), age: since, life: 0.32, speed: last ? 9 : 6, count: last ? perSeat * 2 : (low ? 5 : perSeat),
                          seed: WatchMotion.hash(i * 7 + k), up: 0, tone: SIMD3(1.0, 0.78, 0.50) * (last ? 2.6 : 1.7) * min(1.3, 0.4 + 0.6 * amount),
                          width: last ? 0.045 : 0.032, into: &out)
                    k += 1
                }
            }
            i += 1
        }
    }

    private static func seatPoint(_ parts: WatchParts, layer: Int, _ k: Int) -> SIMD3<Float> {
        let axis = parts.axes[(layer * 3 + k * 5) % parts.axes.count]
        return SIMD3(axis, 0.3 + 0.2 * Float(layer))
    }

    /// 一把火花：先快後慢（空氣阻力），往下掉一點；線段是最近 1/40 秒走過的路。
    private static func spray(from origin: SIMD3<Float>, age: Float, life: Float, speed: Float, count: Int, seed: Float, up: Float,
                              tone: SIMD3<Float>, width: Float, into out: inout [WatchStreak]) {
        var k = 0
        while k < count {
            let r = WatchMotion.hash(Int(seed * 4096) + k * 3), q = WatchMotion.hash(Int(seed * 2048) + k * 5 + 11)
            let angle = up > 0 ? (0.5 + (r - 0.5) * up) * .pi : r * 2 * .pi
            let v = SIMD3(cos(angle), sin(angle), 0.35 + 0.5 * q) * speed * (0.45 + 0.75 * q)
            let ends = life * (0.55 + 0.45 * r)
            func at(_ t: Float) -> SIMD3<Float> { origin + v * (0.13 * (1 - exp(-t / 0.13))) - SIMD3(0, 5 * t * t, 0) }
            let fade = 1 - (age + 0.01) / ends
            if fade > 0 {
                out.append(WatchStreak(a: SIMD4(at(max(0, age - 0.012)), width * (0.5 + 0.5 * fade)), b: SIMD4(at(age + 0.016), 0),
                                       color: SIMD4(tone * fade * (0.6 + 0.8 * q), 1)))
            }
            k += 1
        }
    }

    /// 爆炸圖的軸線：從最底層穿到最上層，跟著零件一起伸長、收回。
    private static func axes(_ parts: WatchParts, age: Float, tone: SIMD3<Float>, into out: inout [WatchStreak]) {
        let show = WatchDrop.smooth(0.02, 0.30, age) * (1 - WatchDrop.smooth(1.35, 1.95, age))
        guard show > 0 else { return }
        let reach = WatchDrop.burst(age)
        for p in parts.axes {
            let at = p * SIMD2(1 + 0.05 * reach, 1 + 0.07 * reach)
            out.append(WatchStreak(a: SIMD4(at.x, at.y, WatchDrop.lift(0) * reach - 1.2, 0.020), b: SIMD4(at.x, at.y, WatchDrop.lift(8) * reach + 1.8, 1),
                                   color: SIMD4(tone * 0.55 * show, 1)))
        }
    }
}
