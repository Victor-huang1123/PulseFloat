import PulseFloatCore
import simd

/// 與 MSL 的 `LanternLight` 逐位元相同。
struct LanternLight: BitwiseCopyable {
    /// 竹圈中心 x、y，燈高，傾斜。
    var place = SIMD4<Float>.zero
    /// 轉角、火力、字、紙色。
    var look = SIMD4<Float>.zero
    /// 不透明度、失焦、空氣透視、仰角。
    var air = SIMD4<Float>.zero
}

/// 前排的燈：每一盞是繫在線上的氣球，高度與火力跟著一段頻率；重拍時脫手一盞、飛進遠方，原位由下面升起新的一盞。
struct LanternRow {
    static let most = 22
    /// 竹圈停在岸上時的 y、岸的 y（畫面高 = 1）。
    static let ground: Float = 0.792, bank: Float = 0.806, tall: Float = 0.172
    /// 脫手的燈飛多久（秒）；短於 3 秒，靜音後才收得完。
    static let flight: Float = 2.5

    private struct Slot {
        var height: Float = 0, velocity: Float = 0
        var roll: Float = 0, rolling: Float = 0
        var fire: Float = LanternRow.calmFire
        /// 新的一盞點起來的進度；1 是平常。
        var born: Float = 1
        var glyph: Float = 0, tint: Float = 0
    }
    private struct Escape {
        var age: Float = 0, alive = false
        var from = SIMD2<Float>.zero
        var size: Float = 0, turn: Float = 0, fire: Float = 0, glyph: Float = 0, tint: Float = 0, side: Float = 0
    }

    static let calmFire: Float = 0.58
    /// 紙色的順序：暖色之間穿插配色染的紙。
    private static let papers: [Float] = [0, 1, 2, 0, 3, 4, 1, 0, 5, 1, 3, 2, 0, 4, 1, 3, 5, 0, 2, 1, 0, 3]

    private var slots = [Slot](repeating: Slot(), count: LanternRow.most)
    private var escapes = [Escape](repeating: Escape(), count: 8)
    private var nextGlyph: Float = 0
    /// 收燈的程度 0...1（張力）。
    private(set) var hush: Float = 0
    private(set) var presence: Float = 0
    /// 整排的火光平均。
    private(set) var glow: Float = LanternRow.calmFire
    private(set) var count = 18
    /// 給 GPU 的燈：脫手的在前（較遠），前排在後。
    private(set) var lights = [LanternLight](repeating: LanternLight(), count: LanternRow.most + 8)
    private(set) var isSettled = true

    init() {
        var index = 0
        while index < slots.count {
            slots[index].glyph = Float((index * 5) % 12)
            slots[index].tint = Self.papers[index % Self.papers.count]
            index += 1
        }
    }

    /// 盞數跟著寬高比：一般視窗 18 盞，縮圖只畫 9 盞大的。
    mutating func fit(aspect: Float, thumbnail: Bool) {
        count = thumbnail ? 9 : min(Self.most, max(5, Int((aspect * 6.95).rounded())))
    }

    func x(_ index: Int, aspect: Float) -> Float {
        let margin = min(0.15, aspect * 0.08), span = aspect - margin * 2
        return -span * 0.5 + span * (Float(index) + 0.5) / Float(count)
    }

    /// 收燈的先後：打散的順序，不是由左到右。
    private func order(_ index: Int) -> Float { Float((index * 7 + 3) % count) / Float(count) }

