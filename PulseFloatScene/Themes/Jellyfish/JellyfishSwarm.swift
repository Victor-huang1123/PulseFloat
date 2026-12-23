import PulseFloatCore
import simd

/// 水母群的運動：傘蓋的收縮與推進、跟在後面的觸手中線、渦環。
///
/// 座標是固定的 2.6 : 1 畫面（x −1.3...1.3、y −0.5...0.5，y 向上），與視窗尺寸無關。
/// 靜音時畫的是「模擬 → 靜止姿勢」的混合（`settle` 0 → 1）：走到 1 時精確等於固定的靜止姿勢，
/// 所以剛打開、縮放之後與音樂停下之後是同一張圖，而且不靠指數衰減收尾。
struct JellyfishSwarm {
    /// 一隻水母固定的性格與家的位置。
    struct Animal {
        let home: SIMD2<Float>
        /// 傘蓋的半徑（畫面高度為 1）。
        let size: Float
        /// 0 最近…1 最遠。
        let depth: Float
        /// 傘頂的方向（弧度，0 朝上、正值偏右）與前後傾（負值：傘口朝向觀眾，看得到裡面）。
        let heading: Float, pitch: Float
        /// 觸手靜止時往哪個方向漂、多長。
        let stream: SIMD2<Float>
        let reach: Float
        /// 分到的頻率範圍 0...1。
        let low: Float, high: Float
        let hue: Float, seed: Float
        let tentacles: Int
    }

    /// 由左到右（低頻到高頻）。
    static let animals: [Animal] = [
        Animal(home: SIMD2(-1.03, 0.15), size: 0.082, depth: 0.70, heading: -0.34, pitch: -0.42, stream: SIMD2(0.35, -0.94), reach: 0.42,
               low: 0.00, high: 0.12, hue: 0.10, seed: 0.13, tentacles: 14),
        Animal(home: SIMD2(-0.63, 0.13), size: 0.140, depth: 0.34, heading: 0.30, pitch: -0.55, stream: SIMD2(-0.52, -0.85), reach: 0.62,
               low: 0.12, high: 0.30, hue: 0.28, seed: 0.71, tentacles: 18),
        Animal(home: SIMD2(-0.17, 0.27), size: 0.052, depth: 0.95, heading: -0.55, pitch: -0.30, stream: SIMD2(0.55, -0.83), reach: 0.24,
               low: 0.30, high: 0.40, hue: 0.40, seed: 0.37, tentacles: 10),
        Animal(home: SIMD2(0.33, 0.135), size: 0.232, depth: 0.00, heading: 0.50, pitch: -0.46, stream: SIMD2(-0.90, -0.44), reach: 1.12,
               low: 0.40, high: 0.72, hue: 0.52, seed: 0.55, tentacles: 26),
        Animal(home: SIMD2(0.86, 0.22), size: 0.088, depth: 0.62, heading: 0.62, pitch: -0.36, stream: SIMD2(-0.42, -0.91), reach: 0.44,
               low: 0.72, high: 0.87, hue: 0.74, seed: 0.89, tentacles: 14),
        Animal(home: SIMD2(1.07, -0.10), size: 0.060, depth: 0.85, heading: -0.22, pitch: -0.50, stream: SIMD2(0.20, -0.98), reach: 0.26,
               low: 0.87, high: 1.00, hue: 0.92, seed: 0.21, tentacles: 10),
    ]
    static let hero = 3
    /// 由遠到近的繪製順序。
    static let order: [Int] = animals.indices.sorted { animals[$0].depth > animals[$1].depth }

    static let nodes = 20
    static let rimBands = 16
    /// 每隻水母交給 shader 的 float4 數（見 `JellyfishBodyShader` 的 `Jelly`）。
    static let stride = 10 + nodes

    private struct Body {
        var position = SIMD2<Float>(), velocity = SIMD2<Float>()
        var heading: Float = 0
        /// 大鼓給的收縮指令、傘蓋跟上的程度、傘緣慢一步的程度。
        var drive: Float = 0, squeeze: Float = 0, margin: Float = 0
        var spark = BeatPulse()
    }

    /// 被推出去的渦環。
    struct Ring {
        var origin = SIMD2<Float>()
        var heading: Float = 0, pitch: Float = 0, size: Float = 0, age: Float = 0, strength: Float = 0, seed: Float = 0
    }

