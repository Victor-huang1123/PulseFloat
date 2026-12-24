import Foundation
import PulseFloatCore
import simd

/// 把儀表的每個零件畫成記號：讀數、拍點環、左右表頭、刻度、角框、準線與爆點前的鎖定環。
@MainActor
struct HUDPanel {
    let ink: HUDInk
    let layout: HUDLayout
    let tones: HUDTones
    let beat: BeatField
    let meters: HUDMeters
    let spectrum: HUDSpectrum
    let motion: HUDMotion
    let touch: HUDTouch
    let sparks: [HUDSpark]
    let eye: SIMD2<Float>
    let amount: Float

    private func tone(_ x: Float) -> SIMD3<Float> { tones.color(at: x) }

    func draw() {
        guard !layout.isCompact else { return }
        drawCorners()
        drawReadouts()
        drawRing()
        drawMeters()
        drawScale()
        drawSparks()
        if motion.tense > 0 { drawGauge() }
        if motion.isFilming { drawBurst() }
        if touch.presence > 0 { drawCrosshair() }
        if let lock = touch.lock { drawLock(lock) }
    }

    // MARK: - 外框與讀數

    /// 四個角跟著玻璃的圓角走；小鼓把它們往內彈開，大鼓點亮。
    private func drawCorners() {
        let snap = meters.clack.value, inset = 6.5 + max(-3, snap), radius: Float = 11, arm = 11 + 5 * beat.level
        let light = min(1, 0.35 * meters.flare + abs(snap) * 0.28), color = SIMD4(simd_mix(tone(0.5), tones.text, SIMD3(repeating: 0.25 + 0.5 * light)), 0.62 + 0.38 * light)
        let corners: [(HUDMotion.Part, Float, Float)] = [(.topLeft, 1, 1), (.topRight, -1, 1), (.bottomRight, -1, -1), (.bottomLeft, 1, -1)]
        for (part, dx, dy) in corners {
            ink.part = part
            let x = dx > 0 ? inset : layout.size.x - inset, y = dy > 0 ? inset : layout.size.y - inset
            let start: Float = dx > 0 ? (dy > 0 ? .pi : .pi / 2) : (dy > 0 ? 1.5 * .pi : 0)
            ink.arc(SIMD2(x + dx * radius, y + dy * radius), radius: radius, width: 1.7, start: start, sweep: .pi / 2, color: color, glow: 1.3 * light)
            ink.line(SIMD2(x + dx * radius, y), SIMD2(x + dx * (radius + arm * (dy > 0 ? 1 : 0.45)), y), width: 1.7, endWidth: 0.9, color: color, glow: 1.3 * light)
            ink.line(SIMD2(x, y + dy * radius), SIMD2(x, y + dy * (radius + arm * 0.6)), width: 1.7, endWidth: 0.9, color: color, glow: 1.3 * light)
        }
    }

    private func drawReadouts() {
        let size: Float = 18, y: Float = 33, bright = SIMD4(tones.text, 0.98), dim = SIMD4(tones.text, 0.66)
        ink.part = .loudness
        // 數字靠右對齊在固定的位置，小數點不會跟著位數跑。
        let edge: Float = 20 + 5 * 10.9
        ink.text(meters.decibels, SIMD2(edge, y), size: size, color: bright, align: .right, glow: 0.25)
        ink.text("dB", SIMD2(edge + 3.5, y), size: 9.5, color: dim)
        ink.part = .pitch
        let right = layout.ring.center.x - layout.ring.radius - 11
        ink.text(meters.unit, SIMD2(right - 17, y), size: 9.5, color: dim)
        ink.text(meters.hertz, SIMD2(right - 20.5, y), size: size, color: bright, align: .right, glow: 0.25)
    }

