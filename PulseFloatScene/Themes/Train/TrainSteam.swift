import Foundation
import PulseFloatCore
import simd

/// 與 MSL 的 `TrainPuff` 逐位元相同。place：中心、半徑；look：濃度、亂數、經過秒數、爐火的暖光（負值是汽笛自己的白光）。
struct TrainPuffInstance: BitwiseCopyable { var place, look: SIMD4<Float> }

/// 煙囪、汽缸與汽笛噴出來的蒸汽。每一團帶著自己的速度，慢慢追上迎面的風。
struct TrainSteam {
    private struct Puff {
        var place = SIMD3<Float>.zero, velocity = SIMD3<Float>.zero
        var age: Float = 0, life: Float = 0, small: Float = 0, large: Float = 0, density: Float = 0, seed: Float = 0, heat: Float = 0
    }

    static let capacity = 150
    private var puffs = [Puff](repeating: Puff(), count: capacity)
    private var cursor = 0, count = 0
    private var stroke = 0, pant: Float = 0
    private var lastArc: Float?
    private var wasLanded = true
    private(set) var isEmpty = true

    private mutating func random() -> Float {
        count = (count + 1) % 65_536
        let v = Double(count) * 0.618_033_988_75
        return Float(v - v.rounded(.down))
    }

    private mutating func emit(_ place: SIMD3<Float>, _ velocity: SIMD3<Float>, radius: (Float, Float), life: Float, density: Float, age: Float = 0, heat: Float = 0) {
        let seed = random()
        puffs[cursor] = Puff(place: place + velocity * age * 0.6, velocity: velocity, age: age, life: life, small: radius.0, large: radius.1,
                             density: density, seed: seed, heat: heat)
        cursor = (cursor + 1) % Self.capacity
        isEmpty = false
    }

    mutating func update(_ beat: BeatField, motion: TrainMotion, engine: TrainPose, amount: Float) {
        // 音樂停了就散得快一些：爆點最後的那一大口蒸汽也要在三秒內散完。
        advance(beat.dt * (1 + 1.1 * motion.calm), wind: SIMD3(-(1.2 + 0.75 * motion.speed) * (1 - motion.calm), 0.75, 0.10))
        let funnel = engine.point(TrainEngine.funnel), up = engine.y, dropping = beat.drop.strength > 0, age = beat.drop.age
        if beat.dropHit != nil { blowWhistle(engine) }
        if dropping, age < TrainDrop.end { followTrain(engine, age: age) } else { lastArc = nil }

        if let hit = beat.kickHit {
            // 一團有體積的蒸汽：打下的那一幀就已經離開煙囪口。
            let s = hit.strength, power = s * s * (0.6 + 0.4 * amount), lumps = s > 0.6 ? 6 : 2
            var k = 0
            while k < lumps {
                let t = Float(k) / 6, j = random() - 0.5, z = random() - 0.5
                emit(funnel + up * (0.15 + 3.1 * t * power) + SIMD3(j * 0.5 * t, 0, z * 0.4),
                     up * (3.4 + 5.2 * t) * (0.45 + 0.55 * power) + SIMD3(j * 1.6, 0, z * 1.2),
                     radius: (0.40 + 0.62 * t * power, 0.8 + (1.45 + 0.9 * random()) * power), life: 1.15 + 0.75 * t, density: 0.42 + 0.50 * power, heat: 1.1 * (1 - t) * power)
                k += 1
            }
            if s > 0.6 {
                // 汽缸口往外洩的一小口。
                emit(engine.point(SIMD3(-1.75, 0.75, 1.35)), SIMD3(2.0, 0.5, 2.6), radius: (0.22, 0.95 * power), life: 0.7, density: 0.45 * power)
            }
        }
        // 平常的排汽跟著曲柄：每四分之一圈一口；張力裡改成又急又短的喘息。
        let quarter = Int((motion.travel / TrainWorld.lap * TrainWorld.driverTurns * 4).rounded(.down))
        if motion.hush > 0.05 {
            pant += beat.dt * (3.0 + 5.0 * motion.hush)
            if pant >= 1 {
                pant -= 1
                emit(funnel + up * 0.2, up * (3.6 + 1.5 * motion.hush) + SIMD3(0, 0, random() - 0.5), radius: (0.26, 0.72), life: 0.62, density: 0.55, heat: 0.7)
            }
        } else if quarter != stroke, !dropping || age > TrainDrop.end, motion.calm < 0.5 {
            emit(funnel + up * 0.15, up * (2.6 + random()) + SIMD3(0, 0, random() - 0.5), radius: (0.26, 0.95), life: 1.25, density: 0.30 * (1 - motion.calm), heat: 0.4)
        }
        stroke = quarter
    }

    private mutating func advance(_ dt: Float, wind: SIMD3<Float>) {
        var i = 0, alive = false
        let settle = exp(-dt / 0.38)
        while i < Self.capacity {
            if puffs[i].life > 0 {
                puffs[i].age += dt
                if puffs[i].age >= puffs[i].life {
                    puffs[i] = Puff()
                } else {
                    puffs[i].velocity = wind + (puffs[i].velocity - wind) * settle
                    puffs[i].place += puffs[i].velocity * dt
                    alive = true
                }
            }
            i += 1
        }
        isEmpty = !alive
    }

