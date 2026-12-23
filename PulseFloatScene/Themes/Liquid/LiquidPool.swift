import PulseFloatCore
import simd

/// 液態金屬的 CPU 模擬：一團主體、八顆各自負責一段頻率的液滴，以及大鼓拋出的小水珠。
///
/// 長度單位是「視窗高度 = 1」，原點在視窗中央、y 向上，構圖寬 2.6。每顆液滴有三組阻尼彈簧：位置、半徑、
/// 以及橢圓振盪（真實液滴的 n = 2 表面張力模態，頻率 ∝ r^−1.5，所以大滴緩、小滴快）。彈簧用解析解前進，
/// 任何 dt 都穩定，也和更新率無關。靜音後全部精確歸位，畫面才能逐像素靜止。
struct LiquidPool {
    /// 一顆液滴。
    struct Body {
        let home: SIMD2<Float>
        let restRadius: Float
        /// 負責的頻率範圍（顯示頻段的 0...1 位置）。
        let bandLow: Float, bandHigh: Float
        /// 滿音量時半徑增加的比例。
        let growth: Float
        /// 彈簧自然頻率（Hz）。
        let stiffness: Float
        /// 配色位置 0...1（低頻到高頻）。
        let tone: Float

        var position: SIMD2<Float>
        var velocity = SIMD2<Float>()
        var radius: Float
        var radiusVelocity: Float = 0
        /// 橢圓振盪：方向以兩倍角表示（cos 2θ、sin 2θ），長度是拉長的對數比例；通過 0 時長短軸自然互換。
        var wobble = SIMD2<Float>()
        var wobbleVelocity = SIMD2<Float>()
        /// 平滑後的頻段音量 0...1。
        var level: Float = 0
        /// 最近半秒的平均音量，以及目前高出它多少（0...1）：壓縮過的音樂音量幾乎不變，動作要看相對變化。
        var average: Float = 0
        var surge: Float = 0
        /// 波前抵達後往主體靠攏的程度 0...1。
        var reach: Float = 0
        var reachGoal: Float = 0

        init(_ x: Float, _ y: Float, radius: Float, band: ClosedRange<Float>, growth: Float, hertz: Float, tone: Float) {
            home = SIMD2(x, y)
            restRadius = radius
            bandLow = band.lowerBound
            bandHigh = band.upperBound
            self.growth = growth
            stiffness = hertz
            self.tone = tone
            position = home
            self.radius = radius
        }
    }

    /// 被大鼓拋出、沿拋物線飛到另一顆液滴裡的小水珠。
    struct Droplet {
        var age: Float = 0
        var duration: Float
        /// 由主體表面的哪個方向拋出（從正上方起算的弧度）；age 為負時還沒離開，起點在離開那一刻才決定。
        var angle: Float
        var start = SIMD2<Float>()
        /// 會吸收它的液滴；落點跟著液滴走，所以一定接得到。
        var target: Int
        /// 離開前存最高點的高度，離開後換成拋物線的隆起量。
        var lift: Float
        var radius: Float
        var tone: Float

        var progress: Float { max(0, age) / duration }

        func position(toward end: SIMD2<Float>) -> SIMD2<Float> {
            let u = min(1, progress)
            return start + (end - start) * u + SIMD2(0, 4 * lift * u * (1 - u))
        }

        func velocity(toward end: SIMD2<Float>) -> SIMD2<Float> {
            ((end - start) + SIMD2(0, 4 * lift * (1 - 2 * progress))) / duration
        }

        /// 離開與沒入液面時由 0 長大、縮小。
        var visibleRadius: Float {
            let u = progress
            return radius * Self.smooth(u / 0.10) * (1 - Self.smooth((u - 0.85) / 0.15))
        }

        private static func smooth(_ x: Float) -> Float { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }
    }

    /// 表面上一圈往外擴散的漣漪。
    struct Ripple {
        var center: SIMD2<Float>
        var age: Float = 0
        var strength: Float
        /// 每單位長度的弧度（2π／波長）。
        var frequency: Float
        var speed: Float
        var life: Float
        /// 大鼓的波前：抵達其他液滴時會推動它們。
        var pushes = false
    }

    static let main = 0
    static let maxDroplets = 6
    static let maxRipples = 8
    /// 大鼓：推動液滴的壓力波，以及看得見的漣漪（視窗高度／秒）。漣漪慢得多，眼睛才跟得上。
    static let shockSpeed: Float = 3.2
    static let rippleSpeed: Float = 1.7

