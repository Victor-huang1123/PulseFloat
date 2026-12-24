import Foundation
import simd

/// 手指在唱機上：搓碟、碰唱臂、撥 VU 表的指針，靠近真空管時管內亮起來。
///
/// 全部是疊在 `VinylMotion` 上面的量。唱片多轉或少轉的角度最後會收在整圈上，所以靜止時一定回到原來的角度。
struct VinylTouch {
    /// 一根被撥動的指針：疊在原本讀數上的偏移，兩端是機械擋點。
    struct Needle {
        private(set) var offset = TouchSpring()
        private(set) var peak: Float = 0

        var isStill: Bool { offset.isStill && peak == 0 }

        mutating func flick(_ speed: Float) { offset.velocity += speed }

        mutating func advance(toward target: Float, base: Float, dt: Float) {
            offset.advance(dt: dt, to: target, frequency: 2.1, damping: 0.22, snap: 4e-4)
            if base + offset.value > 1 {
                if offset.velocity > 1.5 { peak = 1 }
                (offset.value, offset.velocity) = (1 - base, -0.42 * abs(offset.velocity))
            }
            if base + offset.value < 0 { (offset.value, offset.velocity) = (-base, 0.34 * abs(offset.velocity)) }
            // 靠著左邊的擋點又沒有力氣了：停住。
            if target == 0, base == 0, offset.value < 4e-4, abs(offset.velocity) < 0.016 { offset = TouchSpring() }
            peak = peak > 0.01 ? peak * exp(-dt / 0.22) : 0
        }
    }

    /// 唱臂跳起的高度：拋起、落下、再彈兩三下。
    private struct Hop {
        var height: Float = 0, speed: Float = 0
        var isStill: Bool { height == 0 && speed == 0 }

        mutating func advance(_ dt: Float) {
            guard !isStill else { return }
            speed -= 230 * dt
            height += speed * dt
            guard height <= 0 else { return }
            height = 0
            speed = speed < -4 ? -speed * 0.46 : 0
        }
    }

    private static let turnaround = 2 * Float.pi
    /// 放手之後慢慢轉到定位；臨界阻尼，約 2.4 秒停妥。
    private static let glide: Float = 0.62
    /// 手停住這麼久就算放開：滑鼠可能只是放在那裡。
    private static let patience: Float = 0.12

    private(set) var isActive = true
    /// 唱片比原本多轉的角度與角速度。
    private(set) var turn = TouchSpring()
    private(set) var left = Needle(), right = Needle()
    /// 左右燈管被點亮的程度。
    private(set) var tubes = SIMD2<Float>.zero
    /// 整座唱機醒來的程度：錶燈與燈絲。
    private(set) var wake: Float = 0
    /// 音溝被搓亮的程度，與手指碰著的地方（唱片座標、亮度）。
    private(set) var scratch: Float = 0
    private(set) var contact = SIMD3<Float>.zero
    /// 按在唱片上：一圈光從那裡沿音溝散開；半徑與經過的秒數，負的是沒有。
    private(set) var ring = SIMD2<Float>(0, -1)
    private var hop = Hop()
    /// 唱臂左右晃動。
    private var swing = TouchSpring()
    private var isGripping = false, still: Float = 0
    /// 手已經走過、唱片還沒跟上的角度。
    private var pending: Float = 0
    private var home: Float = 0
    private var sway = SIMD2<Float>.zero

    /// 唱針抬起多少，與繞著支點往旁邊擺多少。
    var arm: SIMD3<Float> { SIMD3(swing.value, hop.height, 0.75 * swing.value) }

    // MARK: - 每幀

    /// - Parameter gain: 爆點與張力進行中減弱；那時唱片由大場面控制，手搓不動。
    mutating func update(_ pointer: PointerField, motion: VinylMotion, gain: Float, dt: Float) {
        let view = VinylView(size: pointer.size), hand = view.onRecord(pointer.position), before = view.onRecord(pointer.previous)
        let isFree = pointer.calm || gain < 1
        let isOnRecord = pointer.presence > 0.2 && simd_length(hand) < VinylGeometry.discRadius && motion.phase == .playing
        light(pointer, view: view, hand: hand, isOnRecord: isOnRecord, gain: gain, dt: dt)
        scrub(from: before, to: hand, isHeld: isOnRecord && !isFree, motor: motion.speed, dt: dt)
        touchArm(pointer, view: view, stylus: motion.stylus(), isFree: isFree)
        touchMeters(pointer, view: view, motion: motion, isFree: isFree, dt: dt)
        if let press = pointer.press { knock(press, view: view, motion: motion, isFree: isFree) }
        hop.advance(dt)
        swing.advance(dt: dt, to: pointer.sway.x * 5, frequency: 3.1, damping: 0.22, snap: 0.02)
        sway = pointer.sway
        isActive = !pointer.isIdle || !turn.isStill || !left.isStill || !right.isStill || tubes != .zero || wake != 0 || scratch != 0 || contact.z != 0
            || ring.y >= 0 || !hop.isStill || !swing.isStill
    }

