import PulseFloatCore
import simd

/// 與 MSL 的 `DragonCloud` 逐位元相同。
struct DragonCloud: BitwiseCopyable {
    /// xyz 與半寬。
    var place: SIMD4<Float> = .zero
    /// 圖集格、左右翻、不透明度、內部的閃電。
    var look: SIMD4<Float> = .zero
    /// 明暗、與身體相交時的軟邊距離、拉高、亂數。
    var light: SIMD4<Float> = .zero
}

/// 雲海：由遠到近固定排好的雲團，位置是音訊時鐘、大鼓與爆點的函數。
struct DragonSky {
    private struct Seat {
        let x, y, z, half, alpha, shade: Float
        var tall: Float = 1
    }

    /// 前 `farCount` 團在龍的後面，先畫。
    static let farCount = 11
    /// 接著幾團在龍的腳邊；和更前面的雲之間隔著一層薄霧。
    static let middleCount = 7
    /// 最後幾團只在張力升高時從下面湧上來，把龍蓋住。
    private static let veilCount = 7
    private static let seats: [Seat] = [
        Seat(x: -2.35, y: -0.52, z: -1.7, half: 1.15, alpha: 0.80, shade: 0.10), Seat(x: -0.90, y: -0.62, z: -1.7, half: 1.25, alpha: 0.80, shade: 0.08),
        Seat(x: 0.75, y: -0.52, z: -1.7, half: 1.20, alpha: 0.80, shade: 0.10), Seat(x: 2.35, y: -0.40, z: -1.7, half: 1.25, alpha: 0.80, shade: 0.12),
        Seat(x: -1.75, y: 0.66, z: -1.5, half: 0.52, alpha: 0.42, shade: 0.18, tall: 0.62), Seat(x: 0.02, y: 0.86, z: -1.5, half: 0.58, alpha: 0.38, shade: 0.18, tall: 0.55),
        Seat(x: -1.70, y: -0.66, z: -0.8, half: 0.80, alpha: 0.92, shade: 0.20), Seat(x: -0.35, y: -0.80, z: -0.8, half: 0.85, alpha: 0.92, shade: 0.18),
        Seat(x: 0.95, y: -0.62, z: -0.8, half: 0.78, alpha: 0.92, shade: 0.22), Seat(x: 2.10, y: -0.66, z: -0.8, half: 0.82, alpha: 0.92, shade: 0.22),
        Seat(x: -2.70, y: -0.60, z: -0.6, half: 0.60, alpha: 0.85, shade: 0.22),
        Seat(x: -2.02, y: -0.56, z: 0.18, half: 0.46, alpha: 0.96, shade: 0.36), Seat(x: -0.98, y: -0.70, z: 0.20, half: 0.56, alpha: 0.96, shade: 0.34),
        Seat(x: 0.10, y: -0.72, z: 0.26, half: 0.52, alpha: 0.96, shade: 0.36), Seat(x: 0.90, y: -0.60, z: 0.22, half: 0.50, alpha: 0.96, shade: 0.38),
        Seat(x: 1.95, y: -0.66, z: 0.24, half: 0.60, alpha: 0.96, shade: 0.38),
        Seat(x: -1.62, y: -0.34, z: 0.30, half: 0.27, alpha: 0.95, shade: 0.42), Seat(x: 0.52, y: -0.30, z: 0.26, half: 0.25, alpha: 0.95, shade: 0.44),
        Seat(x: -1.55, y: -0.88, z: 0.75, half: 0.62, alpha: 0.98, shade: 0.46), Seat(x: -0.42, y: -0.92, z: 0.80, half: 0.60, alpha: 0.98, shade: 0.46),
        Seat(x: 0.62, y: -0.90, z: 0.78, half: 0.60, alpha: 0.98, shade: 0.48), Seat(x: 1.55, y: -0.90, z: 0.82, half: 0.58, alpha: 0.98, shade: 0.46),
        Seat(x: -2.35, y: -0.84, z: 0.80, half: 0.50, alpha: 0.96, shade: 0.42), Seat(x: 2.30, y: -0.82, z: 0.80, half: 0.52, alpha: 0.96, shade: 0.42),
        Seat(x: -0.10, y: 0.30, z: 1.15, half: 0.80, alpha: 0.98, shade: 0.12), Seat(x: -0.78, y: 0.00, z: 1.20, half: 0.80, alpha: 0.98, shade: 0.14),
        Seat(x: 0.80, y: 0.02, z: 1.20, half: 0.80, alpha: 0.98, shade: 0.14), Seat(x: -0.05, y: 0.08, z: 1.25, half: 0.78, alpha: 1, shade: 0.16),
        Seat(x: -1.05, y: -0.36, z: 1.30, half: 0.78, alpha: 0.98, shade: 0.20), Seat(x: 1.02, y: -0.38, z: 1.30, half: 0.78, alpha: 0.98, shade: 0.20),
        Seat(x: 0.02, y: -0.34, z: 1.35, half: 0.86, alpha: 1, shade: 0.22)
    ]
    static let count = seats.count