    private var bodies = [Body](repeating: Body(), count: animals.count)
    private var spine = [SIMD2<Float>](repeating: .zero, count: animals.count * nodes)
    /// 傘緣的收縮沿著觸手往下傳。
    private var pinch = [Float](repeating: 0, count: animals.count * nodes)
    private var bands = [Float](repeating: 0, count: animals.count * rimBands)
    private let restSpine: [SIMD2<Float>]
    private(set) var rings = [Ring](repeating: Ring(), count: 4)
    private var nextRing = 0
    /// 海雪漂流的距離（每 4 個單位循環一次）。
    private(set) var drift: Float = 0
    /// 0 正在游…1 靜止姿勢。
    private(set) var settle: Float = 1
    private(set) var tension: Float = 0
    /// 鯨魚經過時水母退到背景（1 平常）。
    private var presence: Float = 1
    /// 交給 shader 的資料。
    private(set) var packed = [SIMD4<Float>](repeating: .zero, count: animals.count * stride)

    init() {
        restSpine = Self.animals.flatMap(Self.restingSpine)
        reset()
    }

    var isSettled: Bool { settle >= 1 }

    /// 1 正在游…0 靜止；所有會動的效果都乘上它。
    var motion: Float { 1 - settle * settle * (3 - 2 * settle) }

    private static func axis(_ heading: Float) -> SIMD2<Float> { SIMD2(sin(heading), cos(heading)) }

    /// 觸手靜止時的中線：先順著傘軸，再慢慢轉向水流，帶一點 S 形。
    private static func restingSpine(_ animal: Animal) -> [SIMD2<Float>] {
        var point = animal.home - axis(animal.heading) * animal.size * 0.15
        let back = -axis(animal.heading), segment = animal.reach / Float(nodes - 1)
        return (0..<nodes).map { index in
            defer {
                let t = Float(index) / Float(nodes - 1)
                let blend = min(1, t * 1.7)
                var direction = simd_normalize(back + (simd_normalize(animal.stream) - back) * blend)
                let bend = 0.42 * sin(t * 6.4 + animal.seed * 6.28) * t.squareRoot()
                direction = SIMD2(direction.x * cos(bend) - direction.y * sin(bend), direction.x * sin(bend) + direction.y * cos(bend))
                point += direction * segment
            }
            return point
        }
    }

    /// 把模擬放回靜止姿勢。
    private mutating func reset() {
        var i = 0
        while i < bodies.count {
            bodies[i] = Body(position: Self.animals[i].home, heading: Self.animals[i].heading)
            i += 1
        }
        i = 0
        while i < spine.count { spine[i] = restSpine[i]; pinch[i] = 0; i += 1 }
        i = 0
        while i < bands.count { bands[i] = 0; i += 1 }
        i = 0
        while i < rings.count { rings[i] = Ring(); i += 1 }
        drift = 0
        tension = 0
        presence = 1
        pack(phase: .zero)
    }

    mutating func update(beat: BeatField, values: [Float], amount: Float) {
        let dt = beat.dt
        if beat.activity >= 0.5 {
            settle = max(0, settle - dt / 0.7)
        } else if settle < 1 {
            settle = min(1, settle + dt / 1.9)
            if settle > 0.9995 { settle = 1 }
        }
        if settle >= 1 {
            reset()
            return
        }
        tension = approach(tension, beat.tension, dt: dt, attack: 0.12, release: 0.05)
        drift = (drift + dt * beat.activity * (0.022 + 0.02 * beat.energy) * (1 - 0.8 * tension)).truncatingRemainder(dividingBy: 4)

        strike(beat, amount: amount)
        let steps = max(1, Int((dt / 0.0175).rounded(.up))), h = dt / Float(steps)
        var step = 0
        while step < steps { advance(beat, h); step += 1 }
        listen(values, dt: dt, amount: amount)
        let age = beat.drop.age
        presence = 1 - 0.62 * beat.drop.strength * simd_smoothstep(0.15, 0.5, age) * (1 - simd_smoothstep(1.45, 2.2, age)) * motion
        pack(phase: SIMD2(Float(beat.angle(0.9)), Float(beat.angle(0.23))))
    }