    private mutating func light(_ pointer: PointerField, view: VinylView, hand: SIMD2<Float>, isOnRecord: Bool, gain: Float, dt: Float) {
        wake = pointer.presence * gain * (0.55 + 0.45 * pointer.pace)
        func warm(_ value: Float, _ side: Float) -> Float {
            let place = view.place(SIMD3(VinylGeometry.meterX + side * VinylGeometry.tubeSpacing, 32, VinylGeometry.tubeZ))
            let near = pointer.influence(at: place, radius: 58 / view.scale) * (0.75 + 0.6 * pointer.pace) * gain
            return max(near, approach(value, 0, dt: dt, attack: 0.1, release: 0.30, snap: 3e-3))
        }
        tubes = SIMD2(warm(tubes.x, -1), warm(tubes.y, 1))
        let glow = isOnRecord ? pointer.presence * (0.35 + 0.65 * pointer.pace) * gain : 0
        contact = SIMD3(isOnRecord ? hand : SIMD2(contact.x, contact.y), max(glow, approach(contact.z, 0, dt: dt, attack: 0.1, release: 0.18, snap: 4e-3)))
        // 沒有音樂時，搓得越快音溝越亮：看得見的刮碟聲。
        let rub = isOnRecord && pointer.speed > 0 ? pointer.pace.squareRoot() : 0, spin = min(1, abs(turn.velocity) / 16)
        scratch = max(max(rub, spin) * gain, approach(scratch, 0, dt: dt, attack: 0.1, release: 0.22, snap: 4e-3))
        if spin < 4e-3, rub == 0, scratch < 8e-3 { scratch = 0 }
        if ring.y >= 0 { ring.y = ring.y + dt > 0.8 ? -1 : ring.y + dt }
    }

    // MARK: - 搓碟

    private mutating func scrub(from before: SIMD2<Float>, to hand: SIMD2<Float>, isHeld: Bool, motor: Float, dt: Float) {
        let moved = simd_distance(before, hand)
        still = moved > 0.05 ? 0 : still + dt
        if isHeld, moved > 0.05 || (isGripping && still < Self.patience) {
            isGripping = true
            // 太靠近軸心時角度會亂跳，手只帶得動一點。
            let cross = before.x * hand.y - before.y * hand.x, along = simd_dot(before, hand)
            let near = min(1, min(simd_length(hand), simd_length(before)) / 16)
            pending += max(-1.6, min(1.6, atan2(cross, along))) * near
            guard dt > 0 else { return }
            let step = pending * (1 - exp(-dt / 0.016))
            pending -= step
            let slip = step - motor * dt
            turn.value += slip
            turn.velocity += (max(-26, min(26, slip / dt)) - turn.velocity) * (1 - exp(-dt / 0.045))
            return
        }
        if isGripping {
            isGripping = false
            pending = 0
            settle()
        }
        turn.advance(dt: dt, to: home, frequency: Self.glide, damping: 0.98, snap: 1.2e-3)
        if turn.velocity == 0, turn.value == home { (turn, home) = (TouchSpring(), 0) }
    }

    /// 放手：依照慣性會停在哪裡，收到最近的整圈，中途不必回頭。
    private mutating func settle() {
        let reach = turn.value + turn.velocity / (Self.turnaround * Self.glide)
        home = (reach / Self.turnaround).rounded() * Self.turnaround
    }

    // MARK: - 唱臂、指針、按下

    private func gapToArm(_ point: SIMD2<Float>, _ view: VinylView, _ stylus: SIMD3<Float>) -> Float {
        let g = VinylGeometry.self
        let tip = view.place(stylus + SIMD3(0, 4, 0)), root = view.place(SIMD3(g.pivotX, g.pivotY, g.pivotZ))
        let line = root - tip, share = min(1, max(0, simd_dot(point - tip, line) / max(1e-3, simd_length_squared(line))))
        return simd_distance(point, tip + line * share) * view.scale
    }

    private mutating func touchArm(_ pointer: PointerField, view: VinylView, stylus: SIMD3<Float>, isFree: Bool) {
        guard !isFree else { return }
        // 掃過唱臂：輕輕一跳；拖動視窗時跟著顛。
        let isTouching = pointer.presence > 0 && pointer.speed > 30 && gapToArm(pointer.position, view, stylus) < 8
        if isTouching, hop.isStill { hop.speed = 30 + 36 * pointer.pace }
        if isTouching { swing.velocity += (pointer.velocity.x < 0 ? -1 : 1) * 14 * pointer.pace }
        let jolt = simd_distance(pointer.sway, sway)
        if jolt > 0.05, hop.isStill { hop.speed = min(44, 12 + 110 * jolt) }
    }

