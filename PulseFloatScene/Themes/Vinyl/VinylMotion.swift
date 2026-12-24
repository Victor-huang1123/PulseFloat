import Foundation
import PulseFloatCore
import simd

/// 有慣性的指針：二階系統，約 0.3 秒走到 99%，過衝略多於 1%（真正 VU 表的規格）。
struct VinylNeedle: Sendable {
    private(set) var value: Float = 0
    private(set) var velocity: Float = 0
    /// 過載紅燈 0...1。
    private(set) var peak: Float = 0

    private static let omega: Float = 14.5, damping: Float = 0.8

    var isSettled: Bool { value == 0 && velocity == 0 && peak == 0 }

    /// push 是鼓點給指針的瞬間速度。
    mutating func update(target: Float, push: Float, dt: Float) {
        velocity += push
        var left = dt
        while left > 0 {
            let step = min(left, 1 / 240)
            velocity += (Self.omega * Self.omega * (target - value) - 2 * Self.damping * Self.omega * velocity) * step
            value += velocity * step
            left -= step
        }
        // 兩端是機械擋點。
        if value < 0 { value = 0; velocity = max(0, velocity) * 0.3 }
        if value > 1 { value = 1; velocity = min(0, velocity) * 0.3 }
        if target == 0 && abs(value) < 1e-3 && abs(velocity) < 0.02 { value = 0; velocity = 0 }
        if value > 0.74 { peak = 1 }
        peak *= exp(-dt / 0.16)
        if peak < 0.01 { peak = 0 }
    }
}

/// 唱機的所有機械狀態：轉盤慣性、唱臂、換唱片、指針與燈。值型別，只由 `BeatField` 與 dt 推動。
struct VinylMotion: Sendable {
    /// 換唱片的階段；`leaving` 滑出舊唱片，`arriving` 放下新的。
    enum Phase: Sendable, Equatable { case playing, leaving, arriving }

    /// 33⅓ 轉的角速度（rad/s）。
    static let fullSpeed: Float = 2 * .pi * 100 / 180

    private(set) var angle: Float = 0
    /// 張力與爆點。
    private(set) var drop = VinylDrop()
    /// 圓標的轉動殘影（弧度）。
    private(set) var smear: Float = 0
    private(set) var speed: Float = 0
    private(set) var left = VinylNeedle()
    private(set) var right = VinylNeedle()
    /// 0 停、1 播放中：錶燈與燈絲的暖機程度。
    private(set) var warmth: Float = 0
    private(set) var plasma: Float = 0
    private(set) var strobe: Float = 0
    private(set) var phase = Phase.playing
    /// 唱片往左滑出的距離、抬起的高度（世界單位）與不透明度。
    private(set) var slide: Float = 0
    private(set) var height: Float = 0
    private(set) var opacity: Float = 1
    /// 唱臂抬起 0...1，與離開唱片的程度 0...1。
    private(set) var armLift: Float = 0
    private(set) var armOut: Float = 0
    /// 這張唱片播放了多久（秒），決定唱針多靠內。
    private(set) var played: Float = 0
    private var fall: Float = 0

    var isSettled: Bool {
        drop.isAtRest && phase == .playing && speed == 0 && left.isSettled && right.isSettled && warmth == 0 && plasma == 0 && strobe == 0
            && armLift == 0 && armOut == 0 && height == 0
    }

    /// 開始換唱片；換到一半時從目前的姿勢接著滑出。
    mutating func changeRecord() {
        guard phase != .leaving else { return }
        phase = .leaving
    }

