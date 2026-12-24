import Foundation
import PulseFloatCore
import simd

/// 龍的動態：平常的游動姿勢、張力時的盤繞、爆點的航線，以及毛髮、下顎、背鰭的彈簧。
struct DragonMotion {
    static let spineCount = 52
    static let headSize: Float = 0.74
    /// 身體的末端到頭部原點的距離。
    private static let neck: Float = 0.33

    private(set) var spine = DragonSpine()
    private(set) var levels = [Float](repeating: 0, count: DragonMotion.spineCount)
    /// 音樂進行中為 1，靜止時為 0；所有時間驅動的擺動都乘上它，靜止姿勢因此固定。
    private(set) var swing: Float = 0
    /// 盤起來的程度（跟著張力）。
    private(set) var coil: Float = 0
    private(set) var headPlace = SIMD3<Float>.zero
    private(set) var headAxes = simd_float3x3(1)
    private(set) var pearl = SIMD4<Float>(0, 0, 0, 0.1)
    private(set) var pearlPower: Float = 0
    private(set) var jaw: Float = 0
    private(set) var roar: Float = 0
    private(set) var wind = SIMD3<Float>.zero
    private(set) var whip: Float = 0
    private(set) var stride: Float = 0
    /// 咬住龍珠的位置。
    private(set) var bite = SIMD3<Float>.zero
    /// 有人碰的時候才存在。
    private(set) var touch: DragonTouch?

    private var coilFrom: Float = 0
    private var squeeze = SIMD2<Float>(0, 0)
    private var nod = SIMD2<Float>(0, 0)
    private var whipSpring = SIMD2<Float>(0, 0)
    private var controls: [SIMD3<Float>] = []
    private var before: SIMD3<Float>?

    var isSettled: Bool {
        touch == nil && swing == 0 && coil == 0 && squeeze == .zero && nod == .zero && whipSpring == .zero && wind == .zero && levels.allSatisfy { $0 == 0 }
    }

    init() {
        controls.reserveCapacity(48)
        pose(beat: BeatField(), amount: 1)
    }

    // MARK: - 每幀

    mutating func update(frame: SpectrumFrame, beat: BeatField, amount: Float, pointer: PointerField = PointerField()) {
        // 靜音後活動量與張力會留一點尾巴，低於門檻就當成沒有。
        let dt = beat.dt, playing = beat.activity > 0.02, tension = beat.tension > 0.004 ? beat.tension : 0
        swing = approach(swing, playing ? 1 : 0, dt: dt, attack: 0.5, release: 0.42, snap: 4e-3)
        if beat.dropHit != nil { coilFrom = coil }
        coil = beat.drop.strength > 0 ? 0 : approach(coil, tension, dt: dt, attack: 0.16, release: 0.30, snap: 4e-3)
        var i = 0
        while i < Self.spineCount {
            let value = BeatField.resample(frame.values, i, of: Self.spineCount)
            levels[i] = approach(levels[i], value > 0.01 ? value : 0, dt: dt, attack: 0.022, release: 0.15, snap: 4e-3)
            i += 1
        }
        let kick = beat.kickNow * beat.kickNow
        squeeze.y += kick * 14
        nod.y += beat.kickNow * 10
        whipSpring.y += beat.snapNow * 16
        Self.spring(&squeeze, stiffness: 150, damping: 13, dt: dt)
        Self.spring(&nod, stiffness: 190, damping: 15, dt: dt)
        Self.spring(&whipSpring, stiffness: 420, damping: 15, dt: dt)
        whip = whipSpring.x * amount
        if touch == nil, !pointer.isIdle { touch = DragonTouch() }
        touch?.sense(pointer, dt: dt, camera: Self.camera(beat, swing: swing), isBusy: beat.drop.strength > 0, coil: coil)
        pose(beat: beat, amount: amount)
        drag(beat, dt: dt)
        if touch?.isOver == true { touch = nil }
    }

    /// 半隱式彈簧，切成小步，dt = 0.05 時也穩定；夠小就歸零。
    static func spring(_ state: inout SIMD2<Float>, stiffness: Float, damping: Float, dt: Float) {
        guard state != .zero else { return }
        var rest = dt
        while rest > 1e-6 {
            let h = min(rest, 1.0 / 120)
            state.y += (-stiffness * state.x - damping * state.y) * h
            state.x += state.y * h
            rest -= h
        }
        if abs(state.x) < 1.5e-3 && abs(state.y) < 2.5e-2 { state = .zero }
    }