    /// 拍點環：大鼓打下時一顆彗星繞一圈，中間是由鼓點推算出的速度。
    private func drawRing() {
        ink.part = .ring
        let (center, home) = layout.ring, flare = meters.flare, radius = home + 1.3 * flare, low = tone(0.05), top = -Float.pi / 2
        ink.arc(center, radius: radius, width: 1.5 + 0.8 * flare, color: SIMD4(simd_mix(tone(0.5), tones.text, SIMD3(repeating: 0.4 * flare)), 0.36 + 0.4 * flare), glow: 1.2 * flare)
        var i = 0
        while i < 16 {
            let angle = Float(i) / 16 * 2 * .pi + top, way = SIMD2(cos(angle), sin(angle)), isBeat = i % 4 == 0
            // 彗星掃過的刻度留著餘光。
            let passed = meters.orbit < 1 ? max(0, 1 - abs(Self.eased(meters.orbit) - Float(i) / 16) * 5) : 0
            ink.line(center + way * (radius - 2.6), center + way * (radius - (isBeat ? 5.4 : 3.9)), width: isBeat ? 1.2 : 0.8,
                     color: SIMD4(tones.text, 0.35 + 0.65 * passed), glow: passed)
            i += 1
        }
        if meters.orbit < 1 {
            let along = Self.eased(meters.orbit), fade = min(1, (1 - meters.orbit) * 3) * (0.35 + 0.65 * meters.force), sweep = min(along, 0.55) * 2 * .pi
            let head = top + along * 2 * .pi, bright = SIMD4(simd_mix(low, tones.text, SIMD3(repeating: 0.45)), fade)
            ink.arc(center, radius: radius, width: 2.6, start: head - max(0.02, sweep), sweep: max(0.02, sweep), color: bright, tail: 0, glow: 1.6)
            ink.light(center + SIMD2(cos(head), sin(head)) * radius, radius: 5, color: bright, glow: 1.6)
            // 打下的那一刻往外推出一圈。
            let out = meters.orbit / 0.6
            if out < 1 { ink.arc(center, radius: home + 1 + 8 * out, width: 1.6 * (1 - out) + 0.3, color: SIMD4(low, (1 - out) * (1 - out) * meters.force), glow: 0.8) }
        }
        if let tempo = meters.beatsPerMinute {
            ink.text("\(tempo)", SIMD2(center.x, center.y + 3.3), size: 9, bold: true, color: SIMD4(tones.text, 0.95), align: .center)
        } else {
            ink.arc(center, radius: 1.6 + 1.5 * flare, width: 1.6 + 1.5 * flare, color: SIMD4(low, 0.85), glow: 1.5 * flare)
        }
    }

    private static func eased(_ t: Float) -> Float { 1 - (1 - t) * (1 - t) }

    /// 左右聲道的表頭。
    private func drawMeters() {
        let top: Float = 50, height = layout.size.y - 26 - top, width: Float = 4.2
        guard height > 12 else { return }
        var index = 0
        while index < 2 {
            ink.part = index == 0 ? .left : .right
            let x = index == 0 ? 15 : layout.size.x - 15 - width, out: Float = index == 0 ? -1 : 1
            // 張力把指示推進紅區。
            let push = HUDMotion.smooth(motion.tense) * (0.92 + 0.05 * sin(motion.turn * 7))
            ink.meter(SIMD2(x, top), SIMD2(width, height), level: max(meters.level[index], push), hold: meters.hold[index], alarm: motion.tense)
            // 每 12 dB 一格。
            var i = 0
            while i <= 4 {
                let y = top + height * Float(i) / 4, at = out < 0 ? x - 2 : x + width + 2
                ink.line(SIMD2(at, y), SIMD2(at + out * (i == 0 ? 3.4 : 2.2), y), width: 0.8, color: SIMD4(tones.text, 0.5))
                i += 1
            }
            index += 1
        }
    }

    // MARK: - 刻度

    /// 沿著弧形基線的對數刻度；每一格跟著那個頻率現在的強度變長變亮。
    private func drawScale() {
        ink.part = .scale
        let snap = abs(meters.clack.value), unit = min(1.2, layout.depth)
        var decade: Float = 10
        while decade <= 10_000 {
            var step: Float = 1
            while step < 10 {
                let hertz = decade * step
                step += 1
                guard hertz >= 30, hertz <= 16_000 else { continue }
                let x = HUDLayout.position(hertz), value = spectrum.level(at: x), foot = layout.place(x, 0, eye: eye)
                let long = 3.2 + 2.6 * value + (step == 2 ? 1.6 : 0) + min(2.5, snap * 1.1)
                ink.line(SIMD2(foot.x, foot.y + 3), SIMD2(foot.x, foot.y + 3 + long * unit), width: 0.9,
                         color: SIMD4(simd_mix(tones.text, tone(x), SIMD3(repeating: 0.5)), 0.40 + 0.45 * value + min(0.2, 0.15 * snap)), glow: 0.5 * value * value)
            }
            decade *= 10
        }
        for mark in HUDLayout.marks where !mark.isMinor || layout.showsMinorMarks {
            let x = HUDLayout.position(mark.hertz), foot = layout.place(x, 0, eye: eye), color = SIMD4(tones.text, mark.isMinor ? 0.62 : 0.92)
            ink.line(SIMD2(foot.x, foot.y + 2), SIMD2(foot.x, foot.y + 10 * unit), width: 1.3, color: SIMD4(tone(x), 0.95), glow: 0.4)
            ink.text(mark.label, SIMD2(min(foot.x, layout.size.x - 50), foot.y + 19.5), size: 8.8, bold: !mark.isMinor, color: color, align: .center)
        }
        // 基線：跟著弧度的一條細線。
        var last = layout.place(0, 0, eye: eye), i = 1
        while i <= 12 {
            let next = layout.place(Float(i) / 12, 0, eye: eye)
            ink.line(last + SIMD2(0, 2), next + SIMD2(0, 2), width: 1, color: SIMD4(tone(Float(i) / 12), 0.7), glow: 0.3)
            last = next
            i += 1
        }
    }