    mutating func update(beat: BeatField, values: [Float], amount: Float, aspect: Float) {
        let dt = beat.dt, quiet = beat.activity <= 0
        presence = approach(presence, quiet ? 0 : 1, dt: dt, attack: 0.25, release: 0.32, snap: 0.004)
        hush = beat.dropHit != nil ? 0 : approach(hush, beat.tension, dt: dt, attack: 0.18, release: 0.28, snap: 0.004)
        // 爆點的整段短片都不放手：前排還沒點好，脫手的燈也看不見。
        let staging = beat.drop.strength > 0
        if let hit = beat.kickHit, beat.dropHit == nil { kick(hit, amount: amount, staging: staging, aspect: aspect) }

        let steps = max(1, Int((dt / 0.0085).rounded(.up))), step = dt / Float(steps)
        var settled = presence == 0 && hush == 0, total: Float = 0, index = 0
        while index < count {
            let level = BeatField.resample(values, index, of: count) * (quiet ? 0 : 1)
            let gather = smooth((hush * 1.18 - order(index) * 0.72) / 0.42)
            let target = level * 0.43 * (1 - gather)
            var s = slots[index]
            var n = 0
            // 重心低的熱氣球：上去得快、頂端晃一下才停。
            let damping: Float = quiet ? 14 : 8.2
            let left = index > 0 ? slots[index - 1].height : s.height, right = index < count - 1 ? slots[index + 1].height : s.height
            let lean = presence * (0.05 * beat.wave(1.1, Double(index) * 1.7) + 0.16 * (right - left))
            while n < steps {
                s.velocity += ((target - s.height) * (30 + 58 * s.born) - s.velocity * damping) * step
                s.height += s.velocity * step
                s.rolling += ((lean - s.roll) * 30 - s.rolling * (quiet ? 9 : 3.4)) * step
                s.roll += s.rolling * step
                n += 1
            }
            if abs(target - s.height) < 5e-4, abs(s.velocity) < 5e-3, quiet { s.height = target; s.velocity = 0 }
            if quiet, abs(s.roll) < 1e-3, abs(s.rolling) < 1e-2 { s.roll = 0; s.rolling = 0 }
            let wanted = (Self.calmFire + presence * (0.62 * level - 0.18)) * (1 - gather) + 0.115 * gather
            s.fire = beat.dropHit != nil ? max(s.fire, 1.1) : approach(s.fire, wanted, dt: dt, attack: 0.05, release: 0.16)
            s.born = min(1, s.born + dt / 0.55)
            slots[index] = s
            settled = settled && s.height == 0 && s.velocity == 0 && s.roll == 0 && s.rolling == 0 && s.fire == Self.calmFire && s.born == 1
            total += s.fire * s.born
            index += 1
        }
        glow = total / Float(max(1, count))
        index = 0
        while index < escapes.count {
            if escapes[index].alive {
                escapes[index].age += dt
                // 爆點之前放走的在 0.6 秒內融進燈海，不能在短片結束時又冒出來。
                if escapes[index].age >= Self.flight || (staging && beat.drop.age > 0.6) { escapes[index] = Escape() }
                settled = settled && !escapes[index].alive
            }
            index += 1
        }
        isSettled = settled
    }

    private mutating func kick(_ hit: BeatPulse, amount: Float, staging: Bool, aspect: Float) {
        let push = hit.strength * hit.strength * amount
        var index = 0
        while index < count {
            // 相鄰的燈推力略有不同，整排才不像一塊板子。
            slots[index].velocity += push * (0.56 + 0.20 * Float((index * 3) % 5) / 4) * (1 - hush)
            slots[index].rolling += push * 0.7 * (index % 2 == 0 ? 1 : -1) * (0.4 + hit.seed)
            index += 1
        }
        guard hit.strength > 0.55, !staging, hush < 0.4 else { return }
        // 種子是黃金比例序列：左右輪流、不會連續在同一處；還沒升好的那盞換隔壁。
        var pick = min(count - 1, Int(hit.seed * Float(count))), tries = 0
        while slots[pick].born < 1, tries < count { pick = (pick + 5) % count; tries += 1 }
        guard slots[pick].born >= 1 else { return }
        var free = 0
        while free < escapes.count, escapes[free].alive { free += 1 }
        guard free < escapes.count else { return }
        let s = slots[pick]
        escapes[free] = Escape(age: 0, alive: true, from: SIMD2(x(pick, aspect: aspect), Self.ground - s.height), size: Self.tall * scale(pick),
                               turn: Self.pose(pick), fire: max(0.85, s.fire), glyph: s.glyph, tint: s.tint, side: hit.seed - 0.5)
        nextGlyph = (nextGlyph + 7).truncatingRemainder(dividingBy: 12)
        slots[pick].born = 0
        slots[pick].height = 0
        slots[pick].velocity = 0.15
        slots[pick].glyph = nextGlyph
    }

    private func smooth(_ x: Float) -> Float { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }
    private func scale(_ index: Int) -> Float { 0.95 + 0.10 * Float((index * 5) % 7) / 6 }
    /// 平常面向鏡頭的角度：大致正面，左右略有不同。
    private static func pose(_ index: Int) -> Float { 0.34 * (Float((index * 4) % 9) / 8 - 0.5) }