    /// 鏡頭隨著音樂的平移。
    static func camera(_ beat: BeatField, swing: Float) -> SIMD2<Float> { SIMD2(swing * 0.05 * beat.wave(0.31), swing * 0.02 * beat.wave(0.23, 1)) }

    /// 頭走得多快，毛髮就被風拉得多直。
    private mutating func drag(_ beat: BeatField, dt: Float) {
        let velocity = dt > 1e-5 ? (headPlace - (before ?? headPlace)) / dt : .zero
        before = headPlace
        var target = -velocity * 0.14
        let speed = simd_length(target)
        if speed > 1 { target *= (1 + 0.25 * min(3, speed - 1)) / speed }
        if swing == 0, touch == nil { target = .zero }
        let k = 1 - exp(-dt / 0.09)
        wind += (target - wind) * k
        if simd_length_squared(wind) < 4e-6 && swing < 0.02 { wind = .zero }
    }

    // MARK: - 姿勢

    /// 游動的 S 形：尾在左、頭在右；最後一點由頭的位置決定。
    private static let swim: [SIMD3<Float>] = [
        SIMD3(-2.36, 0.56, -0.20), SIMD3(-2.32, 0.14, -0.10), SIMD3(-2.02, -0.20, 0.05), SIMD3(-1.62, -0.04, 0.12), SIMD3(-1.30, 0.28, 0.05),
        SIMD3(-0.90, 0.30, -0.05), SIMD3(-0.58, -0.04, 0), SIMD3(-0.32, -0.40, 0.12), SIMD3(0.10, -0.42, 0.10), SIMD3(0.34, -0.06, -0.10),
        SIMD3(0.46, 0.30, -0.22)
    ]
    private static let coiled: [SIMD3<Float>] = [
        SIMD3(-1.75, -0.62, -0.60), SIMD3(-1.35, -0.34, -0.45), SIMD3(-0.95, -0.46, -0.05), SIMD3(-0.40, -0.66, 0.15), SIMD3(0.30, -0.68, 0.10),
        SIMD3(0.88, -0.48, -0.15), SIMD3(0.98, -0.16, -0.50), SIMD3(0.55, 0.10, -0.85), SIMD3(-0.15, 0.14, -0.95), SIMD3(-0.50, 0.02, -0.80),
        SIMD3(-0.30, -0.06, -0.50)
    ]

    private struct Stance { var place, forward: SIMD3<Float> }

    private func stance(beat: BeatField, coil: Float, amount: Float) -> Stance {
        let bob = swing * 0.030 * beat.wave(1.7, 0.4), lower = (1 - swing) * 0.05
        let swimming = Stance(place: SIMD3(1.24 + 0.05 * nod.x * amount + swing * 0.02 * beat.wave(0.9), 0.10 + bob - lower + 0.05 * squeeze.x * amount, 0.30),
                              forward: SIMD3(0.86, -0.10 - lower * 1.6 + swing * 0.04 * beat.wave(1.7, -0.5) - 0.16 * nod.x * amount, 0.50 + swing * 0.05 * beat.wave(0.6)))
        let waiting = Stance(place: SIMD3(0, -0.06 + swing * 0.012 * beat.wave(2.3), 0.35), forward: SIMD3(0.03 * beat.wave(1.1), -0.10, 1))
        let k = simd_smoothstep(0, 1, coil)
        return Stance(place: simd_mix(swimming.place, waiting.place, SIMD3(repeating: k)),
                      forward: simd_normalize(simd_mix(simd_normalize(swimming.forward), simd_normalize(waiting.forward), SIMD3(repeating: k))))
    }

    /// 加入一整個姿勢的控制點（尾到頭）。
    private mutating func append(_ stance: Stance, beat: BeatField, coil: Float, amount: Float) {
        let k = simd_smoothstep(0, 1, coil), tight = 1 + 0.17 * squeeze.x * amount
        var i = 0
        while i < Self.swim.count {
            var p = Self.swim[i]
            let phase = Double(i) * 0.95
            p.y *= tight
            p.y += swing * (0.032 + 0.03 * max(0, 1 - Float(i) / 3)) * beat.wave(1.7, phase)
            p.x += swing * 0.022 * beat.wave(1.7, phase + 1.3) - 0.02 * squeeze.x * amount
            p.z += swing * 0.05 * beat.wave(0.85, phase * 0.7)
            controls.append(simd_mix(p, Self.coiled[i], SIMD3(repeating: k)))
            i += 1
        }
        controls.append(stance.place - stance.forward * 0.52 + SIMD3(0, 0.10 * (1 - k), 0))
        controls.append(stance.place)
    }