    private(set) var bodies: [Body] = [
        Body(-0.390, 0.015, radius: 0.232, band: 0...0.17, growth: 0.25, hertz: 1.7, tone: 0.0),
        Body(-0.848, -0.035, radius: 0.118, band: 0.13...0.27, growth: 0.34, hertz: 2.3, tone: 0.12),
        Body(-1.098, 0.045, radius: 0.060, band: 0.22...0.34, growth: 0.50, hertz: 3.1, tone: 0.3),
        Body(0.092, -0.045, radius: 0.138, band: 0.18...0.36, growth: 0.32, hertz: 2.2, tone: 0.25),
        Body(0.412, 0.055, radius: 0.103, band: 0.32...0.50, growth: 0.48, hertz: 2.7, tone: 0.45),
        Body(0.664, -0.045, radius: 0.076, band: 0.46...0.62, growth: 0.62, hertz: 3.3, tone: 0.6),
        Body(0.862, 0.045, radius: 0.057, band: 0.58...0.74, growth: 0.72, hertz: 3.9, tone: 0.75),
        Body(1.020, -0.025, radius: 0.043, band: 0.70...0.86, growth: 0.80, hertz: 4.5, tone: 0.88),
        Body(1.147, 0.035, radius: 0.031, band: 0.82...1.0, growth: 0.90, hertz: 5.1, tone: 1.0),
    ]
    private(set) var droplets: [Droplet] = []
    private(set) var ripples: [Ripple] = []
    /// 液滴互相靠近、融合的程度 0...1：大鼓時跳起，拍與拍之間鬆開。
    private(set) var pull: Float = 0
    /// 左右平衡造成的傾斜（−1...1）。
    private(set) var tilt: Float = 0
    /// 動作幅度（activity 平滑後）。
    private(set) var motion: Float = 0
    private(set) var isSettled = true
    /// 大鼓的推力包絡。
    private var thump: Float = 0
    private var lastBass: Float = 0
    /// 剛發生、還在等低頻是否跟著上升的起音（剩餘秒數與強度）。
    private var pending: BeatPulse?
    private var pendingTime: Float = 0
    private var pendingRise: Float = 0
    private var strikes = 0
    private var throwsRight = false

    init() {
        droplets.reserveCapacity(Self.maxDroplets)
        ripples.reserveCapacity(Self.maxRipples)
    }

    /// 前進一幀。amount 是動態強度（0.5／1／1.6）。
    mutating func update(beat: BeatField, values: [Float], amount: Float) {
        let dt = beat.dt
        guard dt > 0 else {
            if !beat.isAtRest { isSettled = false }
            return
        }
        let quiet = beat.isAtRest
        if quiet && isSettled { return }
        isSettled = false

        let release: Float = quiet ? 0.10 : 0.26
        motion = approach(motion, beat.activity, dt: dt, attack: 0.25, release: release, snap: 3e-3)
        tilt = approach(tilt, beat.balance * beat.activity, dt: dt, attack: 0.22, release: quiet ? 0.10 : 0.30, snap: 3e-3)
        detectKick(beat: beat, amount: amount)
        thump = approach(thump, 0, dt: dt, attack: 0.1, release: quiet ? 0.08 : 0.17, snap: 3e-3)
        let wanted = BeatField.unit(0.16 * beat.bass + 0.14 * beat.energy + 0.95 * thump) * beat.activity
        pull = approach(pull, wanted, dt: dt, attack: 0.055, release: quiet ? 0.10 : 0.12, snap: 3e-3)
        passShocks(dt: dt)
        advanceDroplets(dt: dt)
        advanceRipples(dt: dt)

        var still = quiet && motion == 0 && pull == 0 && tilt == 0 && thump == 0 && pending == nil && droplets.isEmpty && ripples.isEmpty
        var index = 0
        while index < bodies.count {
            still = move(index, beat: beat, values: values, amount: amount, dt: dt, quiet: quiet) && still
            index += 1
        }
        isSettled = still
    }

    // MARK: - 鼓點