    /// hi-hat：刻度上迸出的火花。
    private func drawSparks() {
        ink.part = .scale
        for spark in sparks {
            let foot = layout.place(spark.x, 0, eye: eye), fade = 1 - spark.age / spark.life, at = foot + SIMD2(spark.drift * spark.age, 2 - spark.height)
            let tail = at + SIMD2(-spark.drift * 0.07, max(-9, min(9, spark.speed * 0.07)))
            ink.line(tail, at, width: 0.4, endWidth: 1.5 * (0.5 + 0.5 * fade), color: SIMD4(simd_mix(tone(spark.x), SIMD3(repeating: 1), SIMD3(repeating: 0.55)), min(1, fade * 1.8)), tail: 0, glow: 2.2 * fade)
        }
    }

    // MARK: - 爆點

    /// 張力計：環往中央合攏，指針一路爬進紅區。
    private func drawGauge() {
        ink.part = .lock
        let k = HUDMotion.smooth(motion.tense), shown = min(1, motion.tense * 2.4), center = SIMD2(layout.center.x, motion.lineHeight(layout)), unit = layout.depth
        let radius = (30 + 26 * k) * unit, start: Float = 0.75 * .pi, sweep: Float = 1.5 * .pi, red = tones.alarm
        ink.light(center, radius: radius + 16 * unit, color: SIMD4(tones.deep, 0.5 * shown))
        ink.arc(center, radius: radius, width: 1.2, start: start, sweep: sweep * 0.78, color: SIMD4(tone(0.5), 0.55 * shown))
        ink.arc(center, radius: radius, width: 2.6, start: start + sweep * 0.80, sweep: sweep * 0.20, color: SIMD4(red, shown), glow: 1.4 * max(0, k - 0.5))
        ink.arc(center, radius: radius, width: 2.6, start: start, sweep: sweep * min(0.78, k * 0.97), color: SIMD4(tone(0.3), shown), tail: 0.2, glow: 0.7)
        var i = 0
        while i <= 20 {
            let t = Float(i) / 20, angle = start + sweep * t, way = SIMD2(cos(angle), sin(angle)), lit = t <= k * 0.97
            ink.line(center + way * (radius - 3.5 * unit), center + way * (radius - (i % 5 == 0 ? 9 : 6) * unit), width: i % 5 == 0 ? 1.3 : 0.8,
                     color: SIMD4(t > 0.79 ? red : tones.text, (lit ? 0.95 : 0.4) * shown), glow: lit ? 0.5 : 0)
            i += 1
        }
        let shake = k * k * 0.035 * sin(motion.turn * 11), angle = start + sweep * (k * 0.97 + shake), way = SIMD2(cos(angle), sin(angle))
        let hot = simd_mix(tones.text, red, SIMD3(repeating: HUDMotion.smooth((k - 0.7) / 0.2)))
        ink.line(center - way * 7 * unit, center + way * (radius - 5 * unit), width: 2.6, endWidth: 1, color: SIMD4(hot, shown), glow: 0.6 + 1.2 * k)
        ink.arc(center, radius: 2.4 * unit, width: 2.4 * unit, color: SIMD4(hot, shown), glow: 0.8)
        // 三圈鎖定環由視窗外合攏，越靠近越亮。
        i = 0
        while i < 3 {
            let far = 1 - HUDMotion.smooth(k * 1.25 - Float(i) * 0.12), ring = radius + (9 + 9 * Float(i)) * unit + 150 * unit * far, way: Float = i % 2 == 0 ? 1 : -1
            var s = 0
            while s < 3 {
                ink.arc(center, radius: ring, width: 1.7 - 0.3 * Float(i), start: way * (motion.turn * 1.0 + Float(i)) + Float(s) * 2 * .pi / 3, sweep: 1.35,
                        color: SIMD4(tone(0.2 + 0.35 * Float(i)), shown * (0.25 + 0.65 * (1 - far))), tail: way > 0 ? 0.15 : 1, glow: 0.9 * k)
                s += 1
            }
            i += 1
        }
    }

