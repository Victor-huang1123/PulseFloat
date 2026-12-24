import PulseFloatCore
import simd

/// 浮世繪的狀態：平滑的頻譜、浪的相位、船的彈簧與飛沫。全部由節拍與 dt 推動；靜音後三秒內回到唯一的靜止姿勢。
struct UkiyoMotion {
    struct Boat {
        /// 離平靜海面的高度（向上為正）、速度、俯仰（弧度）。
        var lift: Float = 0, speed: Float = 0, pitch: Float = 0
    }

    struct Drop: BitwiseCopyable {
        /// 位置、半徑、不透明度。
        var place: SIMD4<Float>
    }

    private struct Spray {
        var position, velocity: SIMD2<Float>
        var age: Float = 0, life: Float, size: Float, weight: Float
    }

    static let levelCount = 14, sprayLimit = 260
    /// 船的位置（占畫面寬度的比例）與大小。
    static let boats: [(x: Float, y: Float, scale: Float)] = [(0.335, 134, 1), (0.58, 139, 0.9), (0.84, 132, 0.78)]

    /// 有音樂 0...1。
    private(set) var life: Float = 0
    /// 退潮 0...1：張力的平滑版本，爆點後由巨浪接手慢慢放回來。
    private(set) var draw: Float = 0
    /// 每一列浪往右漂了幾個間距。
    private(set) var phases = [Float](repeating: 0, count: UkiyoSea.rows.count)
    /// 每一列停下來時會落在第幾個間距。播放中跟著相位走；還看得見靜止的形狀時（life < 1）不換，換了浪會變形。
    private(set) var stops = [Float](repeating: 0, count: UkiyoSea.rows.count)
    private(set) var boats = [Boat](repeating: Boat(), count: UkiyoMotion.boats.count)
    private(set) var drops: [Drop] = []
    /// 上一次繪製的畫面寬度；浪要傳多遠、飛沫從哪裡出來都要用。
    var width: Float = 402
    private var fast = [Float](repeating: 0, count: UkiyoMotion.levelCount)
    private var slow = [Float](repeating: 0, count: UkiyoMotion.levelCount)
    private var sprays: [Spray] = []
    private var kicks = BeatPulses(count: 6, lifetime: 1.6)
    private var amount: Float = 1
    private var counter: Float = 0

    var isAtRest: Bool {
        guard life == 0, draw == 0, sprays.isEmpty else { return false }
        var i = 0
        while i < phases.count { if phases[i] != 0 { return false }; i += 1 }
        i = 0
        while i < boats.count { if boats[i].lift != 0 || boats[i].speed != 0 || boats[i].pitch != 0 { return false }; i += 1 }
        i = 0
        while i < fast.count { if fast[i] != 0 || slow[i] != 0 { return false }; i += 1 }
        return true
    }

    mutating func update(frame: SpectrumFrame, beat: BeatField, amount: Float) {
        let dt = beat.dt
        self.amount = amount
        kicks = beat.kicks
        let playing = beat.activity > 0.25
        life = approach(life, playing ? 1 : 0, dt: dt, attack: 0.35, release: 0.26, snap: 0.004)
        followSpectrum(frame, playing: playing, dt: dt)
        if beat.drop.strength > 0 {
            // 巨浪站著的時候海還是低的，讓出富士山；被白沫蓋住時才放回來。
            draw = approach(draw, 0.9 * (1 - UkiyoSea.smooth(1.25, 1.8, beat.drop.age)), dt: dt, attack: 0.12, release: 0.12, snap: 0.001)
        } else {
            draw = approach(draw, beat.tension, dt: dt, attack: 0.22, release: playing ? 0.35 : 0.2, snap: 0.001)
        }
        drift(playing: playing, dt: dt)
        rideBoats(dt)
        advanceSpray(dt)
        emitSpray(beat)
    }

