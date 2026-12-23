import Foundation
import PulseFloatCore
import simd

/// 鋼琴的狀態：每個鍵按下多少、每根弦振多大、升起的光。全部由 `BeatField` 與 `SpectrumFrame` 推導，靜音後精確回到燈下安靜的琴。
struct PianoMotion {
    /// 一個音留下的光：`since` 是起音後、`gone` 是放開後經過的秒數（還按著時為負）。
    struct Ribbon {
        var key: Int = 0
        var since: Float = 0, gone: Float = -1
        var strength: Float = 0
        var isAlive: Bool { strength > 0 }
    }

    /// 一個鍵的動態。
    struct Key {
        /// 按下 0...1，會略微彈過頭。
        var press: Float = 0
        var velocity: Float = 0
        /// 琴鍵裡的光。
        var glow: Float = 0
        /// 上一幀的音量；忽然變大就是同一個音又彈了一次。
        var level: Float = 0
        /// 爆點結尾那道光經過時亮起，之後慢慢淡掉。
        var chord: Float = 0
        var isDown = false
    }

    /// 一根弦：亮度、振幅、大鼓掃過的光。
    struct Wire {
        var level: Float = 0, swing: Float = 0, flash: Float = 0
    }

    static let capacity = 192
    static let fieldCount = 64
    /// 光往上升的速度與淡完的高度（畫面單位）；約 70 pt／秒。
    static let speed: Float = 9.6, reach: Float = 13.4
    /// 沒有手指按著的光（爆點結尾那一排）只吐這麼久。
    private static let sprout: Float = 0.15

    private(set) var keys = [Key](repeating: Key(), count: PianoLayout.keyCount)
    private(set) var wires = [Wire](repeating: Wire(), count: PianoLayout.keyCount)
    private(set) var ribbons = [Ribbon](repeating: Ribbon(), count: capacity)
    private(set) var poses = [PianoDrop.Pose](repeating: PianoDrop.Pose(), count: PianoLayout.keyCount)
    /// 沿著鍵盤 64 格，照在琴身上的光（xyz 線性、w 未用）。
    private(set) var field = [SIMD4<Float>](repeating: .zero, count: fieldCount)
    /// 每個鍵被大鼓震起的高度。
    private(set) var hops = [Float](repeating: 0, count: PianoLayout.keyCount)
    private(set) var live: Float = 0
    private(set) var tension: Float = 0
    /// 爆點時琴身讓出舞台的程度。
    private(set) var stage: Float = 0
    private var cursor = 0

    var isSettled: Bool {
        guard live == 0, tension == 0, stage == 0 else { return false }
        var i = 0
        while i < keys.count {
            if keys[i].press != 0 || keys[i].glow != 0 || keys[i].chord != 0 || wires[i].level != 0 || wires[i].swing != 0 { return false }
            i += 1
        }
        i = 0
        while i < ribbons.count {
            if ribbons[i].isAlive { return false }
            i += 1
        }
        return true
    }

    mutating func update(beat: BeatField, frame: SpectrumFrame, tones: PianoTones, amount: Float) {
        live = approach(live, beat.activity > 0.02 ? 1 : 0, dt: beat.dt, attack: 0.25, release: 0.30, snap: 4e-3)
        let drop = beat.drop
        // 張力可能在一幀內歸零（暫停、音樂忽然全停）：燈慢慢亮回來；爆點時快得多，但仍有幾幀的坡度。
        tension = approach(tension, beat.tension, dt: beat.dt, attack: 0.06, release: drop.strength > 0 ? 0.07 : 0.22)
        stage = drop.strength > 0 ? PianoDrop.smooth(0, 0.16, drop.age) * (1 - PianoDrop.smooth(1.7, 2.38, drop.age)) : 0
        advanceRibbons(beat.dt)
        play(beat, notes: frame.notes)
        strikeChord(beat)
        vibrate(beat, values: frame.values, amount: amount)
        fly(beat)
        illuminate(tones, amount: amount)
    }