    private(set) var clouds = [DragonCloud](repeating: DragonCloud(), count: DragonSky.count)
    /// 最亮的那團閃電（位置與強度），照亮附近的龍身。
    private(set) var flash = SIMD4<Float>.zero

    mutating func arrange(beat: BeatField, motion: DragonMotion, amount: Float) {
        let t = beat.drop.age, drop = beat.drop.strength > 0
        let burst = drop ? DragonDrop.burst(t) : 0, coil = simd_smoothstep(0, 1, motion.coil), swing = motion.swing
        flash = .zero
        var i = 0
        while i < Self.count {
            let seat = Self.seats[i], seed = Float(i) * 0.618_034 - (Float(i) * 0.618_034).rounded(.down), phase = Double(i) * 1.7
            var p = SIMD3(seat.x, seat.y, seat.z), alpha = seat.alpha, half = seat.half
            p.x += swing * 0.10 * beat.wave(0.21 + 0.03 * Double(i % 4), phase)
            p.y += swing * 0.022 * beat.wave(0.9, phase)
            let isVeil = i >= Self.count - Self.veilCount
            if isVeil {
                // 爆點那一刻還蓋在臉上的雲，被吼聲往四周吹散。
                let shown = drop ? 1 - simd_smoothstep(0.02, 0.42, t) : coil
                alpha *= shown * (drop ? 0.8 : 1)
                p.y -= (1 - coil) * (drop ? 0 : 0.55)
            } else if i >= Self.farCount {
                p.y += coil * 0.16
                p.x *= 1 - 0.10 * coil
            } else {
                p.y += coil * 0.08
            }
            // 大鼓的波經過時，附近的雲往外讓開再回來。
            var push: Float = 0, k = 0
            let along = (p.x + 2.4) / 3.9
            while k < beat.kicks.slots.count {
                let hit = beat.kicks.slots[k]
                if hit.strength > 0 {
                    let late = hit.age - 0.42 * min(1, max(0, 1 - along))
                    if late > -0.03 { push += hit.strength * hit.strength * (late + 0.03) * 13 * exp(-(late + 0.03) / 0.14) }
                }
                k += 1
            }
            push = min(0.9, push) * amount * (i < Self.farCount ? 0.35 : 1)
            p.y -= 0.13 * push
            p.x += 0.11 * push * (seed > 0.5 ? 1 : -1)
            half *= 1 + 0.07 * push
            if let touch = motion.touch, touch.weight > 0, i >= Self.farCount, !isVeil {
                // 龍游過去的地方，雲往兩旁讓開。
                let away = SIMD2(p.x - motion.headPlace.x, p.y - motion.headPlace.y), near = exp(-simd_length_squared(away) / 0.35) * touch.weight
                p.x += (away.x > 0 ? 1 : -1) * 0.16 * near
                p.y -= 0.12 * near
            }
            if burst > 0 {
                let away = SIMD2(p.x, p.y + 0.10), far = max(0.2, simd_length(away)), force = burst * (isVeil ? 2.6 : (i < Self.farCount ? 0.45 : 0.95)) / (0.7 + 0.45 * far)
                p.x += away.x / far * force
                p.y += away.y / far * force * 0.62
                half *= 1 + 0.30 * burst * (isVeil ? 1.8 : 0.7)
                if !isVeil { alpha *= 1 - 0.35 * burst }
            }
            clouds[i] = DragonCloud(
                place: SIMD4(p, half), look: SIMD4(Float((i * 3 + i / 4) % 4), i % 2 == 0 ? 1 : -1, alpha, 0),
                light: SIMD4(seat.shade, i < Self.farCount ? 1 : 0.16, seat.tall, seed))
            i += 1
        }
        strike(beat, amount: amount)
    }

    /// 小鼓：雲裡一道悶亮的閃電，兩次明滅；太輕的不打雷。
    private mutating func strike(_ beat: BeatField, amount: Float) {
        let choices = [12, 8, 15, 6, 13, 9, 11, 7, 14]
        var i = 0
        while i < beat.snaps.slots.count {
            let hit = beat.snaps.slots[i]
            i += 1
            guard hit.strength > 0.30, hit.age < 0.5 else { continue }
            let t = hit.age, flicker = exp(-t / 0.05) + 0.65 * exp(-abs(t - 0.10) / 0.030) * (t > 0.06 ? 1 : 0)
            let power = (hit.strength - 0.2) * flicker * 2.4 * amount
            guard power > 0.004 else { continue }
            let which = choices[min(choices.count - 1, Int(hit.seed * Float(choices.count)))]
            clouds[which].look.w += power
            if power > flash.w {
                let p = clouds[which].place
                flash = SIMD4(p.x, p.y + 0.12, p.z, power)
            }
        }
    }
}