    private mutating func strike(_ beat: BeatField, amount: Float) {
        let blast = beat.dropHit?.strength ?? 0
        if let kick = beat.kickHit {
            let power = max(blast * 1.25, kick.strength * (1 - 0.75 * tension)) * min(1.25, 0.55 + 0.45 * amount)
            var i = 0
            while i < bodies.count {
                let animal = Self.animals[i]
                // 主角每一下都全力，其他的輪流出力，整群才不會像同一個齒輪。
                let turn = (kick.seed * 3 + animal.seed * 2).truncatingRemainder(dividingBy: 1)
                let effort = i == Self.hero ? power : power * (0.45 + 0.55 * turn)
                // 輕的一下只讓傘緣微微一收。
                bodies[i].drive = max(bodies[i].drive, effort * (0.45 + 0.55 * min(1, effort)))
                let push = effort * (0.55 + 0.55 * (animal.size / 0.232)) * (1 - 0.5 * bodies[i].squeeze)
                bodies[i].velocity += Self.axis(bodies[i].heading) * push
                if blast > 0 { bodies[i].velocity += (animal.home - bodies[i].position) * 2.2 * blast }
                i += 1
            }
            if power > 0.45 {
                launch(Self.hero, power: power, seed: kick.seed)
                if kick.seed > 0.5 { launch(1, power: power * 0.8, seed: kick.seed) }
            }
        }
        if let snap = beat.snapHit, snap.strength > 0.3 {
            // 主角佔一半，其餘依種子輪流。
            let pick = snap.seed < 0.5 ? Self.hero : [0, 1, 4, 1][min(3, Int((snap.seed - 0.5) * 8))]
            if bodies[pick].spark.age > 0.12 || bodies[pick].spark.strength < snap.strength {
                bodies[pick].spark = BeatPulse(age: 0, strength: snap.strength, seed: snap.seed)
            }
        }
    }

    private mutating func launch(_ index: Int, power: Float, seed: Float) {
        let body = bodies[index], animal = Self.animals[index]
        rings[nextRing] = Ring(origin: body.position - Self.axis(body.heading) * animal.size * 0.25, heading: body.heading, pitch: animal.pitch,
                               size: animal.size, age: 0, strength: min(1.2, power), seed: seed)
        nextRing = (nextRing + 1) % rings.count
    }

    private mutating func advance(_ beat: BeatField, _ dt: Float) {
        var r = 0
        while r < rings.count {
            if rings[r].strength > 0 {
                rings[r].age += dt
                if rings[r].age > 1.4 { rings[r].strength = 0 }
            }
            r += 1
        }
        let calm = 1 - 0.85 * tension
        var i = 0
        while i < bodies.count {
            let animal = Self.animals[i], phase = Double(animal.seed) * 6.283
            var body = bodies[i]
            // 兩個互質的慢波：沒有看得出來的循環。
            let wander = SIMD2(beat.wave(0.19, phase) + 0.6 * beat.wave(0.31, phase * 2.3), beat.wave(0.23, phase * 1.7) + 0.6 * beat.wave(0.37, phase * 3.1))
            var goal = animal.home + wander * SIMD2(0.030, 0.018) * (0.5 + animal.depth) - SIMD2(0, 0.045)
            let gathered = SIMD2<Float>(0.12, 0.03) + (animal.home - SIMD2(0.12, 0.03)) * 0.60
            goal += (gathered - goal) * tension
            let pull: Float = 17 * (1 - 0.7 * tension), drag: Float = 4.2
            body.velocity += ((goal - body.position) * pull - body.velocity * drag) * dt
            body.position += body.velocity * dt
            let lean = min(0.35, max(-0.35, body.velocity.x * 0.35)) + 0.10 * beat.wave(0.27, phase * 1.3)
            body.heading += (animal.heading + lean * calm - body.heading) * (1 - exp(-dt * 2.4))

            let wave = max(0, beat.wave(1.15 + 0.35 * Double(animal.seed), phase))
            let idle = 0.30 * wave * wave * calm + 0.25 * tension
            body.drive *= exp(-dt / 0.085)
            let target = max(body.drive, idle)
            body.squeeze += (target - body.squeeze) * (1 - exp(-dt / (target > body.squeeze ? 0.030 : 0.17)))
            body.margin += (body.squeeze - body.margin) * (1 - exp(-dt / 0.07))
            if body.spark.strength > 0 {
                body.spark.age += dt
                if body.spark.age > 0.8 { body.spark = BeatPulse() }
            }
            bodies[i] = body
            trail(i, beat, dt, calm: calm)
            i += 1
        }
    }