    private mutating func pose(beat: BeatField, amount: Float) {
        let drop = beat.drop.strength > 0, t = beat.drop.age
        let home = stance(beat: beat, coil: coil, amount: amount)
        controls.removeAll(keepingCapacity: true)
        // 平常也用航線的最後一點決定尾端的彎度，爆點落地時兩邊的曲線才完全相同。
        let lead = DragonDrop.flight.last?.trail ?? .zero, idle = 0.05 + 0.09 * swing + min(0.20, 0.16 * max(0, nod.x) * amount)
        var head: Float, forward = home.forward
        var up = SIMD3<Float>(0, 1, 0), upright = SIMD3<Float>.zero
        let pearlHome = simd_mix(SIMD3<Float>(2.20, 0.00 + swing * 0.035 * beat.wave(1.1, 2) , 0.42), SIMD3(0.64, -0.22, 1.50), SIMD3(repeating: simd_smoothstep(0, 1, coil)))
        let size: Float = 0.092 * (1 + 0.16 * nod.x * amount + 0.14 * beat.kick * amount)
        let calm = 0.40 + 0.45 * swing + 0.75 * beat.kick * amount
        if drop {
            let from = stance(beat: beat, coil: coilFrom, amount: amount)
            append(from, beat: beat, coil: coilFrom, amount: amount)
            let first = controls.count - 1
            var i = 0
            while i < DragonDrop.flight.count { controls.append(DragonDrop.flight[i].place(t)); i += 1 }
            let entry = controls.count
            append(home, beat: beat, coil: 0, amount: amount)
            i = 0
            while i < DragonDrop.turn.count {
                controls[entry + i] = simd_mix(controls[entry + i], DragonDrop.turn[i], SIMD3(repeating: DragonDrop.turning(t)))
                i += 1
            }
            spine.lay(controls, lead: lead)
            let start = spine.marks[first], rush = spine.marks[first + 1 + DragonDrop.rushMark], bitten = spine.marks[entry + 4] + 0.18, end = spine.length
            head = DragonDrop.head(t, start: start, rush: rush, bite: bitten, end: end)
            var cursor = 0
            let mouth: Float = 0.62 * Self.headSize
            bite = spine.position(bitten + mouth, &cursor)
            if t < DragonDrop.catchTime {
                let along = spine.position(DragonDrop.pearl(t, rush: rush, bite: bitten, mouth: mouth), &cursor)
                pearl = SIMD4(simd_mix(simd_mix(pearlHome, SIMD3(0.64, -0.22, 1.50), SIMD3(repeating: coilFrom)), along, SIMD3(repeating: DragonDrop.step(-0.04, 0.16, t))), 0.092)
                pearlPower = 1.25
            } else {
                let k = DragonDrop.rekindle(t)
                pearl = SIMD4(pearlHome, size * k)
                pearlPower = calm * k
            }
            upright = SIMD3(start, spine.marks[entry + 2], DragonDrop.turning(t))
            jaw = idle + 0.48 * DragonDrop.jaw(t)
            roar = DragonDrop.roar(t)
        } else {
            append(home, beat: beat, coil: coil, amount: amount)
            spine.lay(controls, lead: lead)
            head = spine.length
            bite = pearlHome
            pearl = SIMD4(pearlHome, size)
            pearlPower = calm * (1 - 0.45 * coil)
            jaw = idle
            roar = 0
        }

        let wave = swing * 0.10, phase = beat.angle(1.7), from = drop ? max(0, head - bodyLength(t)) : 0, to = head - Self.neck
        spine.settle(from: from, to: to)
        var cursor = 0
        headPlace = spine.position(head, &cursor)
        // 沒有人碰、也沒有爆點時的頭，龍追滑鼠以它為起點與終點。
        var chase: Float = 0
        if touch != nil {
            touch?.hunt(&spine, home: DragonTouch.Pose(place: headPlace, forward: home.forward, pearl: SIMD3(pearl.x, pearl.y, pearl.z)), dt: beat.dt)
            chase = touch?.weight ?? 0
        }
        spine.turn(from: from, to: to,
                   roll: { s in 0.20 + 0.42 * sin(s * 8.6 + 0.9) + wave * Float(sin(phase + Double(s) * 5)) },
                   shift: { s in Self.ripple(beat, s) * amount },
                   upright: { at, right in
                       let flown = upright.z * simd_smoothstep(upright.x, upright.x + 0.5, at) * (1 - simd_smoothstep(upright.y, upright.y + 0.5, at))
                       return chase > 0 ? max(flown, chase * simd_smoothstep(0.45, -0.35, right)) : flown
                   })

        if let last = spine.stations.last { up = SIMD3(last.up.x, last.up.y, last.up.z) }
        if drop {
            // 由脖子末端指向頭，轉彎再急也接得起來。
            let ahead = spine.position(head + 0.04, &cursor), behind = spine.position(head - Self.neck, &cursor)
            let flying = simd_normalize(ahead - behind + SIMD3(1e-6, 0, 0)), homing = DragonDrop.homing(t), facing = DragonDrop.facing(t)
            // 掉頭往右飛時、咬住龍珠以後，頭保持水平，由脖子帶著起伏。
            let level = SIMD3(flying.x, flying.y * (1 - 0.72 * max(1.4 * (DragonDrop.glance(t) - 0.28), DragonDrop.step(1.16, 1.42, t))), flying.z)
            let track = simd_normalize(simd_mix(level, simd_normalize(SIMD3(0.20, 0.05, 1)), SIMD3(repeating: facing)))
            forward = simd_normalize(simd_mix(track, home.forward, SIMD3(repeating: homing)))
            // 側飛時頭略轉向鏡頭，看得到眼睛。
            forward = simd_normalize(forward + SIMD3(0, 0, DragonDrop.glance(t) * (1 - homing) * (1 - facing)))
            up = simd_mix(up, SIMD3(0.10, 1, 0.05), SIMD3(repeating: max(homing, facing)))
        } else {
            up = SIMD3(0.10, 1, 0.05)
        }
        if let touch, !drop || touch.weight > 0 {
            (headPlace, forward) = touch.head(place: headPlace, forward: forward)
            pearl = touch.pearl(pearl)
            pearlPower = touch.light(pearlPower)
            jaw = touch.jaw(jaw)
            roar = max(roar, touch.roar)
        }
        up = simd_normalize(up - forward * simd_dot(up, forward))
        headAxes = simd_float3x3(forward, up, simd_cross(forward, up))
        stride = swing * 0.12 * beat.wave(1.7, 0.8) + 0.10 * squeeze.x * amount
    }

