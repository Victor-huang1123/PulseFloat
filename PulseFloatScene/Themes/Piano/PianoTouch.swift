import Foundation
import simd

/// 手指在琴上：滑過琴鍵是一串滑奏，滑過琴弦是撥弦，按下是重重一個音，整台琴跟著共鳴。
///
/// 全部是疊在 `PianoMotion` 上面的量，平復後剛好是 0；沒有音樂時就回到燈下那台安靜的琴。位置是畫面單位（`PianoLayout`）。
struct PianoTouch {
    /// 一個鍵與它的弦。
    struct Voice {
        /// 按下多少；重音會按得比平常更深。
        var press = TouchSpring()
        /// 手指在上面，或還要按著幾秒。
        var isUnderFinger = false, isDown = false
        var hold: Float = 0, depth: Float = 0
        /// 還有幾秒才輪到它（一幀滑過很多鍵時依序落下）；負的是沒有。
        var delay: Float = -1, force: Float = 0
        var glow: Float = 0, level: Float = 0, swing: Float = 0, flash: Float = 0
        /// 琴槌敲到弦的那一點光。
        var hammer: Float = 0
        /// 琴身的震動讓琴鍵跳起多高。
        var hop: Float = 0

        var isStill: Bool { press.isStill && hold <= 0 && delay < 0 && glow == 0 && level == 0 && swing == 0 && flash == 0 && hammer == 0 && hop == 0 }
    }

    /// 重音從那個鍵往兩側傳過所有的弦。
    private struct Wave {
        var x: Float, strength: Float, age: Float = 0
    }

    /// 這一幀劃過的一段，在畫面單位裡。
    private struct Stroke { var from, to: SIMD2<Float> }

    /// 重音的共鳴：八度、五度與更高的泛音。
    private static let partials: [(step: Int, share: Float)] = [(12, 0.90), (-12, 0.80), (19, 0.70), (24, 0.60), (28, 0.50), (31, 0.42), (-24, 0.55)]
    static let capacity = 200
    /// 比這更強的光是重音，光柱更寬。
    static let heavy: Float = 1.12
    private static let waveSpeed: Float = 74, waveLife: Float = 0.95
    /// 每根弦在畫面上的兩端。
    private static let strings: [(SIMD2<Float>, SIMD2<Float>)] = PianoLayout.wires.map { (project($0.start), project($0.end)) }

    private(set) var isActive = true
    private(set) var voices = [Voice](repeating: Voice(), count: PianoLayout.keyCount)
    private(set) var ribbons: [PianoMotion.Ribbon] = []
    /// 琴身上的光：原本的加上手指的。
    private(set) var field = [SIMD4<Float>](repeating: .zero, count: PianoMotion.fieldCount)
    private var waves: [Wave] = []
    /// 手指靠近時琴身映出的一點光。
    private var near = SIMD2<Float>.zero
    private var sway = SIMD2<Float>.zero

    init() {
        ribbons.reserveCapacity(Self.capacity)
        waves.reserveCapacity(6)
    }

    private static func project(_ p: SIMD2<Float>) -> SIMD2<Float> {
        let away = PianoLayout.distance - 2.25 * sin(PianoLayout.pitch) - (p.y - PianoLayout.target) * cos(PianoLayout.pitch)
        return SIMD2(p.x * PianoLayout.distance / away, PianoLayout.screenHeight(y: 2.25, z: p.y))
    }

    /// 畫面上的一點落在高度 y 的水平面哪裡（x、z）。
    private static func land(_ at: SIMD2<Float>, y: Float) -> SIMD2<Float> {
        let s = sin(PianoLayout.pitch), c = cos(PianoLayout.pitch), d = PianoLayout.distance
        let fall = -s * d + c * at.y, t = (y - s * d) / min(-1, fall)
        return SIMD2(at.x * t, PianoLayout.target + c * d + (-c * d - s * at.y) * t)
    }

    /// 琴鍵後面的面板與前面的鍵座也算碰到琴鍵，整條鍵盤沒有劃過去卻沒反應的地方。
    private static func reach(_ at: SIMD2<Float>) -> SIMD2<Float> {
        SIMD2(at.x, at.y > 2.4 && at.y < strings[0].0.y ? 2.4 : (at.y < -2.4 && at.y > -4.6 ? -2.4 : at.y))
    }