    private mutating func touchMeters(_ pointer: PointerField, view: VinylView, motion: VinylMotion, isFree: Bool, dt: Float) {
        func lean(_ side: Float) -> Float {
            guard !isFree else { return 0 }
            let near = pointer.influence(at: view.meter(side), radius: 50 / view.scale)
            // 靠近時指針像被靜電吸起來，劃過去就抖。
            return near * (0.16 + 0.55 * pointer.pace) + max(0, side * pointer.sway.x * 0.35 + abs(pointer.sway.y) * 0.3)
        }
        left.advance(toward: lean(-1), base: motion.left.value, dt: dt)
        right.advance(toward: lean(1), base: motion.right.value, dt: dt)
    }

    private mutating func knock(_ point: SIMD2<Float>, view: VinylView, motion: VinylMotion, isFree: Bool) {
        let spot = view.onRecord(point)
        let isOnMeter = SIMD2<Float>(simd_distance(point, view.meter(-1)), simd_distance(point, view.meter(1))) * view.scale
        wake = max(wake, 0.8)
        if isOnMeter.min() < 40 {
            // 指針打到底，撞上擋點再盪回來。
            guard !isFree else { return }
            if isOnMeter.x < isOnMeter.y { left.flick(26); right.flick(5) } else { right.flick(26); left.flick(5) }
        } else if gapToArm(point, view, motion.stylus()) < 11 {
            guard !isFree else { return }
            hop.speed = 72
            swing.velocity += 46
        } else if simd_length(spot) < VinylGeometry.discRadius, motion.phase == .playing {
            ring = SIMD2(simd_length(spot), 0)
            contact = SIMD3(spot, 1)
            scratch = 1
            guard !isFree else { return }
            // 手掌壓住：唱片煞停、往回轉，再放手。
            isGripping = false
            pending = 0
            turn.velocity = -motion.speed - 15
            settle()
            hop.speed = max(hop.speed, 20)
        } else {
            tubes = simd_max(tubes, SIMD2(repeating: 0.8))
            guard !isFree else { return }
            // 敲在木座上：整座唱機一震。
            hop.speed = max(hop.speed, 34)
            left.flick(7)
            right.flick(6)
        }
    }

    // MARK: - 給 shader

    /// 音溝上的亮度：沿著頻段高低起伏，跟著唱片的轉動流過去。
    func groove(_ index: Int) -> Float {
        guard scratch > 0 else { return 0 }
        let x = Float(index)
        return min(1, scratch * (0.74 + 0.30 * sin(x * 0.9 + turn.value * 2.0) + 0.24 * sin(x * 0.37 - turn.value * 3.1)))
    }
}

/// 滑鼠的位置（pt）與唱機的世界座標互換；和 MSL 的 `v_ray` 用同一個鏡頭。
struct VinylView {
    private static let forward = SIMD3<Float>(0, -0.64279, -0.76604), up = SIMD3<Float>(0, 0.76604, -0.64279)
    private static let distance: Float = 1100, rise: Float = 8.5
    let size: SIMD2<Float>
    /// 每 pt 的世界單位。
    let scale: Float

    init(size: SIMD2<Float>) {
        self.size = size
        scale = VinylView.scale(size)
    }

    static func scale(_ size: SIMD2<Float>) -> Float {
        max(VinylGeometry.frameWidth / max(1, size.x), VinylGeometry.frameHeight / max(1, size.y))
    }

    func place(_ point: SIMD3<Float>) -> SIMD2<Float> {
        let way = point + Self.forward * Self.distance, k = Self.distance / max(1, simd_dot(way, Self.forward))
        return size * 0.5 + SIMD2(way.x * k, -(simd_dot(way, Self.up) * k + Self.rise)) / scale
    }

    /// 落在盤面上的哪裡（相對唱片中心的 x、z）。
    func onRecord(_ point: SIMD2<Float>) -> SIMD2<Float> {
        let s = (point - size * 0.5) * scale * SIMD2(1, -1) - SIMD2(0, Self.rise), from = -Self.forward * Self.distance
        let way = Self.forward * Self.distance + SIMD3(s.x, 0, 0) + Self.up * s.y
        let hit = from + way * ((VinylGeometry.discY - from.y) / min(-1, way.y))
        return SIMD2(hit.x - VinylGeometry.discX, hit.z)
    }

    /// 左（-1）或右（1）錶面的中心。
    func meter(_ side: Float) -> SIMD2<Float> { place(SIMD3(VinylGeometry.meterX + side * VinylGeometry.meterSpacing, 25.5, 67.5)) }
}
