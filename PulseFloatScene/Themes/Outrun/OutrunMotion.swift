import Foundation
import PulseFloatCore
import simd

/// 公路的時間狀態：里程、頻譜山脈、懸吊、燈、路邊的門架與棕櫚。值型別，靜音後 3 秒內全部收斂到同一個停車位置。
struct OutrunMotion {
    static let columns = 72
    static let ranges = 3
    /// 路上所有圖樣共同的週期（公尺）：格線 3、車道線 12、路邊物件 8 × 3 種、柏油 12／24。
    static let lap: Float = 24
    static let pairSpacing: Float = 8
    static let pairCount = 12
    private static let brakeTime: Float = 2.0

    /// 三層山脈的高度（0...1），前面的一層是現在，後面的是剛才。
    private(set) var ridge = [Float](repeating: 0, count: columns * ranges)
    /// 里程 0..<lap；靜止時一定是 0。
    private(set) var travel: Float = 0
    private(set) var speed: Float = 0
    /// 音樂的有無與響度。
    private(set) var life: Float = 0
    private(set) var energy: Float = 0
    private(set) var tension: Float = 0
    /// 爆點那一刻的張力：鏡頭與夕陽從這裡彈回來。
    private(set) var held: Float = 0
    /// 懸吊：垂直位移（公尺）、俯仰與側傾（弧度）。
    private(set) var heave = Spring(), pitch = Spring(), roll = Spring()
    private(set) var lamp: Float = 0
    private(set) var sway: Float = 0
    private(set) var yaw: Float = 0
    /// 每一對路邊物件還亮著多少，由近到遠。
    private(set) var lights = [Float](repeating: 0, count: pairCount)
    private var brake: (from: Float, distance: Float, speed: Float, age: Float)?

    struct Spring {
        var value: Float = 0
        var velocity: Float = 0
        var isStill: Bool { value == 0 && velocity == 0 }

        mutating func update(stiffness: Float, damping: Float, dt: Float) {
            // 半隱式 Euler：dt 0.05 時分段才穩定。
            let steps = max(1, Int((dt * 125).rounded(.up))), h = dt / Float(steps)
            var i = 0
            while i < steps {
                velocity += (-stiffness * value - damping * velocity) * h
                value += velocity * h
                i += 1
            }
            if abs(value) < 2e-4, abs(velocity) < 4e-3 { (value, velocity) = (0, 0) }
        }
    }

    var isAtRest: Bool {
        guard life == 0, energy == 0, tension == 0, speed == 0, travel == 0, lamp == 0, sway == 0, yaw == 0,
              heave.isStill, pitch.isStill, roll.isStill else { return false }
        var i = 0
        while i < ridge.count {
            if ridge[i] != 0 { return false }
            i += 1
        }
        i = 0
        while i < lights.count {
            if lights[i] != 0 { return false }
            i += 1
        }
        return true
    }

    mutating func update(frame: SpectrumFrame, beat: BeatField, amount: Float) {
        let dt = beat.dt, playing = beat.activity > 0.02
        updateRidge(frame, dt: dt)
        life = approach(life, playing ? 1 : 0, dt: dt, attack: 0.35, release: 0.42, snap: 6e-3)
        let loud = playing ? min(1, 0.3 * beat.level + 0.8 * beat.energy) : 0
        energy = approach(energy, loud < 3e-3 ? 0 : loud, dt: dt, attack: 0.18, release: 0.40, snap: 4e-3)
        if beat.dropHit != nil { held = max(tension, beat.tension) }
        tension = approach(tension, beat.dropHit == nil ? beat.tension : 0, dt: dt, attack: 0.05, release: beat.dropHit == nil ? 0.14 : 0, snap: 3e-3)
        updateTravel(beat, playing: playing, dt: dt)
        updateBody(beat, playing: playing, amount: amount, dt: dt)
    }

    private mutating func updateRidge(_ frame: SpectrumFrame, dt: Float) {
        var i = 0
        while i < Self.columns {
            let value = BeatField.resample(frame.values, i, of: Self.columns)
            ridge[i] = approach(ridge[i], value < 3e-3 ? 0 : value, dt: dt, attack: 0.016, release: 0.15, snap: 3e-3)
            var range = 1
            while range < Self.ranges {
                let k = range * Self.columns + i
                ridge[k] = approach(ridge[k], ridge[k - Self.columns], dt: dt, attack: 0.16, release: 0.26, snap: 4e-3)
                range += 1
            }
            i += 1
        }
    }