    /// 觸手的中線：水的阻力遠大於慣性，節點留在原處，直到被前一節拖走。
    private mutating func trail(_ index: Int, _ beat: BeatField, _ dt: Float, calm: Float) {
        let animal = Self.animals[index], body = bodies[index], base = index * Self.nodes
        let segment = animal.reach / Float(Self.nodes - 1), back = -Self.axis(body.heading)
        let flow = simd_normalize(animal.stream) * (0.10 + 0.05 * animal.size / 0.232)
        let sway = SIMD2(-animal.stream.y, animal.stream.x) * 0.05 * beat.wave(0.42, Double(animal.seed) * 9) * calm
        spine[base] = body.position + back * animal.size * 0.15
        pinch[base] += (body.margin - pinch[base]) * (1 - exp(-dt / 0.05))
        var direction = back, n = 1
        while n < Self.nodes {
            let t = Float(n) / Float(Self.nodes - 1)
            var point = spine[base + n]
            point += (flow + sway * t) * dt
            // 不讓尾端碰到下緣。
            if point.y < -0.36 { point.y += (-0.36 - point.y) * (1 - exp(-dt * 3)) }
            let stiff = 1 - exp(-dt * 16 * exp(-Float(n) * 0.42))
            point += (spine[base + n - 1] + direction * segment - point) * stiff
            var delta = point - spine[base + n - 1]
            let length = simd_length(delta)
            if length > 1e-5 {
                delta /= length
                point = spine[base + n - 1] + delta * min(segment * 1.12, max(segment * 0.78, length))
                direction = delta
            }
            spine[base + n] = point
            pinch[base + n] += (pinch[base + n - 1] - pinch[base + n]) * (1 - exp(-dt / 0.036))
            n += 1
        }
    }

    private mutating func listen(_ values: [Float], dt: Float, amount: Float) {
        var i = 0
        while i < Self.animals.count {
            let animal = Self.animals[i]
            var b = 0
            while b < Self.rimBands {
                let at = animal.low + (animal.high - animal.low) * (Float(b) + 0.5) / Float(Self.rimBands)
                let level = pow(BeatField.sample(values, at: at), 1.5)
                let index = i * Self.rimBands + b
                bands[index] = approach(bands[index], level, dt: dt, attack: 0.012, release: 0.11)
                b += 1
            }
            i += 1
        }
    }

    /// 混合模擬與靜止姿勢，寫進 `packed`。
    private mutating func pack(phase: SIMD2<Float>) {
        let live = motion, rest = 1 - live
        var i = 0
        while i < bodies.count {
            let animal = Self.animals[i], body = bodies[i]
            let start = i * Self.stride, bandBase = i * Self.rimBands, nodeBase = i * Self.nodes
            let position = body.position * live + animal.home * rest
            var mean: Float = 0, b = 0
            while b < Self.rimBands {
                // 靜止時留一點柔和的自體發光。
                bands[bandBase + b] = min(1, bands[bandBase + b])
                mean += bands[bandBase + b]
                b += 1
            }
            mean = mean / Float(Self.rimBands) * live
            packed[start] = SIMD4(position.x, position.y, animal.size, animal.depth)
            packed[start + 1] = SIMD4(body.heading * live + animal.heading * rest, animal.pitch, animal.seed * 6.28, body.squeeze * live + 0.10 * rest)
            packed[start + 2] = SIMD4(body.margin * live + 0.10 * rest, mean, animal.hue, animal.seed)
            packed[start + 3] = SIMD4(phase.x, phase.y, live, animal.reach)
            packed[start + 4] = SIMD4(body.spark.age, body.spark.strength * live, body.spark.seed, Float(animal.tentacles))
            packed[start + 5] = SIMD4(1 - 0.62 * tension * live, presence, 0, 0)
            b = 0
            while b < 4 {
                let at = bandBase + b * 4
                let quad = SIMD4<Float>(bands[at], bands[at + 1], bands[at + 2], bands[at + 3])
                packed[start + 6 + b] = quad * live
                b += 1
            }
            var n = 0
            while n < Self.nodes {
                let moving: SIMD2<Float> = spine[nodeBase + n] * live, still: SIMD2<Float> = restSpine[nodeBase + n] * rest
                let point = moving + still
                packed[start + 10 + n] = SIMD4(point.x, point.y, pinch[nodeBase + n] * live, 0)
                n += 1
            }
            i += 1
        }
    }

    /// 主角目前的位置（爆點的波前由這裡出發）。
    var heart: SIMD2<Float> {
        let live = motion
        return bodies[Self.hero].position * live + Self.animals[Self.hero].home * (1 - live)
    }
}