    // MARK: - 每幀

    /// - Parameter gain: 爆點與張力進行中減弱。
    mutating func update(_ pointer: PointerField, motion: PianoMotion, tones: PianoTones, gain: Float, dt: Float) {
        let unit = PianoLayout.unit(pointer.size)
        func place(_ p: SIMD2<Float>) -> SIMD2<Float> {
            SIMD2(p.x - pointer.size.x * 0.5, PianoLayout.line(pointer.size.y, unit: unit) - p.y) / unit
        }
        let stroke = Stroke(from: place(pointer.previous), to: place(pointer.position))
        decay(dt)
        near = SIMD2(stroke.to.x, pointer.presence * (0.16 + 0.34 * pointer.pace) * gain)
        if pointer.presence > 0 {
            let force = (0.34 + 0.62 * pointer.pace) * gain
            glide(stroke, force: force, calm: pointer.calm)
            strum(stroke, force: force, calm: pointer.calm)
        }
        var index = 0
        // 手指收走了，或只是停在那裡：放開。
        while pointer.presence < 0.5, index < voices.count { voices[index].isUnderFinger = false; index += 1 }
        if let press = pointer.press { pound(place(press), gain: gain, calm: pointer.calm) }
        shake(pointer.sway)
        resonate(dt, calm: pointer.calm)
        move(dt, calm: pointer.calm)
        rise(dt)
        illuminate(motion, tones)
        isActive = !pointer.isIdle || !ribbons.isEmpty || !waves.isEmpty || voices.contains { !$0.isStill }
    }

    // MARK: - 手指

    /// 這一段劃過哪些鍵。手指還在上面的不重彈；劃得再快也一個不漏。
    private mutating func glide(_ stroke: Stroke, force: Float, calm: Bool) {
        let from = Self.reach(stroke.from), to = Self.reach(stroke.to)
        let white = (Self.land(from, y: 0), Self.land(to, y: 0)), black = (Self.land(from, y: 0.56), Self.land(to, y: 0.56))
        let span = max(0.01, abs(white.1.x - white.0.x))
        var index = 0
        while index < voices.count {
            let key = PianoLayout.keys[index], path = key.isBlack ? black : white
            let run = path.1.x - path.0.x, t = abs(run) > 1e-4 ? min(1, max(0, (key.x - path.0.x) / run)) : 1
            let z = path.0.y + (path.1.y - path.0.y) * t
            let length = key.isBlack ? PianoLayout.blackLength + 0.1 : PianoLayout.whiteLength + 0.5
            // 白鍵的後半夾在黑鍵之間，露出來的比較窄。
            let half: Float = key.isBlack ? 0.31 : (z < PianoLayout.blackLength ? 0.19 : 0.5)
            let isCrossed = z > -0.4 && z < length && min(path.0.x, path.1.x) < key.x + half && max(path.0.x, path.1.x) > key.x - half
            let isOn = path.1.y > -0.4 && path.1.y < length && abs(path.1.x - key.x) < half
            if isCrossed, !voices[index].isUnderFinger {
                let wait = span > 3 ? abs(key.x - path.0.x) / span * min(0.09, span * 0.0035) : 0
                strike(index, force: force, after: wait, hold: 0.13 + 0.10 * force, calm: calm)
            }
            voices[index].isUnderFinger = isOn
            index += 1
        }
    }

    /// 手指橫過弦的上方：被跨過的每一根弦彈開、發光。
    private mutating func strum(_ stroke: Stroke, force: Float, calm: Bool) {
        let path = stroke.to - stroke.from
        guard simd_length_squared(path) > 1e-8 else { return }
        var index = 0
        while index < voices.count {
            let (a, b) = Self.strings[index], line = b - a, gap = a - stroke.from
            let cross = path.x * line.y - path.y * line.x
            if abs(cross) > 1e-6 {
                let t = (gap.x * line.y - gap.y * line.x) / cross, u = (gap.x * path.y - gap.y * path.x) / cross
                if t > 0, t <= 1, u > -0.02, u < 1.02 { pluck(index, force: force * 1.25, calm: calm) }
            }
            index += 1
        }
    }