    /// 前進一幀；回傳 true 表示舊唱片剛離開畫面，該換上新的圓標。
    mutating func update(beat: BeatField, amount: Float) -> Bool {
        let dt = beat.dt, playing = beat.activity > 0.45
        drop.update(beat: beat)
        let ease = 1 - drop.hold
        // 起轉像皮帶驅動：先快後慢地追上；停止時軸承摩擦讓速度等速下降。
        if playing { speed = approach(speed, Self.fullSpeed, dt: dt, attack: 0.42, release: 0.42, snap: 1e-3) }
        else { speed = max(0, speed - Self.fullSpeed / 1.5 * dt) }
        // 放手的那一幀就是全速，再加上暴衝。
        if beat.dropHit != nil { speed = Self.fullSpeed }
        let platter = drop.hold > 0 ? drop.grip(speed, beat: beat) : speed + drop.extra(speed)
        smear = drop.extra(speed) * dt
        angle = (angle + platter * dt).truncatingRemainder(dividingBy: 2 * .pi)
        played += dt * beat.activity

        let lively = beat.activity
        let low = min(1, max(0, 0.80 * beat.bass + 0.20 * beat.level - 0.10 * max(0, beat.balance)))
        let high = min(1, max(0, 0.45 * beat.mid + 0.62 * beat.treble + 0.12 * beat.level + 0.10 * min(0, beat.balance)))
        // 爆點把兩根指針打到底，停在擋點上再落回。
        let slam: Float = beat.dropHit != nil ? 30 : 0, pin = drop.pin * lively
        left.update(target: max(lively * low * low * 0.52 * (1 - 0.8 * drop.hold), pin), push: slam + ease * beat.kickNow * beat.kickNow * 13 * min(1.3, amount), dt: dt)
        right.update(target: max(lively * high * high * 0.60 * (1 - 0.8 * drop.hold), pin), push: slam + ease * beat.snapNow * beat.snapNow * 7.5 * min(1.3, amount), dt: dt)

        warmth = approach(warmth, playing ? 1 : 0, dt: dt, attack: 0.5, release: 0.30, snap: 2e-3)
        let glow = lively * (0.02 + 0.13 * beat.level * beat.energy)
        let hit = beat.kickNow * (0.35 + 0.65 * beat.kickNow) * (1 - 0.6 * drop.hold)
        plasma = max(approach(plasma, glow, dt: dt, attack: 0.10, release: 0.15, snap: 2e-3), hit * (0.62 + 0.58 * amount))
        strobe = max(approach(strobe, lively * 0.03, dt: dt, attack: 0.10, release: 0.13, snap: 2e-3), hit * (0.5 + 0.5 * amount))
        if drop.rush > 0 {
            plasma = max(plasma, lively * drop.rush * (0.85 + 0.45 * amount))
            strobe = max(strobe, lively * drop.rush * (0.45 + 0.55 * amount))
        }
        return advanceRecord(dt: dt)
    }

    /// 換唱片約 0.9 秒：唱臂抬起讓開（0–0.2）、舊片滑出（0.12–0.42）、新片落下（–0.72）、唱針落回（–0.95）。
    private mutating func advanceRecord(dt: Float) -> Bool {
        let away = phase != .playing
        armLift = Self.step(armLift, toward: away || armOut > 0.25 ? 1 : 0, by: dt / 0.14)
        armOut = Self.step(armOut, toward: away ? 1 : 0, by: dt / 0.22)
        switch phase {
        case .playing:
            return false
        case .leaving:
            guard armOut > 0.55 else { return false }
            height = Self.step(height, toward: 9, by: dt * 90)
            slide += (60 + slide * 9) * dt
            opacity = min(opacity, max(0, 1 - max(0, slide - 40) / 110))
            guard slide >= 150 else { return false }
            phase = .arriving
            slide = 0
            height = 36
            opacity = 0
            fall = 0
            played = 0
            return true
        case .arriving:
            opacity = min(1, opacity + dt / 0.12)
            // 用手放下：先快後慢，最後貼在墊子上。
            fall = min(1, fall + dt / 0.28)
            height = 36 * (1 - fall) * (1 - fall)
            if fall >= 1 {
                height = 0
                opacity = 1
                phase = .playing
            }
            return false
        }
    }

    private static func step(_ value: Float, toward target: Float, by amount: Float) -> Float {
        value < target ? min(target, value + amount) : max(target, value - amount)
    }

    /// 唱針尖的世界座標：唱臂繞支點轉，從外圈慢慢往內。
    /// `turned` 是手指讓唱片多轉的角度。
    func stylus(turned: Float = 0) -> SIMD3<Float> {
        let g = VinylGeometry.self
        // 約五分鐘走完整面。
        let progress = min(1, played / 300)
        let track = 74 - 30 * progress
        let out = armOut * armOut * (3 - 2 * armOut)
        let radius = track + (100 - track) * out
        // 以支點、唱片中心為圓心的兩個圓的交點，取靠近觀看者的那一個。
        let to = SIMD2(g.discX - g.pivotX, -g.pivotZ), distance = simd_length(to)
        let along = (g.armLength * g.armLength - radius * radius + distance * distance) / (2 * distance)
        let across = max(0, g.armLength * g.armLength - along * along).squareRoot()
        let unit = to / distance, side = SIMD2(unit.y, -unit.x)
        let point = SIMD2(g.pivotX, g.pivotZ) + unit * along + side * across
        // 唱片微微翹曲，唱臂跟著起伏。
        let ride = 0.35 * sin(angle + turned + 0.8) * (1 - armLift)
        let raised = 9 * armLift * armLift * (3 - 2 * armLift)
        return SIMD3(point.x, g.discY + max(0, ride) + raised, point.y)
    }
}