    /// 算出這一幀每盞燈的位置。`lift` 是鏡頭升起的量；爆點期間舊的一排飛走、新的一排依序點亮。
    mutating func arrange(beat: BeatField, aspect: Float, lift: Float, vanish: Float, thumbnail: Bool) {
        let size = min(Self.tall * (thumbnail ? 1.9 : 1), (aspect / Float(count)) * 1.55)
        let age = beat.drop.strength > 0 ? beat.drop.age : -1, flare = beat.kick * (1 - 0.7 * hush)
        var index = 0
        while index < escapes.count {
            let e = escapes[index], t = e.age / Self.flight
            var light = LanternLight()
            if e.alive {
                let rise = 1 - (1 - t) * (1 - t), far = 1 / (1 + 6.5 * t * t + 1.2 * t)
                let end = SIMD2(vanish * 0.6 + e.from.x * 0.25 + e.side * 0.5, Float(0.10) + 0.10 * abs(e.side))
                let drift = min(1, t * t * 1.1)
                light.place = SIMD4(e.from.x + (end.x - e.from.x) * drift + 0.02 * beat.wave(1.7, Double(index)) * t,
                                    e.from.y + (end.y - e.from.y) * rise + lift * 0.9,
                                    e.size * far, 0.16 * e.side * (1 - t) + 0.05 * beat.wave(1.3, Double(index) * 2))
                light.look = SIMD4(e.turn + e.side * 1.6 * t, e.fire * (1.25 - 0.35 * t), e.glyph, e.tint)
                light.air = SIMD4(min(1, (1 - t) / 0.30) * (age >= 0 ? max(0, 1 - age / 0.6) : 1), 0, 0.42 * t, 0.16 + 0.2 * rise)
            }
            lights[index] = light
            index += 1
        }
        index = 0
        while index < Self.most {
            var light = LanternLight()
            if index < count {
                let s = slots[index], born = smooth(s.born)
                var y = Self.ground - s.height - 0.032 * flare + (1 - born) * 0.07 + lift * 1.25
                var fire = s.fire * (0.10 + 0.90 * smooth(s.born * 1.6 - 0.35)) + 0.62 * flare * (0.6 + 0.4 * s.fire)
                fire += presence * 0.045 * (beat.wave(9.1, Double(index) * 2.3) + 0.6 * beat.wave(14.7, Double(index) * 1.1)) * min(1, s.fire * 2)
                // 新的一盞先是攤著的紙袋，熱氣灌進去才撐開。
                var alpha = min(1, 0.3 + s.born * 25), stretch = 0.55 + 0.45 * smooth(s.born * 2.6)
                if age >= 0 {
                    let delay = 0.05 * Float((index * 5) % count) / Float(count)
                    if age < 0.95 {
                        // 離手：先一頂，再越來越快地衝出畫面。
                        let t = max(0, age - delay)
                        y -= 0.10 * smooth(age / 0.12) + 3.1 * t * t * (0.85 + 0.3 * Float((index * 3) % 7) / 6) + lift * 1.25
                        stretch = 1 + 0.5 * age
                        fire = max(fire, 1.2 - 0.4 * age)
                    } else {
                        let lit = age - (1.80 + 0.44 * Float(index) / Float(max(1, count - 1)))
                        let settle = 1 - smooth((age - 2.2) / 0.2)
                        fire = 0.05 + (fire - 0.05) * smooth(lit / 0.10) * (1 + 0.75 * settle * exp(-max(0, lit) / 0.10))
                    }
                }
                if thumbnail { alpha = 1 }
                let turn = Self.pose(index) + 0.20 * beat.wave(0.31, Double(index) * 2.1) + 0.10 * beat.wave(0.83, Double(index) * 0.9)
                light.place = SIMD4(x(index, aspect: aspect) + s.roll * 0.10 * size, y, size * scale(index) * stretch, s.roll * 0.8)
                light.look = SIMD4(turn, max(0.02, fire), s.glyph, s.tint)
                light.air = SIMD4(alpha, 0, 0, 0.13 + 0.42 * min(1, max(0, Self.ground - y)))
            }
            lights[escapes.count + index] = light
            index += 1
        }
    }
}