    /// 炸開的那一瞬：橫貫畫面的光與一圈衝擊波。
    private func drawBurst() {
        ink.part = .overlay
        let age = motion.age, unit = layout.depth, center = SIMD2(layout.center.x, motion.lineHeight(layout)), flash = motion.flash
        if flash > 0.02 {
            let reach = layout.size.x * 0.5, color = SIMD4(simd_mix(tone(0.5), SIMD3(repeating: 1), SIMD3(repeating: 0.6)), min(1, flash))
            ink.line(center - SIMD2(reach, 0), center, width: 0.5, endWidth: 5 * flash * unit, color: color, tail: 0, glow: 2.5 * flash)
            ink.line(center + SIMD2(reach, 0), center, width: 0.5, endWidth: 5 * flash * unit, color: color, tail: 0, glow: 2.5 * flash)
            ink.light(center, radius: 13 * unit, color: SIMD4(color.x, color.y, color.z, min(1, flash * flash)), glow: 2 * flash)
        }
        var i = 0
        while i < 3 {
            let t = age + 0.03 - Float(i) * 0.035, fade = motion.power * exp(-max(0, t) / 0.13)
            if t > 0, fade > 0.03 {
                ink.arc(center, radius: (54 + 760 * t) * unit, width: (4.5 - Float(i)) * unit * min(1, fade + 0.3), color: SIMD4(tone(0.15 + 0.35 * Float(i)), min(1, fade * 1.2)), glow: 1.6 * fade)
            }
            i += 1
        }
    }

    // MARK: - 準線

    private func drawCrosshair() {
        ink.part = .overlay
        let shown = touch.presence * (motion.isActive ? 0.35 : 1), x = touch.x, value = spectrum.level(at: x) + HUDWave.lift(beat, x: x, amount: amount, value: spectrum.level(at: x))
        let foot = layout.place(x, 0, eye: eye), point = layout.place(x, value, eye: eye), hue = tone(x), text = tones.text
        ink.line(SIMD2(point.x, 14), SIMD2(point.x, point.y - 6), width: 0.8, color: SIMD4(text, 0.42 * shown), tail: 0)
        ink.line(SIMD2(point.x, point.y + 6), SIMD2(foot.x, foot.y + 2), width: 1, color: SIMD4(text, 0.75 * shown), glow: 0.3)
        ink.line(point - SIMD2(26, 0), point - SIMD2(6, 0), width: 0.9, color: SIMD4(text, 0.75 * shown), tail: 0)
        ink.line(point + SIMD2(26, 0), point + SIMD2(6, 0), width: 0.9, color: SIMD4(text, 0.75 * shown), tail: 0)
        ink.arc(point, radius: 5, width: 1.4, color: SIMD4(simd_mix(hue, text, SIMD3(repeating: 0.6)), shown), glow: 0.9)
        ink.arc(point, radius: 1.1, width: 2.2, color: SIMD4(text, shown), glow: 1.4)
        // 刻度上的指標。
        ink.line(SIMD2(foot.x, foot.y + 3), SIMD2(foot.x, foot.y + 11), width: 2.2, endWidth: 3.4, color: SIMD4(text, shown), glow: 0.8)
        let (hertz, unit) = HUDMeters.frequency(at: x)
        tag("\(hertz) \(unit)", touch.decibels + " dB", near: point, shown: shown)
    }