    // MARK: - 音

    private mutating func advanceRibbons(_ dt: Float) {
        var i = 0
        while i < ribbons.count {
            if ribbons[i].isAlive {
                ribbons[i].since += dt
                if ribbons[i].gone >= 0 {
                    ribbons[i].gone += dt
                } else if ribbons[i].since > Self.sprout, !keys[ribbons[i].key].isDown {
                    ribbons[i].gone = 0
                }
                if ribbons[i].gone * Self.speed > Self.reach { ribbons[i] = Ribbon() }
            }
            i += 1
        }
    }

    private mutating func release(_ key: Int) {
        var i = 0
        while i < ribbons.count {
            if ribbons[i].isAlive, ribbons[i].key == key, ribbons[i].gone < 0 { ribbons[i].gone = 0 }
            i += 1
        }
    }

    private mutating func play(_ beat: BeatField, notes: [Float]) {
        let dt = beat.dt, isPlaying = beat.activity > 0
        // 張力：中央幾個鍵在顫音。
        let trill = beat.tension > 0.25 ? beat.tension : 0
        var i = 0
        while i < keys.count {
            var key = keys[i]
            let level = isPlaying && i < notes.count ? BeatField.unit(notes[i]) : 0
            let struck = level > 0 && (!key.isDown || level > key.level + 0.16)
            if struck {
                release(i)
                ribbons[cursor] = Ribbon(key: i, strength: 0.35 + 0.65 * level)
                cursor = (cursor + 1) % Self.capacity
                key.velocity = 0
            } else if key.isDown && level == 0 {
                release(i)
            }
            key.isDown = level > 0
            // 起音之後記住的音量慢慢跟著聲音降下來，重彈才分得出來。
            key.level = struck ? level : min(level, key.level + dt)
            var target: Float = level > 0 ? 0.75 + 0.25 * level : 0
            let middle = abs(i - 43)
            if trill > 0, middle <= 5, (i * 5) % 7 < 3 {
                target = max(target, trill * (0.5 + 0.5 * beat.wave(26 + Double(i % 3) * 4, Double(i) * 2.4)))
            }
            if target > key.press {
                key.press = approach(key.press, target, dt: dt, attack: 0.016, release: 0.03, snap: 1e-3)
                key.velocity = 0
            } else {
                // 放開：有阻尼的彈簧，稍微彈過頭；分成固定的小步，dt 再大也穩定。
                var step = 0
                while step < 4 {
                    let h = dt / 4
                    key.velocity += ((target - key.press) * 900 - key.velocity * 34) * h
                    key.press += key.velocity * h
                    step += 1
                }
                if target == 0 && abs(key.press) < 2e-3 && abs(key.velocity) < 0.05 { key.press = 0; key.velocity = 0 }
            }
            key.glow = approach(key.glow, max(level * (0.55 + 0.45 * level), target * trill * 0.7), dt: dt, attack: 0.008, release: 0.12, snap: 3e-3)
            keys[i] = key
            i += 1
        }
    }

    /// 最後一個鍵落定：光從它開始往回跑過整個鍵盤與琴弦，經過的鍵亮起、吐出一小段光。
    private mutating func strikeChord(_ beat: BeatField) {
        let age = beat.drop.age, isRunning = beat.drop.strength > 0 && age >= PianoDrop.lastLanding
        var i = 0
        while i < keys.count {
            let since = age - PianoDrop.chord(PianoLayout.keys[i].along)
            // 音樂已經停了就不再放，才來得及在 3 秒內靜下來。
            let isLit = isRunning && since >= 0 && since < 0.05 && beat.activity > 0.2
            keys[i].chord = approach(keys[i].chord, isLit ? 1 : 0, dt: beat.dt, attack: 0.03, release: 0.17, snap: 3e-3)
            if isLit, since < beat.dt, !keys[i].isDown {
                ribbons[cursor] = Ribbon(key: i, strength: 0.8)
                cursor = (cursor + 1) % Self.capacity
            }
            i += 1
        }
    }