    private mutating func pluck(_ index: Int, force: Float, calm: Bool) {
        voices[index].flash = max(voices[index].flash, 0.95 * force)
        guard !calm else { return }
        voices[index].level = max(voices[index].level, min(1, 0.75 * force))
        voices[index].swing = max(voices[index].swing, min(1, 1.1 * force))
    }

    private mutating func strike(_ index: Int, force: Float, after delay: Float, hold: Float, depth: Float = 1, calm: Bool) {
        voices[index].force = force
        voices[index].hold = calm ? 0 : hold + delay
        voices[index].depth = depth
        if delay > 0 { voices[index].delay = delay } else { sound(index, calm: calm) }
    }

    /// 琴槌敲到弦：鍵亮起來、弦振動、光開始往上升。
    private mutating func sound(_ index: Int, calm: Bool) {
        let force = voices[index].force
        voices[index].delay = -1
        voices[index].glow = max(voices[index].glow, min(1.1, 0.45 + 0.65 * force))
        pluck(index, force: force, calm: calm)
        guard !calm else { return }
        // 第一幀就看得到鍵已經往下走。
        voices[index].press.value = max(voices[index].press.value, 0.45 * voices[index].depth)
        voices[index].hammer = min(1.2, 0.4 + force)
        voices[index].isDown = true
        release(index)
        if ribbons.count >= Self.capacity { ribbons.removeFirst() }
        ribbons.append(PianoMotion.Ribbon(key: index, strength: min(1.25, 0.25 + 0.75 * force)))
    }

    /// 重音：最近的鍵按到底，泛音的弦跟著響，一道波傳過整台琴。
    private mutating func pound(_ at: SIMD2<Float>, gain: Float, calm: Bool) {
        let spot = Self.land(at, y: 0), top = Self.land(at, y: 0.56)
        var best = 0, nearest = Float.infinity, index = 0
        while index < voices.count {
            let key = PianoLayout.keys[index]
            // 按在弦上時，彈的是那根弦的鍵。
            let string = Self.strings[index], isInside = at.y > string.0.y && at.y < string.1.y
            let share = isInside ? (at.y - string.0.y) / max(0.01, string.1.y - string.0.y) : 0
            let x = isInside ? string.0.x + (string.1.x - string.0.x) * share - at.x : key.x - (key.isBlack ? top.x : spot.x)
            let distance = abs(x) + (key.isBlack && !isInside && top.y > PianoLayout.blackLength ? 10 : 0) - (key.isBlack ? 0.2 : 0)
            if distance < nearest { (best, nearest) = (index, distance) }
            index += 1
        }
        strike(best, force: 1.35 * gain, after: 0, hold: 0.55, depth: 1.45, calm: calm)
        if waves.count < 6 { waves.append(Wave(x: PianoLayout.keys[best].x, strength: gain)) }
        for partial in Self.partials where voices.indices.contains(best + partial.step) {
            strike(best + partial.step, force: partial.share * gain, after: 0.03 + abs(Float(partial.step)) * 0.0085, hold: 0.26, depth: 0.55, calm: calm)
        }
    }

    // MARK: - 餘韻

    private mutating func decay(_ dt: Float) {
        let glow = exp(-dt / 0.20), level = exp(-dt / 0.34), swing = exp(-dt / 0.30), flash = exp(-dt / 0.13), hammer = exp(-dt / 0.045)
        func fade(_ value: inout Float, _ rate: Float, floor: Float = 0) {
            value = floor + (value - floor) * (value > floor ? rate : 1)
            if value < 4e-3 { value = 0 }
        }
        var index = 0
        while index < voices.count {
            fade(&voices[index].glow, glow, floor: voices[index].isUnderFinger ? 0.32 : 0)
            fade(&voices[index].level, level)
            fade(&voices[index].swing, swing)
            fade(&voices[index].flash, flash)
            fade(&voices[index].hammer, hammer)
            voices[index].hop = 0
            index += 1
        }
    }