    /// 起音當下只有「預備動作」：主體微微收縮，右側小滴彈起。接下來 70 ms 內低頻真的上升才算大鼓，
    /// 這時才膨脹、送出波前；hi-hat 因此不會被誤認，也自然形成預備 → 擊中 → 餘韻的節奏。
    private mutating func detectKick(beat: BeatField, amount: Float) {
        let rise = max(0, beat.bass - lastBass)
        lastBass = beat.bass
        if let strike = beat.strike {
            strikes &+= 1
            pending = strike
            pendingTime = 0.07
            pendingRise = 0
            let force = strike.strength * amount
            bodies[Self.main].radiusVelocity -= 0.16 * force * strike.lowness
            flick(force * (0.35 + 0.65 * beat.treble))
        }
        guard let strike = pending else { return }
        pendingRise += rise
        pendingTime -= beat.dt
        if pendingRise > 0.035 {
            pending = nil
            kick(strike, weight: strike.strength * min(1, 0.62 + 3.5 * (pendingRise - 0.035)), amount: amount)
        } else if pendingTime <= 0 {
            pending = nil
            // 低頻一直很滿的音樂：仍給一個小的擊打，但不拋水珠。
            if strike.lowness > 0.5 { kick(strike, weight: strike.strength * 0.26, amount: amount) }
        }
    }

    private mutating func kick(_ strike: BeatPulse, weight: Float, amount: Float) {
        let force = weight * amount
        thump = min(1, max(thump, weight) * (0.75 + 0.25 * amount))
        // 大鼓從上方壓下來：主體先壓扁變寬，再由彈簧拉長回彈。
        bodies[Self.main].wobbleVelocity.x += 3.6 * force
        bodies[Self.main].radiusVelocity += 0.95 * force
        bodies[Self.main].velocity.y -= 0.20 * force
        // 震央在上緣、左右隨機：波紋由上往下掃過整個表面。放在正中央會變成一顆眼睛。
        let core = bodies[Self.main]
        let epicenter = core.position + SIMD2((fraction(strike.seed * 5.3) - 0.5) * 0.9, 0.86) * core.radius
        addRipple(Ripple(center: epicenter, strength: 0.0150 * min(1, force), frequency: 46, speed: Self.rippleSpeed, life: 1.1, pushes: true))
        if weight > 0.45 { throwDroplets(strike, amount: amount) }
    }

    /// 高頻起音彈動右側的小滴，左右交替。
    private mutating func flick(_ force: Float) {
        var index = 4
        while index < bodies.count {
            let share: Float = (index + strikes) % 2 == 0 ? 1 : -0.45
            bodies[index].velocity.y += 0.55 * force * share
            bodies[index].wobbleVelocity.x -= 4 * force * abs(share)
            index += 1
        }
    }

    /// 波前抵達每顆液滴的那一刻把它往外推；動作因此由主體往兩側依序傳開。
    private mutating func passShocks(dt: Float) {
        var r = 0
        while r < ripples.count {
            let ripple = ripples[r]
            r += 1
            guard ripple.pushes else { continue }
            var index = 1
            while index < bodies.count {
                let offset = bodies[index].position - ripple.center
                let distance = max(0.05, simd_length(offset))
                let arrival = distance / Self.shockSpeed
                if arrival <= ripple.age + dt, arrival > ripple.age {
                    let force = ripple.strength / 0.0150 * exp(-0.28 * distance)
                    let direction = offset / distance
                    bodies[index].reachGoal = min(1, max(bodies[index].reachGoal, force))
                    bodies[index].velocity += direction * 0.12 * force
                    bodies[index].velocity.y += 0.62 * force * (index % 2 == 0 ? 1 : -0.7)
                    let double = SIMD2(direction.x * direction.x - direction.y * direction.y, 2 * direction.x * direction.y)
                    bodies[index].wobbleVelocity += double * 5.5 * force
                }
                index += 1
            }
        }
    }

    private mutating func throwDroplets(_ strike: BeatPulse, amount: Float) {
        let count = amount < 0.8 ? 1 : (amount > 1.3 ? 3 : 2)
        throwsRight.toggle()
        var n = 0
        while n < count, droplets.count < Self.maxDroplets {
            // 種子乘上不同的無理數，讓每一顆的角度、目標、高度互不相關，但每次重播都一樣。
            let a = fraction(strike.seed * 7.31 + Float(n) * 0.618), b = fraction(strike.seed * 13.7 + Float(n) * 0.377)
            // 一次只往一側拋，下一個大鼓換邊；第二顆以後較小、晚一點離開，也不落回主體頂上。頂上同時有兩個突起會像耳朵。
            let side: Float = throwsRight ? 1 : -1
            let target = throwsRight ? (n == 1 ? 4 : 3) : (n == 1 ? 2 : 1)
            let angle = side * (n == 0 ? 0.10 + 0.55 * a : 0.62 + 0.35 * a)
            droplets.append(Droplet(age: -0.16 * Float(n), duration: 0.62 + 0.20 * b, angle: angle, target: target, lift: 0.40 - 0.05 * b,
                                    radius: (0.034 + 0.012 * a) * (0.85 + 0.15 * amount) * (n == 0 ? 1 : 0.74), tone: 0.15 + 0.3 * b))
            n += 1
        }
    }

