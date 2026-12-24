import Foundation
import PulseFloatCore
import simd

/// 與 MSL 的 `RocketSpark` 逐位元相同；欄位說明見 `RocketFireShaders`。
struct RocketSpark: BitwiseCopyable {
    enum Kind: Float { case flame, plume, lamp, ring, flake }
    var place, axis, color, extra: SIMD4<Float>

    init(_ kind: Kind, at p: SIMD3<Float>, radius: Float, axis: SIMD2<Float> = SIMD2(1, 0), length: Float = 1, color: SIMD3<Float> = SIMD3(repeating: 1),
         gain: Float = 1, time: Float = 0, ground: Float = -1000) {
        place = SIMD4(p, radius)
        self.axis = SIMD4(axis.x, axis.y, length, kind.rawValue)
        self.color = SIMD4(color, gain)
        extra = SIMD4(time, ground, 0, 0)
    }
}

/// 每幀列出所有發光的四邊形。
enum RocketLights {
    struct Scene {
        var beat: BeatField, motion: RocketMotion, rig: RocketRig
        var x: Float, width: Float, amount: Float
        var tones: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)
        var isSmall: Bool
        var age: Float? { beat.drop.strength > 0 ? beat.drop.age : nil }
    }

    private static let warm = SIMD3<Float>(1.0, 0.66, 0.32), white = SIMD3<Float>(0.92, 0.96, 1.0), red = SIMD3<Float>(1.0, 0.10, 0.05)

    static func collect(_ s: Scene, into list: inout [RocketSpark]) {
        list.removeAll(keepingCapacity: true)
        let space = s.age.map(RocketFilm.space) ?? 0
        if space < 1 { station(s, into: &list) }
        if !s.isSmall { frost(s, into: &list) }
        if s.age != nil { flight(s, into: &list) }
    }

    // MARK: - 發射場的燈

    private static func station(_ s: Scene, into list: inout [RocketSpark]) {
        let beat = s.beat, show = s.motion.show, count = RocketMotion.beamCount
        let pitch = s.width * 0.95 / Float(count)
        var i = 0
        while i < count {
            let x = (Float(i) + 0.5) * pitch - s.width * 0.475, t = Float(i) / Float(count - 1)
            let level = s.motion.levels[i] * s.motion.gain(at: abs(x - s.x) / (s.width * 0.6))
            if level > 0.02 {
                let tone = t < 0.5 ? simd_mix(s.tones.0, s.tones.1, SIMD3(repeating: t * 2)) : simd_mix(s.tones.1, s.tones.2, SIMD3(repeating: t * 2 - 1))
                list.append(RocketSpark(.lamp, at: SIMD3(x, 0.10, -3.5), radius: 0.075, color: tone, gain: 0.25 + 1.0 * level))
            }
            i += 1
        }
        // 塔上的燈：大鼓讓它們由下往上亮一輪。
        i = 0
        while i < 8 {
            let u = Float(i) / 7, y = RocketParts.deck + 0.35 + 5.75 * u
            var run: Float = 0, k = 0
            while k < beat.kicks.slots.count {
                let hit = beat.kicks.slots[k]
                if hit.strength > 0 {
                    let d = (u - hit.age / 0.26) * 3.4
                    run += hit.strength * hit.strength * exp(-d * d) * (hit.age < 0.6 ? 1 : 0)
                }
                k += 1
            }
            list.append(RocketSpark(.lamp, at: SIMD3(s.x + RocketParts.towerX + (i % 2 == 0 ? 0.30 : -0.30), y, 0.6), radius: 0.055 + 0.035 * min(1.2, run),
                                    color: simd_mix(warm, white, SIMD3(repeating: min(1, run))), gain: (i % 2 == 0 ? 0.40 : 0.15) + 4.0 * min(1.4, run) * s.amount))
            i += 1
        }
        var strobe: Float = 0
        i = 0
        while i < beat.snaps.slots.count {
            let hit = beat.snaps.slots[i]
            if hit.strength > 0 { strobe = max(strobe, hit.strength * hit.strength * exp(-hit.age / 0.07)) }
            i += 1
        }
        for (k, mast) in RocketParts.masts.enumerated() {
            let top = SIMD3(s.x + mast.x, mast.y + 0.03, -1.1)
            list.append(RocketSpark(.lamp, at: top, radius: 0.06 + 0.035 * strobe, color: simd_mix(red, white, SIMD3(repeating: strobe)),
                                    gain: 0.55 + 0.30 * show * beat.wave(1.7, Double(k) * 2) + 3.4 * strobe * s.amount))
        }
        list.append(RocketSpark(.lamp, at: SIMD3(s.x + RocketParts.towerX, RocketParts.towerTop + 0.45, 0.1), radius: 0.06, color: red, gain: 0.7 + 1.6 * strobe * s.amount))
        // 台邊的泛光燈與海岸上的幾盞工作燈。
        list.append(RocketSpark(.lamp, at: SIMD3(s.x + 1.95, 0.42, 1), radius: 0.10, color: white, gain: 1.5))
        list.append(RocketSpark(.lamp, at: SIMD3(s.x - 2.45, 0.42, 1), radius: 0.085, color: white, gain: 1.0))
        for (x, y, gain) in coast { list.append(RocketSpark(.lamp, at: SIMD3(s.x + x, y, -1.5), radius: 0.042, color: warm, gain: gain)) }

        // 倒數時噴口底下的火光。
        let build = s.motion.countdown * s.motion.countdown * (s.age.map(RocketFilm.pilot) ?? 1)
        if build > 0.001 {
            list.append(RocketSpark(.lamp, at: SIMD3(s.x, RocketFilm.standing - 0.10, 0.5), radius: 0.20 + 0.10 * build, color: SIMD3(1.0, 0.42, 0.12),
                                    gain: build * (1.2 + 0.25 * beat.wave(23))))
        }
    }

    private static let coast: [(Float, Float, Float)] = [(-10.2, 0.22, 0.5), (-8.5, 0.92, 0.35), (-7.3, 0.26, 0.6), (-6.4, 2.02, 0.35), (-5.4, 0.40, 0.7), (-3.5, 0.86, 0.45),
                                                         (2.5, 1.04, 0.5), (3.1, 0.30, 0.6), (4.9, 0.46, 0.6), (6.25, 1.42, 0.45), (8.2, 1.42, 0.45), (9.8, 0.70, 0.5), (12.3, 0.48, 0.5), (14.6, 0.2, 0.4)]

    // MARK: - 冰霜與水珠

    private static func random(_ a: Int, _ b: Int) -> Float {
        let v = sin(Float(a) * 12.9898 + Float(b) * 78.233) * 43758.547
        return v - v.rounded(.down)
    }

    private static func frost(_ s: Scene, into list: inout [RocketSpark]) {
        let beat = s.beat, clock = Float(beat.angle(2 * .pi) / (2 * .pi)), ice = simd_mix(white, s.tones.1, SIMD3(repeating: 0.25))
        func flake(_ i: Int, _ u: Float, _ gain: Float) {
            // 從箭身剝落：先貼著表面滑，再越掉越快、往外翻。
            let side: Float = random(i, 1) < 0.5 ? -1 : 1, y0 = 1.5 + 3.0 * random(i, 2), angle = random(i, 3) * 6.28 + u * (5 + 6 * random(i, 4)) * side
            let y = y0 - 3.4 * u * u
            guard y > 0.35 else { return }
            let p = SIMD3(s.x + side * (RocketParts.radius * (0.15 + 0.85 * random(i, 5)) + 0.42 * u * u), y, 0.45)
            list.append(RocketSpark(.flake, at: p, radius: 0.030 + 0.050 * random(i, 6), axis: SIMD2(cos(angle), sin(angle)), color: ice,
                                    gain: gain * (0.35 + 0.65 * abs(sin(angle * 1.3)))))
        }
        var i = 0
        let pilot = s.age.map(RocketFilm.pilot) ?? 1
        if s.motion.countdown > 0.02, pilot > 0.01 {
            while i < 26 {
                let phase = clock + random(i, 7), u = phase - phase.rounded(.down)
                let amount = RocketFilm.smooth(random(i, 8) * 0.7, random(i, 8) * 0.7 + 0.3, s.motion.countdown)
                if amount > 0 { flake(i, u, 0.75 * pilot * amount * min(1, u * 8) * min(1, (1 - u) * 4)) }
                i += 1
            }
        }
        if let age = s.age, age < 0.55 {
            i = 0
            while i < 40 {
                let u = age / 0.5 - 0.35 * random(i, 9)
                if u > 0 { flake(i + 40, min(1.2, u * 1.2), 1.1 * min(1, u * 10) * max(0, 1 - age / 0.55)) }
                i += 1
            }
        }
        // hi-hat：霧裡的水珠。
        var k = 0
        while k < beat.snaps.slots.count {
            let hit = beat.snaps.slots[k], u = hit.age / 0.42
            if hit.strength > 0, u < 1 {
                let seed = Int(hit.seed * 9973)
                i = 0
                while i < 7 {
                    let x = (random(seed, i) - 0.42) * 5.2, y = 0.45 + 2.9 * random(seed, i + 20) * random(seed, i + 30)
                    list.append(RocketSpark(.lamp, at: SIMD3(s.x + x, y - 0.35 * u * u, 1.2), radius: 0.020 + 0.016 * random(seed, i + 40),
                                            color: ice, gain: hit.strength * (1 - u) * (1 - u) * 1.5 * s.amount))
                    i += 1
                }
            }
            k += 1
        }
    }

    // MARK: - 飛行

    private static func flight(_ s: Scene, into list: inout [RocketSpark]) {
        guard let age = s.age else { return }
        let booster = s.rig.booster, engine = s.rig.engine, down = -booster.direction, nozzle = booster.point(0.05)
        let flat = max(0.2, simd_length(SIMD2(down.x, down.y))), thrust = SIMD2(down.x, down.y) / flat
        if engine.power > 0 {
            // 台面上的火焰被導焰槽接走，離開後才看得到全長。點火時火從台面前方的槽口噴出來，畫在台座前面，芯才不會被擋住。
            let front = SIMD3<Float>(0, 0, 1.4 * (1 - RocketFilm.smooth(0.25, 0.45, age)))
            list.append(RocketSpark(.flame, at: nozzle + front, radius: age < 1 ? 0.25 : 0.15, axis: thrust, length: engine.length * flat, gain: engine.power,
                                    time: age, ground: age < 0.6 || age > 1.5 ? RocketParts.deck - (age < 0.6 ? 0.30 : 0.1) : -1000))
        }
        let jets = 1 - RocketFilm.smooth(0.12, 0.42, age)
        if jets > 0 {
            let reach = 1.6 + 3.4 * RocketFilm.smooth(0, 0.12, age)
            for side: Float in [-1, 1] {
                list.append(RocketSpark(.flame, at: SIMD3(s.x + side * 0.7, 0.20, 0.9), radius: 0.17, axis: simd_normalize(SIMD2(side, 0.10)), length: reach, gain: jets * 0.8, time: age + side * 0.3))
            }
        }
        let blue = RocketFilm.upperEngine(age)
        if blue > 0 {
            let upper = s.rig.upper, back = -upper.direction, span = max(0.2, simd_length(SIMD2(back.x, back.y)))
            list.append(RocketSpark(.plume, at: upper.point(3.45), radius: 0.12 * upper.scale, axis: SIMD2(back.x, back.y) / span, length: 5.2 * upper.scale * span,
                                    color: simd_mix(SIMD3(0.30, 0.58, 1.0), s.tones.1, SIMD3(repeating: 0.2)), gain: blue))
        }
        let apart = (age - RocketFilm.separation) / 0.36
        if apart > 0, apart < 1 {
            let direction = booster.direction, middle = booster.point(3.74)
            list.append(RocketSpark(.ring, at: middle + SIMD3(0, 0, 0.5), radius: 0.35 + 1.7 * (1 - pow(1 - apart, 2.2)), axis: simd_normalize(SIMD2(direction.x, direction.y)),
                                    color: SIMD3(0.62, 0.78, 1.0), gain: 1.5 * (1 - apart) * (1 - apart), time: apart))
        }
    }
}