    /// 拖動視窗時琴身晃動，弦跟著嗡嗡響、琴鍵輕輕跳。
    private mutating func shake(_ now: SIMD2<Float>) {
        let jolt = min(1, simd_length(now - sway) * 7), lean = simd_length(now)
        sway = now
        guard lean > 0 else { return }
        var index = 0
        while index < voices.count {
            let along = PianoLayout.keys[index].along
            voices[index].swing = max(voices[index].swing, min(0.75, lean * 0.8) * (1 - 0.6 * along))
            voices[index].level = max(voices[index].level, min(0.45, lean * 0.42))
            voices[index].hop += jolt * 0.16 * (0.5 + 0.5 * sin(Float(index) * 2.4 + lean * 9))
            index += 1
        }
    }

    private mutating func resonate(_ dt: Float, calm: Bool) {
        var slot = 0
        while slot < waves.count {
            let before = waves[slot].age * Self.waveSpeed
            waves[slot].age += dt
            let wave = waves[slot], front = wave.age * Self.waveSpeed, fade = max(0, 1 - wave.age / Self.waveLife)
            var index = 0
            while index < voices.count {
                let distance = abs(PianoLayout.keys[index].x - wave.x), power = wave.strength * exp(-distance / 34)
                let gap = (distance - front) / 3.4, crest = exp(-gap * gap) * fade * fade
                // 波走過之後，弦還在自己盪；兩幀之間跨過的也算。
                if distance <= front, distance >= before {
                    pluck(index, force: 0.80 * power, calm: calm)
                }
                voices[index].flash = max(voices[index].flash, 1.25 * power * crest)
                if !calm { voices[index].hop += 0.34 * power * crest }
                index += 1
            }
            if waves[slot].age >= Self.waveLife { waves.remove(at: slot) } else { slot += 1 }
        }
    }

    private mutating func move(_ dt: Float, calm: Bool) {
        var index = 0
        while index < voices.count {
            if voices[index].delay >= 0 {
                voices[index].delay -= dt
                if voices[index].delay < 0 { sound(index, calm: calm) }
            }
            if voices[index].hold > 0 { voices[index].hold = max(0, voices[index].hold - dt) }
            let isDown = voices[index].delay < 0 && (voices[index].hold > 0 || (voices[index].isUnderFinger && !calm))
            if voices[index].isDown, !isDown { release(index) }
            voices[index].isDown = isDown
            if isDown {
                voices[index].press.advance(dt: dt, to: voices[index].depth, frequency: 8, damping: 0.75)
            } else {
                // 放開：彈回來時略微過頭，抖一下才停。
                voices[index].press.advance(dt: dt, frequency: 4.6, damping: 0.36, snap: 3e-3)
            }
            index += 1
        }
    }

    /// 鍵放開了，光不再從那裡冒出來。
    private mutating func release(_ key: Int) {
        var index = 0
        while index < ribbons.count {
            if ribbons[index].key == key, ribbons[index].gone < 0 { ribbons[index].gone = 0 }
            index += 1
        }
    }

    private mutating func rise(_ dt: Float) {
        var index = 0
        while index < ribbons.count {
            ribbons[index].since += dt
            if ribbons[index].gone >= 0 { ribbons[index].gone += dt }
            index += 1
        }
        ribbons.removeAll { $0.gone * PianoMotion.speed > PianoMotion.reach }
    }

    private mutating func illuminate(_ motion: PianoMotion, _ tones: PianoTones) {
        var index = 0
        while index < field.count { field[index] = motion.field[index]; index += 1 }
        func shine(_ along: Float, _ color: SIMD3<Float>, width: Float) {
            let at = along * Float(field.count - 1), reach = Int(width * 2.6)
            var cell = max(0, Int(at) - reach)
            while cell <= min(field.count - 1, Int(at) + reach + 1) {
                let d = (Float(cell) - at) / width
                field[cell] += SIMD4(color * exp(-d * d), 0)
                cell += 1
            }
        }
        index = 0
        while index < voices.count {
            let key = PianoLayout.keys[index], power = voices[index].glow * 0.75 + voices[index].flash * 0.55
            if power > 0 { shine(key.along, tones.light(key.tone) * power, width: 1.7) }
            index += 1
        }
        if near.y > 0 {
            let along = min(1, max(0, (near.x + 26) / 52))
            shine(along, tones.light(along) * near.y, width: 3.4)
        }
    }
}