    private mutating func advanceDroplets(dt: Float) {
        var index = 0
        while index < droplets.count {
            let before = droplets[index].age
            droplets[index].age += dt
            if before <= 0, droplets[index].age > 0 {
                let core = bodies[Self.main], angle = droplets[index].angle
                let start = core.position + SIMD2(sin(angle), cos(angle)) * core.radius * 0.74
                droplets[index].start = start
                // lift 先存最高點的高度，知道起點與落點之後換成拋物線的隆起：每一顆都清楚越過主體，又不會碰到上緣。
                droplets[index].lift = max(0.12, droplets[index].lift - 0.5 * (start.y + bodies[droplets[index].target].position.y))
            }
            let drop = droplets[index]
            guard drop.age >= drop.duration else { index += 1; continue }
            // 落進液面：把動量交給接住它的液滴，並留下一圈小漣漪。
            let speed = drop.velocity(toward: bodies[drop.target].position)
            let share = min(0.3, 6 * drop.radius * drop.radius / (bodies[drop.target].radius * bodies[drop.target].radius))
            bodies[drop.target].velocity += speed * share
            bodies[drop.target].wobbleVelocity.x += 2.2 * share * simd_length(speed) + 0.4
            addRipple(Ripple(center: bodies[drop.target].position + SIMD2(0, bodies[drop.target].radius * 0.6), strength: 0.0036, frequency: 72, speed: 0.75, life: 0.7))
            droplets.swapAt(index, droplets.count - 1)
            droplets.removeLast()
        }
    }

    private mutating func addRipple(_ ripple: Ripple) {
        if ripples.count < Self.maxRipples { ripples.append(ripple) } else { ripples[strikes % Self.maxRipples] = ripple }
    }

    private mutating func advanceRipples(dt: Float) {
        var index = 0
        while index < ripples.count {
            ripples[index].age += dt
            if ripples[index].age >= ripples[index].life {
                ripples.swapAt(index, ripples.count - 1)
                ripples.removeLast()
            } else { index += 1 }
        }
    }

    // MARK: - 彈簧