    // MARK: - 弦

    private static let lowest = log(Float(30)), highest = log(Float(16_000))
    /// 這根弦的頻率在頻譜上的位置（`VisualizerConfig` 預設的 30 Hz...16 kHz）。
    private static let positions: [Float] = (0..<PianoLayout.keyCount).map { index in
        (log(27.5 * pow(2, Float(index) / 12)) - lowest) / (highest - lowest)
    }

    private mutating func vibrate(_ beat: BeatField, values: [Float], amount: Float) {
        let kicks = beat.kicks.slots, isPlaying = beat.activity > 0, hush = 1 - 0.75 * beat.tension
        var i = 0
        while i < wires.count {
            let along = PianoLayout.keys[i].along
            let band = isPlaying ? BeatField.sample(values, at: Self.positions[i]) : 0
            var wire = wires[i]
            let shaped = min(1, band * band * 0.75 + band * 0.35 + keys[i].glow * 0.5) * hush
            wire.level = approach(wire.level, shaped, dt: beat.dt, attack: 0.018, release: 0.16, snap: 3e-3)
            wire.flash = 0
            var swing: Float = 0, hop: Float = 0, slot = 0
            while slot < kicks.count {
                let kick = kicks[slot]
                if kick.strength > 0, kick.age < 1 {
                    let power = kick.strength * (0.3 + 0.7 * kick.strength)
                    // 低音弦整片盪開；同時一道光從低音掃向高音，約 0.45 秒走完。
                    let low = max(0, 1 - along / 0.42)
                    swing += power * low * exp(-kick.age / 0.20)
                    let gap = (along - kick.age / 0.45) / 0.085
                    let front = exp(-gap * gap) * (gap > 0 ? 1 : max(0, 1 + gap * 0.1))
                    wire.flash += power * (front * (1 - 0.45 * along) + low * 0.7 * exp(-kick.age / 0.10))
                    hop += power * front * 0.9 + power * 0.35 * exp(-kick.age / 0.05)
                }
                slot += 1
            }
            if beat.drop.strength > 0 {
                // 弦跟著滑奏一根根亮，不是整片同時。
                let since = beat.drop.age - PianoDrop.launch(along)
                wire.flash += 0.25 * exp(-beat.drop.age / 0.16) + (since > 0 ? 0.9 * exp(-since / 0.16) : 0)
            }
            wire.flash += keys[i].chord * 0.55
            wire.flash = min(1.5, wire.flash) * amount
            wire.swing = swing > 4e-3 ? min(1, swing * amount) : 0
            hops[i] = min(1, hop) * 0.17 * amount
            wires[i] = wire
            i += 1
        }
    }

    // MARK: - 爆點與照明

    private mutating func fly(_ beat: BeatField) {
        let drop = beat.drop
        var i = 0
        while i < poses.count {
            let key = PianoLayout.keys[i]
            poses[i] = drop.strength > 0 ? PianoDrop.pose(age: drop.age, along: key.along, isBlack: key.isBlack, seed: drop.seed) : PianoDrop.Pose()
            i += 1
        }
    }

    private mutating func illuminate(_ tones: PianoTones, amount: Float) {
        var i = 0
        while i < Self.fieldCount {
            field[i] = .zero
            i += 1
        }
        i = 0
        while i < keys.count {
            let power = keys[i].glow * 0.9 + wires[i].flash * 0.30 + (poses[i].flash + keys[i].chord) * 0.5
            if power > 0.002 {
                let color = SIMD4(tones.light(PianoLayout.keys[i].tone) * power, 0)
                let at = PianoLayout.keys[i].along * Float(Self.fieldCount - 1)
                var cell = max(0, Int(at) - 4)
                while cell <= min(Self.fieldCount - 1, Int(at) + 5) {
                    let d = (Float(cell) - at) / 1.7
                    field[cell] += color * exp(-d * d)
                    cell += 1
                }
            }
            i += 1
        }
    }
}