    /// 燻黑玻璃的小標籤：左邊頻率、右邊響度，寬度固定，數字變動時不會抖。
    private func tag(_ first: String, _ second: String?, near point: SIMD2<Float>, below: Bool = false, shown: Float) {
        let letter: Float = 5.95, width: Float = second == nil ? letter * 8 + 11 : letter * 16 + 14, height: Float = 14.5
        let x = min(layout.size.x - width - 10, max(10, point.x - width / 2)), room = point.y - 9 - height
        let y = room > 40 && !below ? room : min(layout.base - height - 4, point.y + 10)
        ink.rect(SIMD2(x, y), SIMD2(width, height), radius: 4, color: SIMD4(tones.deep * 0.8, 0.88 * shown))
        ink.rect(SIMD2(x, y), SIMD2(width, height), radius: 4, stroke: 0.8, color: SIMD4(tone(0.5), 0.75 * shown))
        let line = y + height - 4.2
        if let second {
            ink.text(first, SIMD2(x + 5.5 + letter * 8, line), size: 9.6, color: SIMD4(tones.text, shown), align: .right)
            ink.text(second, SIMD2(x + width - 5.5, line), size: 9.6, bold: true, color: SIMD4(simd_mix(tone(0.3), tones.text, SIMD3(repeating: 0.55)), shown), align: .right)
        } else {
            ink.text(first, SIMD2(x + width / 2, line), size: 9.6, bold: true, color: SIMD4(tones.text, shown), align: .center)
        }
    }

    private func drawLock(_ lock: HUDTouch.Lock) {
        ink.part = .overlay
        let value = spectrum.level(at: lock.x) + HUDWave.lift(beat, x: lock.x, amount: amount, value: spectrum.level(at: lock.x)), goal = layout.place(lock.x, value, eye: eye), reach = lock.reach
        let at = simd_mix(lock.from, goal, SIMD2(repeating: reach)), half = 9 + 24 * max(0, 1 - reach), spin = (1 - reach) * Float.pi / 2, shown = lock.shown * (motion.isActive ? 0.35 : 1)
        let settled = min(1, max(0, (lock.age - HUDTouch.Lock.flight) / 0.12)), hit = exp(-max(0, lock.age - HUDTouch.Lock.flight * 0.6) / 0.14) * min(1, lock.age / 0.1)
        let ink4 = SIMD4(simd_mix(tone(lock.x), tones.text, SIMD3(repeating: 0.7)), shown), (c, s) = (cos(spin), sin(spin))
        func turned(_ p: SIMD2<Float>) -> SIMD2<Float> { at + SIMD2(c * p.x - s * p.y, s * p.x + c * p.y) }
        for corner in [SIMD2<Float>(-1, -1), SIMD2(1, -1), SIMD2(1, 1), SIMD2(-1, 1)] {
            let p = corner * half
            ink.line(turned(p), turned(p - SIMD2(corner.x * 6, 0)), width: 1.8, color: ink4, glow: 0.8 + 1.6 * hit)
            ink.line(turned(p), turned(p - SIMD2(0, corner.y * 6)), width: 1.8, color: ink4, glow: 0.8 + 1.6 * hit)
        }
        ink.arc(at, radius: 1.2, width: 2.4, color: ink4, glow: 1.5)
        guard settled > 0 else { return }
        // 鎖住的頻率一路連到刻度上。
        let foot = layout.place(lock.x, 0, eye: eye)
        if goal.y + half < foot.y { ink.line(SIMD2(goal.x, goal.y + half), SIMD2(foot.x, foot.y + 2), width: 1, color: SIMD4(tones.text, 0.6 * shown * settled)) }
        let (hertz, unit) = HUDMeters.frequency(at: lock.x)
        // 準線還在旁邊時各自讓開：準線的標籤在上面，鎖定的在下面。
        let beside = touch.presence > 0 && abs(touch.position.x - goal.x) < 95
        tag("\(hertz) \(unit)", nil, near: beside ? SIMD2(goal.x, goal.y + 5) : SIMD2(goal.x, goal.y - 4), below: beside, shown: shown * settled)
    }
}

/// 刻度上迸出的一點火花。
struct HUDSpark { var x: Float, speed: Float, drift: Float, life: Float, height: Float = 0, age: Float = 0 }

/// 和 shader 的 `hud_wave` 相同的抬升，讓準線的點貼在線上。
enum HUDWave {
    static func lift(_ beat: BeatField, x: Float, amount: Float, value: Float) -> Float {
        var sum: Float = 0, i = 0
        while i < beat.kicks.slots.count {
            let k = beat.kicks.slots[i]
            i += 1
            guard k.strength > 0 else { continue }
            let d = ((x + 0.02) * 330 - 16 - k.age * 620) / (26 + 26 * k.age)
            sum += k.strength * exp(-k.age * 2.4) * exp(-d * d) * (1 - 0.7 * d * d)
        }
        return sum * (0.4 + 0.6 * amount) * (0.10 + 0.13 * min(value * 3, 1))
    }
}