    /// 前進一顆液滴；已經精確歸位時回傳 true。
    private mutating func move(_ index: Int, beat: BeatField, values: [Float], amount: Float, dt: Float, quiet: Bool) -> Bool {
        var body = bodies[index]
        let raw = index == Self.main ? max(beat.bass, bandLevel(values, body.bandLow, body.bandHigh)) : bandLevel(values, body.bandLow, body.bandHigh)
        body.level = approach(body.level, raw * min(1, motion * 1.6), dt: dt, attack: 0.035, release: quiet ? 0.08 : 0.17, snap: 3e-3)
        body.average = approach(body.average, body.level, dt: dt, attack: 0.55, release: quiet ? 0.10 : 0.55, snap: 3e-3)
        body.surge = approach(body.surge, min(1, max(0, body.level - body.average) * 5), dt: dt, attack: 0.03, release: quiet ? 0.08 : 0.14, snap: 3e-3)

        body.reachGoal = approach(body.reachGoal, 0, dt: dt, attack: 0.1, release: quiet ? 0.07 : 0.15, snap: 3e-3)
        body.reach = approach(body.reach, body.reachGoal, dt: dt, attack: 0.05, release: quiet ? 0.08 : 0.12, snap: 3e-3)

        // 越往高頻的液滴漂得越快；相位用音訊時鐘，靜音時 motion 為 0，目標就是固定位置。
        let phase = Float(index) * 2.399
        let clock = Float((beat.time * Double(0.55 + 0.11 * Float(index))).truncatingRemainder(dividingBy: 2 * .pi))
        var target = body.home
        if index == Self.main {
            target += SIMD2(0.030 * sin(clock + phase), 0.018 * cos(clock + phase * 1.7)) * motion
        } else {
            target.x += (bodies[Self.main].home.x - body.home.x) * (0.03 * pull + 0.13 * body.reach)
            target += SIMD2(0.018 * sin(clock + phase), 0.030 * cos(clock + phase * 1.7)) * motion
            let lift: Float = index % 2 == 0 ? 1 : -1
            target.y += lift * (0.03 + 0.07 * Float(index) / 8) * (0.35 * body.level + 0.65 * body.surge) * amount
        }
        // 聲音偏向一側：整池往那一側傾、那一側下沉。
        target.x += 0.07 * tilt
        target.y -= 0.085 * tilt * body.home.x

        let grown = body.restRadius * (1 + body.growth * (0.22 * body.level + 0.78 * body.surge) * (0.6 + 0.4 * amount))
        let reach = grown * 1.25
        target.x = min(1.24 - reach, max(-1.24 + reach, target.x))
        target.y = min(0.44 - reach, max(-0.42 + reach, target.y))

        let place = Spring(hertz: body.stiffness, damping: 0.42, dt: dt)
        place.step(&body.position, &body.velocity, toward: target)
        let swell = Spring(hertz: body.stiffness * 1.35, damping: 0.36, dt: dt)
        var radius = SIMD2(body.radius, 0), radiusVelocity = SIMD2(body.radiusVelocity, 0)
        swell.step(&radius, &radiusVelocity, toward: SIMD2(grown, 0))
        body.radius = min(body.restRadius * 1.7, max(body.restRadius * 0.6, radius.x))
        body.radiusVelocity = radiusVelocity.x
        let ring = Spring(hertz: min(8, 0.30 / (body.restRadius * body.restRadius.squareRoot() * 1.15)), damping: 0.17, dt: dt)
        ring.step(&body.wobble, &body.wobbleVelocity, toward: .zero)
        let size = simd_length(body.wobble)
        if size > 0.32 { body.wobble *= 0.32 / size }

        // 保險：不論受多大的力都留在視窗內。
        body.position.x = min(1.24 - body.radius, max(-1.24 + body.radius, body.position.x))
        body.position.y = min(0.45 - body.radius, max(-0.43 + body.radius, body.position.y))

        var still = false
        if quiet, body.level == 0, body.surge == 0, body.average == 0, body.reach == 0, motion == 0, pull == 0, tilt == 0 {
            let far = simd_length(body.position - body.home) + abs(body.radius - body.restRadius) + 0.05 * simd_length(body.wobble)
            let fast = simd_length(body.velocity) + abs(body.radiusVelocity) + 0.05 * simd_length(body.wobbleVelocity)
            // 0.0006 約是 0.2 px：低於看得見的程度才歸位。
            if far < 6e-4, fast < 1.2e-2 {
                body.position = body.home
                body.radius = body.restRadius
                body.velocity = .zero
                body.radiusVelocity = 0
                body.wobble = .zero
                body.wobbleVelocity = .zero
                still = true
            }
        }
        bodies[index] = body
        return still
    }

    /// 頻段平均與最大值的中間；空陣列或 NaN 為 0。
    private func bandLevel(_ values: [Float], _ low: Float, _ high: Float) -> Float {
        guard !values.isEmpty else { return 0 }
        let last = values.count - 1
        let first = min(last, Int(low * Float(values.count))), end = min(last, max(first, Int(high * Float(values.count)) - 1))
        var sum: Float = 0, top: Float = 0
        var index = first
        while index <= end {
            let value = BeatField.sample(values, index)
            sum += value
            top = max(top, value)
            index += 1
        }
        return 0.5 * (sum / Float(end - first + 1) + top)
    }

    private func fraction(_ x: Float) -> Float { x - x.rounded(.down) }
}

/// 阻尼彈簧的解析解（欠阻尼）：對固定目標是精確的，任何 dt 都不會發散。
private struct Spring {
    private let xx, xv, vx, vv: Float

    init(hertz: Float, damping: Float, dt: Float) {
        let omega = 2 * Float.pi * hertz
        let decay = damping * omega, wave = omega * (1 - damping * damping).squareRoot()
        let e = exp(-decay * dt), c = cos(wave * dt), s = sin(wave * dt)
        xx = e * (c + decay / wave * s)
        xv = e * s / wave
        vx = -e * omega * omega / wave * s
        vv = e * (c - decay / wave * s)
    }

    func step(_ x: inout SIMD2<Float>, _ v: inout SIMD2<Float>, toward target: SIMD2<Float>) {
        let y = x - target
        x = target + y * xx + v * xv
        v = y * vx + v * vv
    }
}