    /// 身體在軌道上佔的長度：由起始姿勢的長度過渡到游動姿勢的長度，繞圈時略為伸長。
    private func bodyLength(_ t: Float) -> Float {
        guard spine.marks.count > 26 else { return spine.length }
        let first = Self.swim.count + 1, entry = first + 1 + DragonDrop.flight.count
        let start = spine.marks[first], end = spine.length - spine.marks[entry]
        let stretch = 1 + 0.30 * DragonDrop.step(0.5, 1.0, t) * (1 - DragonDrop.step(1.5, 2.25, t))
        return simd_mix(start, end, DragonDrop.step(0, 2.2, t)) * stretch
    }

    /// 大鼓的力量由頭傳到尾：身體在波前那一段拱起。
    private static func ripple(_ beat: BeatField, _ s: Float) -> Float {
        var sum: Float = 0, i = 0
        while i < beat.kicks.slots.count {
            let hit = beat.kicks.slots[i]
            if hit.strength > 0, hit.age < 0.6 {
                let d = (1 - s - Self.front(hit.age)) / 0.11
                sum += hit.strength * hit.strength * exp(-d * d) * Self.fade(hit.age)
            }
            i += 1
        }
        return 0.085 * min(1.4, sum) * min(1, (1 - s) * 7 + 0.15)
    }

    /// 波前的位置（0 頭…1 尾），約 0.4 秒走完全身。
    static func front(_ age: Float) -> Float { 0.03 + age / 0.42 }
    static func fade(_ age: Float) -> Float { 1 - simd_smoothstep(0.36, 0.58, age) }

    /// 最近三下大鼓的波，給著色器翻亮鱗片用。
    static func waves(_ beat: BeatField, amount: Float) -> (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) {
        var out = (SIMD4<Float>.zero, SIMD4<Float>.zero, SIMD4<Float>.zero), used = 0, i = 0
        while i < beat.kicks.slots.count && used < 3 {
            let hit = beat.kicks.slots[i]
            i += 1
            guard hit.strength > 0, hit.age < 0.6 else { continue }
            let wave = SIMD4(front(hit.age), hit.strength * (0.35 + 0.65 * hit.strength) * fade(hit.age) * min(1.4, amount), 0, 0)
            if used == 0 { out.0 = wave } else if used == 1 { out.1 = wave } else { out.2 = wave }
            used += 1
        }
        return out
    }
}