    private mutating func updateTravel(_ beat: BeatField, playing: Bool, dt: Float) {
        var step: Float = 0
        if playing {
            brake = nil
            // 大場面裡鏡頭停在原地看車繞圈，回到地面時路才重新退後。
            let staged = beat.drop.strength > 0 ? Self.smooth(0.0, 0.12, beat.drop.age) * (1 - Self.smooth(1.55, 2.2, beat.drop.age)) : 0
            let target = (7 + 15 * energy) * (1 - 0.86 * tension) * (1 - 0.97 * staged)
            speed = approach(speed, target, dt: dt, attack: 0.30, release: 0.22)
            step = speed * dt
        } else if speed > 0 || travel > 0 {
            // 停車點固定在週期的整數倍，任何一首歌停下來都是同一張圖。
            var now = brake ?? {
                let least = 1.0 + speed * 0.55, whole = ((travel + least) / Self.lap).rounded(.up) * Self.lap
                return (from: travel, distance: whole - travel, speed: speed, age: 0)
            }()
            func path(_ age: Float) -> Float {
                let t = min(1, age / Self.brakeTime), t2 = t * t, t3 = t2 * t
                return (t3 - 2 * t2 + t) * now.speed * Self.brakeTime + (3 * t2 - 2 * t3) * now.distance
            }
            let before = path(now.age)
            now.age += dt
            step = max(0, path(now.age) - before)
            brake = now
            if now.age >= Self.brakeTime {
                (travel, speed, step) = (0, 0, 0)
                brake = nil
            } else {
                speed = max(1e-3, dt > 0 ? step / dt : speed)
            }
        }
        let before = Int(travel / Self.pairSpacing)
        travel += step
        let passed = Int(travel / Self.pairSpacing) - before
        if passed > 0 {
            var i = 0
            while i < lights.count { lights[i] = i + passed < lights.count ? lights[i + passed] : 0; i += 1 }
        }
        travel = travel.truncatingRemainder(dividingBy: Self.lap)
    }

    private mutating func updateBody(_ beat: BeatField, playing: Bool, amount: Float, dt: Float) {
        let push = min(1.35, 0.4 + 0.6 * amount)
        if let hit = beat.kickHit {
            let force = hit.strength * hit.strength * push
            // 第一幀就看得到：直接壓下去一段，再讓彈簧接手。
            heave.value -= 0.020 * force
            heave.velocity -= 0.55 * force
            pitch.value += 0.007 * force
            pitch.velocity += 0.22 * force
            roll.velocity += (hit.seed - 0.5) * 0.18 * force
        }
        if beat.dropHit != nil { pitch.velocity += 0.75 * push }
        heave.update(stiffness: 420, damping: 15, dt: dt)
        pitch.update(stiffness: 260, damping: 12, dt: dt)
        roll.update(stiffness: 190, damping: 10, dt: dt)
        lamp = approach(lamp, 0, dt: dt, attack: 0, release: 0.13)
        lamp = max(lamp, beat.kickNow * beat.kickNow)

        // 在車道裡慢慢飄，車頭跟著轉一點。
        let drift = playing ? life * (1 - tension) : 0
        let goal = drift * (0.13 * beat.wave(0.55) + 0.06 * beat.wave(1.31, 1.2)), turn = drift * (0.013 * beat.wave(0.55, .pi / 2) + 0.012 * beat.wave(1.31, 2.8))
        sway = approach(sway, goal, dt: dt, attack: 0.35, release: 0.35, snap: playing ? 0 : 2e-3)
        yaw = approach(yaw, turn, dt: dt, attack: 0.25, release: 0.25, snap: playing ? 0 : 4e-4)

        var i = 0
        while i < lights.count {
            lights[i] = approach(lights[i], 0, dt: dt, attack: 0, release: 0.26, snap: 4e-3)
            i += 1
        }
        if let hit = beat.snapHit {
            // 強的小鼓點亮眼前那一對，輕的 hi-hat 落在比較遠的地方。
            let near = travel.truncatingRemainder(dividingBy: Self.pairSpacing) > 5 ? 2 : 1
            let slot = near + (hit.strength > 0.6 ? 0 : 1 + Int(hit.seed * 2.99))
            lights[slot] = max(lights[slot], hit.strength)
        }
    }

    static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }
}