    private mutating func followSpectrum(_ frame: SpectrumFrame, playing: Bool, dt: Float) {
        // 音樂停了就快一點收，整片海才趕得上在三秒內靜下來。
        let quick: Float = playing ? 0.24 : 0.14, late: Float = playing ? 0.45 : 0.2
        var i = 0
        while i < fast.count {
            let value = playing ? BeatField.resample(frame.values, i, of: fast.count) : 0
            fast[i] = approach(fast[i], value, dt: dt, attack: 0.035, release: quick, snap: 0.002)
            slow[i] = approach(slow[i], fast[i], dt: dt, attack: 0.28, release: late, snap: 0.002)
            i += 1
        }
    }

    /// 停下來時滑到 `stops`：那裡和一開始是同一張圖。
    private mutating func drift(playing: Bool, dt: Float) {
        let speeds: [Float] = [0.09, 0.12, 0.19, 0.11]
        var i = 0
        while i < phases.count {
            if playing {
                phases[i] += speeds[i] * dt * (1 - 1.9 * draw)
                if life == 1 { stops[i] = phases[i].rounded() }
                if phases[i] > UkiyoSea.lap { phases[i] -= UkiyoSea.lap; stops[i] -= UkiyoSea.lap }
            } else {
                phases[i] = approach(phases[i], stops[i], dt: dt, attack: 0.26, release: 0.26, snap: 0.002)
                if phases[i] == stops[i], life == 0 { phases[i] = 0; stops[i] = 0 }
            }
            i += 1
        }
    }

    /// 頻譜在橫向位置 0...1 的高度；遠近的列跟得慢，海才會一直滾。
    func level(at position: Float, row: Int) -> Float {
        let x = min(1, max(0, position)) * Float(fast.count - 1), i = min(fast.count - 2, Int(x)), f = UkiyoSea.smooth(x - Float(i))
        let quick = fast[i] + (fast[i + 1] - fast[i]) * f, late = slow[i] + (slow[i + 1] - slow[i]) * f
        return row == UkiyoSea.main ? quick * 0.8 + late * 0.2 : late
    }

    /// 大鼓推出的湧浪此刻的前緣（單位）。
    static func front(_ pulse: BeatPulse, width: Float) -> Float {
        let t = min(1, pulse.age / 0.62)
        return width * (0.04 + 0.26 * pulse.seed + 0.98 * t * (1.15 - 0.15 * t))
    }

    /// 湧浪把這裡抬高多少（約 0...1.6）；打下的那一幀就有六成。
    func surge(at x: Float, width: Float) -> Float {
        var sum: Float = 0, i = 0
        while i < kicks.slots.count {
            let pulse = kicks.slots[i]
            if pulse.strength > 0, pulse.age < 0.95 {
                let offset = (x - Self.front(pulse, width: width)) / 34
                let shape = 1 / (1 + offset * offset * offset * offset + offset * offset * 0.6)
                let power = pulse.strength * pulse.strength * (1.25 - 0.25 * pulse.strength)
                sum = max(sum, power * shape * min(1, 0.62 + pulse.age * 9) * (1 - UkiyoSea.smooth(0.3, 0.95, pulse.age)))
            }
            i += 1
        }
        return sum * (0.55 + 0.45 * amount)
    }

    private mutating func rideBoats(_ dt: Float) {
        var i = 0
        while i < boats.count {
            let x = Self.boats[i].x * width
            func surface(_ x: Float) -> Float { level(at: x / width, row: 0) * 15 * (1 - draw) + surge(at: x, width: width) * 25 }
            let target = surface(x) - 3 * draw, slope = (surface(x + 14) - surface(x - 14)) / 28
            var boat = boats[i], rest = dt
            // 小步積分：dt 0.05 秒時彈簧也不會發散。
            while rest > 0 {
                let step = min(rest, 1 / 120)
                boat.speed += ((target - boat.lift) * 150 - boat.speed * 11) * step
                boat.lift += boat.speed * step
                boat.pitch += (min(0.42, max(-0.42, slope * 0.9 + boat.speed * 0.0016)) - boat.pitch) * min(1, step * 13)
                rest -= step
            }
            if target == 0, abs(boat.lift) < 0.04, abs(boat.speed) < 0.5, abs(boat.pitch) < 0.003 { boat = Boat() }
            boats[i] = boat
            i += 1
        }
    }