    /// 爆點的那一幀：汽笛的白汽已經衝到最高，兩側汽缸同時洩汽。
    private mutating func blowWhistle(_ engine: TrainPose) {
        let from = engine.point(TrainEngine.whistle)
        var k = 0
        while k < 26 {
            let t = Float(k) / 25, j = random() - 0.5, z = random() - 0.5
            emit(from + engine.y * (0.1 + 9.5 * t) + SIMD3(j * (0.2 + 2.2 * t), 0, z * (0.3 + 1.6 * t)), SIMD3(j * 3 - 1.0, 9 * (1 - t) + 3.0, z * 3),
                 radius: (0.42 + 1.75 * t, 1.3 + 2.1 * t), life: 0.65 + 0.55 * t, density: 1.0, heat: -1)
            k += 1
        }
        vent(engine, power: 1, lumps: 7)
        wasLanded = false
    }

    /// 兩側汽缸貼著橋面往外噴的蒸汽。
    private mutating func vent(_ engine: TrainPose, power: Float, lumps: Int, carried: Float = 0) {
        var k = 0
        while k < lumps * 2 {
            let side: Float = k % 2 == 0 ? 1 : -1, t = Float(k / 2) / Float(max(1, lumps - 1)), j = random() - 0.5
            emit(engine.point(SIMD3(-2.6 + j * 4.4, 0.6 + 0.7 * t, side * (1.4 + 1.5 * t))),
                 engine.x * (carried + 1.5 + 4.5 * t + 3 * j) + engine.z * side * (3.0 + 4.5 * t) + SIMD3(0, 0.8 + 1.0 * random(), 0),
                 radius: (0.55 + 0.45 * t, (1.8 + 1.2 * t) * power), life: 0.85 + 0.60 * random(), density: 0.80 * power, heat: 0.4)
            k += 1
        }
    }

    /// 飛行中沿路留下蒸汽；回到橋上煞車時從兩側洩出一大口。
    private mutating func followTrain(_ engine: TrainPose, age: Float) {
        let arc = TrainDrop.arc(age), last = lastArc ?? arc, gap: Float = 2.6, speed = (arc - TrainDrop.arc(age - 1.0 / 60)) * 60
        var next = (last / gap).rounded(.down) * gap + gap, made = 0
        while next <= arc, made < 6 {
            let back = arc - next
            if next > 4, next < TrainPath.shared.length - 62 {
                emit(engine.point(TrainEngine.funnel - SIMD3(back, -0.3, 0)), engine.y * 2.5 + SIMD3(random() - 0.5, random() - 0.5, random() - 0.5) * 2,
                     radius: (0.45, 1.35 + 0.7 * random()), life: 0.55 + 0.35 * random(), density: 0.55, heat: 0.4)
            }
            next += gap
            made += 1
        }
        // 觸到橋面以後，汽缸一路貼著軌道洩汽。
        if age > 1.62, age < 2.12 {
            let side: Float = random() < 0.5 ? 1 : -1
            emit(engine.point(SIMD3(-2.2, 0.55, side * 1.3)), engine.x * speed * 0.3 + engine.z * side * 2.6 + SIMD3(0, 0.6, 0), radius: (0.45, 1.7), life: 0.70, density: 0.42, heat: 0.3)
        }
        lastArc = arc
        if age > 2.06, !wasLanded {
            wasLanded = true
            // 車還在滑行：蒸汽帶著車速往前，才會留在機車旁邊。
            vent(engine, power: 1.15, lumps: 9, carried: speed * 0.36)
        }
    }

    /// 由舊到新疊；`calm` 大於 0 時加上停車時那一縷不動的白煙。
    func fill(_ out: inout [TrainPuffInstance], calm: Float, funnel: SIMD3<Float>, limit: Int) {
        out.removeAll(keepingCapacity: true)
        if calm > 0 {
            var k = 13
            while k >= 0 {
                let t = Float(k) / 13, x = -3.6 * t * t - 0.35 * sin(t * 7.5) * t, y = 0.12 + 4.7 * t
                out.append(TrainPuffInstance(place: SIMD4(funnel + SIMD3(x, y, 0), 0.24 + 0.92 * t),
                                             look: SIMD4(0.52 * calm * (1 - t) * (1 - t * 0.4) + 0.02 * calm, Float(k) * 0.137, t * 0.8, 0.35 * (1 - t))))
                k -= 1
            }
        }
        var k = max(0, Self.capacity - limit)
        while k < Self.capacity {
            let p = puffs[(cursor + k) % Self.capacity]
            if p.life > 0 {
                let u = p.age / p.life, r = p.small + (p.large - p.small) * (1 - exp(-p.age / 0.42))
                out.append(TrainPuffInstance(place: SIMD4(p.place, r), look: SIMD4(p.density * (1 - u) * (1 - u * u), p.seed, p.age, p.heat * exp(-p.age * (p.heat < 0 ? 7 : 3)))))
            }
            k += 1
        }
    }
}
