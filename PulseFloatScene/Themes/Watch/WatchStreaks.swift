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
            if hit.strength > 0.12, hit.age < 0.46 {
                let u = WatchMotion.pluckedPosition(hit.seed), tip = motion.toothTip(Int(u * Float(WatchParts.toothCount - 1)))
                let tone = u < 0.5 ? simd_mix(tones.0, tones.1, SIMD3(repeating: u * 2)) : simd_mix(tones.1, tones.2, SIMD3(repeating: u * 2 - 1))
                spray(from: tip, age: hit.age, life: 0.44, speed: 11 * (0.45 + 0.55 * hit.strength), count: low ? 4 : perSnap, seed: hit.seed,
                      up: 0.75, tone: tone * (3.0 * hit.strength * amount), width: 0.055, into: &out)
            }
            i += 1
        }
        meshes(beat, amount: amount, tone: tones.1, into: &out)
        guard beat.drop.strength > 0 else { return }
        let age = beat.drop.age, parts = WatchParts.shared
        axes(parts, age: age, tone: tones.1, into: &out)
        if age < 0.55 {
            // 爆開的那一刻，每根軸都迸出一圈光屑。
            i = 0
            while i < parts.axes.count {
                let hue = i % 3 == 0 ? tones.0 : (i % 3 == 1 ? tones.1 : tones.2)
                spray(from: SIMD3(parts.axes[i], 1.9), age: age, life: 0.55, speed: 17, count: low ? 8 : 20, seed: WatchMotion.hash(i + 40), up: 0,
                      tone: simd_mix(hue, SIMD3(1.0, 0.82, 0.58), SIMD3(repeating: 0.45)) * 2.2 * min(1.3, 0.4 + 0.6 * amount), width: 0.045, into: &out)
                i += 1
            }
        }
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

    /// 大鼓的反光經過每一個嚙合點時，兩排齒咬合處迸出一點光：一、二、三、四，由發條盒傳到擒縱輪。
    private static func meshes(_ beat: BeatField, amount: Float, tone: SIMD3<Float>, into out: inout [WatchStreak]) {
        var i = 0
        while i < beat.kicks.slots.count {
            let hit = beat.kicks.slots[i]
            if hit.strength > 0.3, hit.age < 0.55 {
                var k = 0
                while k < contacts.count {
                    let since = hit.age - max(0, contacts[k].x + 10.6) / 25 * WatchMotion.glintTime
                    if since >= 0, since < 0.26 {
                        spray(from: contacts[k], age: since, life: 0.24, speed: 4 + 5 * hit.strength, count: 9, seed: hit.seed + Float(k) * 0.13, up: 0,
                              tone: simd_mix(tone, SIMD3(1.0, 0.80, 0.52), SIMD3(repeating: 0.6)) * (3.0 * hit.strength * amount), width: 0.055, into: &out)
                    }
                    k += 1
                }
            }
            i += 1
        }
    }

    /// 走時輪系的四個嚙合點（節圓相切處）。
    private static let contacts: [SIMD3<Float>] = WatchKinematics.train.map { mesh in
        let p = WatchKinematics.center(mesh.from) + SIMD2(cos(mesh.direction), sin(mesh.direction)) * mesh.driver.pitchRadius
        return SIMD3(Float(p.x), Float(p.y), 1.1)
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
        let reach = WatchDrop.gap(age, seat: 1.9), lifts = WatchDrop.lifts(age, reach: 1)
        for p in parts.axes {
            let at = p * SIMD2(1 + 0.05 * reach, 1 + 0.07 * reach)
            out.append(WatchStreak(a: SIMD4(at.x, at.y, lifts[0] - 1.0, 0.030), b: SIMD4(at.x, at.y, lifts[8] + 2.6, 1),
                                   color: SIMD4(tone * 0.85 * show, 1)))
        }
    }
}