    // MARK: - 飛沫

    private mutating func random() -> Float { counter += 1; if counter > 100_000 { counter = 0 }; return UkiyoSea.hash(counter * 0.731) }

    private mutating func throwSpray(from origin: SIMD2<Float>, count: Int, speed: Float, size: Float, spread: Float = 7, weight: Float = 1) {
        var n = 0
        while n < count, sprays.count < Self.sprayLimit {
            let angle = -0.35 - 1.5 * random(), power = speed * (0.45 + 0.75 * random())
            let place = origin + SIMD2(random() - 0.6, random() - 0.6) * spread
            sprays.append(Spray(position: place, velocity: SIMD2(cos(angle), sin(angle)) * power,
                                life: 0.5 + 0.55 * random(), size: size * (0.45 + 0.75 * random()), weight: weight))
            n += 1
        }
    }

    private mutating func emitSpray(_ beat: BeatField) {
        let count = UkiyoSea.count(UkiyoSea.main, width: width), scale = 0.5 + 0.5 * amount
        var k = 0
        while k < beat.kicks.slots.count {
            let pulse = beat.kicks.slots[k]
            k += 1
            guard pulse.strength > 0.45, pulse.age < 0.7 else { continue }
            var before = pulse
            before.age = max(0, pulse.age - beat.dt)
            let now = Self.front(pulse, width: width), last = pulse.age == 0 ? now - 45 : Self.front(before, width: width)
            var i = 0
            while i < count {
                let crest = UkiyoSea.crest(UkiyoSea.main, i, width: width, motion: self)
                if crest.x > last, crest.x <= now {
                    let fresh = 1 - pulse.age / 0.8
                    throwSpray(from: crest.tip, count: Int((3 + 8 * pulse.strength * fresh) * scale), speed: 62 * (0.6 + 0.4 * fresh), size: 1.5)
                }
                i += 1
            }
        }
        if beat.snapNow > 0.12, count > 2 {
            // 高頻打擊落在畫面右側三分之二的某一道浪尖。
            let pick = 2 + Int(beat.snapNow > 0 ? (beat.snapHit?.seed ?? 0) * Float(count - 3) : 0)
            let crest = UkiyoSea.crest(UkiyoSea.main, min(count - 1, pick), width: width, motion: self)
            throwSpray(from: crest.tip, count: Int((2 + 11 * beat.snapNow * beat.snapNow) * scale), speed: 40 + 18 * beat.snapNow, size: 1.05, spread: 9, weight: 0.55)
        }
        let drop = beat.drop
        if drop.strength > 0, drop.age > 0.28, drop.age < 1.15 {
            // 巨浪停住時，浪爪落下雪一般的白點。
            let along = random(), x = (90 + 140 * along) * min(1.5, max(0.8, width / 402)), y = 22 + 46 * along * along
            throwSpray(from: SIMD2(x, y), count: 2, speed: 26, size: 1.7, spread: 26, weight: 0.3)
        }
    }

    private mutating func advanceSpray(_ dt: Float) {
        var i = 0
        while i < sprays.count {
            sprays[i].age += dt
            if sprays[i].age >= sprays[i].life { sprays.swapAt(i, sprays.count - 1); sprays.removeLast(); continue }
            sprays[i].velocity.y += 150 * sprays[i].weight * dt
            sprays[i].velocity *= exp(-dt * 1.1)
            sprays[i].position += sprays[i].velocity * dt
            i += 1
        }
    }

    /// 把飛沫排給 GPU；沒有音樂時是空的。
    mutating func layDrops(lift: Float) {
        drops.removeAll(keepingCapacity: true)
        var i = 0
        while i < sprays.count {
            let s = sprays[i], t = s.age / s.life
            drops.append(Drop(place: SIMD4(s.position.x, s.position.y + lift, s.size * min(1, (1 - t) * 2.4), 1)))
            i += 1
        }
    }
}
