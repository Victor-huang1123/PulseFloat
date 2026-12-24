import Foundation
import simd

/// 一尾錦鯉的花色、體型與靜止時的姿勢；位置以池子的比例表示（x 為寬的比例）。
struct KoiBreed {
    enum Pattern: Float { case kohaku = 0, sanke, showa, ogon, asagi, tancho, utsuri }
    let pattern: Pattern
    let length: Float
    let depth: Float
    let seed: Float
    let home: SIMD2<Float>
    let heading: Float
    /// 靜止時身體的彎曲（弧度，頭到尾的總轉角）與擺動相位。
    let bend: Float
    let phase: Float

    /// 由深到淺，也是繪製的順序；最後一尾是化龍的黃金。
    static let school: [KoiBreed] = [
        KoiBreed(pattern: .kohaku, length: 32, depth: 0.95, seed: 0.62, home: SIMD2(0.735, 0.800), heading: 2.95, bend: -0.55, phase: 0.4),
        KoiBreed(pattern: .asagi, length: 37, depth: 0.80, seed: 0.27, home: SIMD2(0.170, 0.420), heading: -0.95, bend: 0.75, phase: 2.0),
        KoiBreed(pattern: .utsuri, length: 35, depth: 0.70, seed: 0.81, home: SIMD2(0.860, 0.560), heading: 1.95, bend: 0.60, phase: 1.1),
        KoiBreed(pattern: .showa, length: 42, depth: 0.55, seed: 0.13, home: SIMD2(0.330, 0.790), heading: 0.12, bend: 0.50, phase: 3.1),
        KoiBreed(pattern: .tancho, length: 38, depth: 0.40, seed: 0.45, home: SIMD2(0.480, 0.215), heading: 0.10, bend: -0.60, phase: 0.2),
        KoiBreed(pattern: .sanke, length: 42, depth: 0.30, seed: 0.72, home: SIMD2(0.590, 0.640), heading: 2.70, bend: 0.70, phase: 1.7),
        KoiBreed(pattern: .kohaku, length: 46, depth: 0.18, seed: 0.35, home: SIMD2(0.290, 0.300), heading: 0.42, bend: -0.65, phase: 2.6),
        KoiBreed(pattern: .ogon, length: 49, depth: 0.05, seed: 0.09, home: SIMD2(0.430, 0.530), heading: -0.38, bend: 0.72, phase: 0.9)
    ]
    static let hero = school.count - 1
}

/// 一尾魚的運動狀態。脊椎由位置、方向、彎曲與擺動相位直接算出，不累積歷史，所以收斂後逐位元相同。
struct KoiFishState {
    static let joints = 14

    var position = SIMD2<Float>.zero
    var heading: Float = 0
    var speed: Float = 0
    /// 轉向的角速度（弧度／秒）。
    var turn: Float = 0
    /// 尾巴的擺動相位與幅度。
    var phase: Float = 0
    var swing: Float = 0
    /// 身體的彎曲；急轉時像 C 字。
    var bend: Float = 0
    /// 受驚後暫時不再受驚的秒數。
    var wary: Float = 0
    /// 0 自由游動、1 靜止的姿勢。
    var pose: Float = 1
    /// 胸鰭張開的角度。
    var fin: Float = 0.9
    /// 游回原位的進度 0...1；nil 表示自由游動。
    var homing: Float? = 1
    /// 游回原位的起點：位置與速度。
    var origin = SIMD2<Float>.zero
    var launch = SIMD2<Float>.zero

    var direction: SIMD2<Float> { SIMD2(cos(heading), sin(heading)) }
    /// 胸鰭划水的角度：尾巴擺兩下才划一下，左右相反。
    var scull: Float { sin(phase * 0.5 + 1.2) * 0.16 * (1 - pose) }

    mutating func settle(_ breed: KoiBreed, world: SIMD2<Float>) {
        position = breed.home * world
        heading = breed.heading
        speed = 0
        turn = 0
        phase = 0
        swing = 0
        bend = 0
        wary = 0
        pose = 1
        fin = 0.9
        homing = 1
    }

    /// 寫入脊椎：xy 與由頭往尾的方向。s 由 −0.06 到 1.40，以體長為 1；位置在 s = 0.36。
    func spine(_ breed: KoiBreed, length: Float, into out: inout [SIMD4<Float>], at base: Int) {
        let step = 1.46 / Float(Self.joints - 1)
        let bent = bend + (breed.bend - bend) * pose
        func angle(_ s: Float) -> Float {
            let reach = max(0, s + 0.02)
            // 擺動由頭往尾傳，幅度越往後越大；尾鰭又比身體慢半拍。
            let wave = swing * (0.10 + 0.95 * reach * reach) * sin(phase - s * 4.6)
            let calm = 0.42 * (0.10 + 0.95 * reach * reach) * sin(breed.phase - s * 4.6)
            return heading + .pi + bent * (s - 0.36) + wave + (calm - wave) * pose
        }
        func place(_ index: Int, _ point: SIMD2<Float>, _ angle: Float) {
            out[base + index] = SIMD4(point.x, point.y, cos(angle), sin(angle))
        }
        // 由重心（第 4 節，s ≈ 0.39）往兩端積分。
        let middle = 4
        var point = position, index = middle
        place(middle, point, angle(-0.06 + step * Float(middle)))
        while index < Self.joints - 1 {
            let a = angle(-0.06 + step * (Float(index) + 0.5))
            point += SIMD2(cos(a), sin(a)) * step * length
            index += 1
            place(index, point, angle(-0.06 + step * Float(index)))
        }
        point = position
        index = middle
        while index > 0 {
            let a = angle(-0.06 + step * (Float(index) - 0.5))
            point -= SIMD2(cos(a), sin(a)) * step * length
            index -= 1
            place(index, point, angle(-0.06 + step * Float(index)))
        }
    }

    /// 開始游回原位。
    mutating func goHome() {
        homing = 0
        origin = position
        launch = direction * max(12, min(110, speed))
    }

    /// 沿著一條平滑的曲線滑回原位，到達時正好是靜止的姿勢；duration 秒後結束。
    mutating func glide(_ breed: KoiBreed, world: SIMD2<Float>, dt: Float, duration: Float) {
        guard let progress = homing, progress < 1 else { return }
        let next = progress + dt / duration
        if next >= 1 {
            settle(breed, world: world)
            return
        }
        homing = next
        let goal = breed.home * world, distance = simd_length(goal - origin)
        // 先快後慢：u 是沿曲線的參數。
        let u = 1 - (1 - next) * (1 - next), v = 1 - u
        let a = launch * duration * 0.5, b = SIMD2(cos(breed.heading), sin(breed.heading)) * max(24, min(130, distance * 0.9))
        let u2 = u * u, u3 = u2 * u
        let place = origin * (2 * u3 - 3 * u2 + 1) + a * (u3 - 2 * u2 + u) + goal * (3 * u2 - 2 * u3) + b * (u3 - u2)
        let slope = (origin - goal) * (6 * u2 - 6 * u) + a * (3 * u2 - 4 * u + 1) + b * (3 * u2 - 2 * u)
        let moved = simd_length(place - position)
        position = place
        let previous = heading
        if simd_length(slope) > 1 { steer(toward: atan2(slope.y, slope.x), rate: 9, dt: dt) }
        // 最後一段把方向交給靜止的姿勢。
        let ending = Self.smooth(0.72, 1, next)
        heading += Self.wrap(breed.heading - heading) * ending * min(1, dt * 14)
        if v < 0.02 { heading = breed.heading - Self.wrap(breed.heading - heading) * (1 - ending) }
        speed = dt > 0 ? moved / dt : 0
        turn = dt > 0 ? Self.wrap(heading - previous) / dt : 0
        bend += (max(-0.9, min(0.9, -turn * 0.24)) - bend) * (1 - exp(-dt / 0.12))
        beatTail(length: breed.length, dt: dt)
        pose = max(pose, Self.smooth(0.45, 1, next))
        fin += (0.9 - fin) * min(1, dt * 3)
        wary = 0
    }

    mutating func steer(toward target: Float, rate: Float, dt: Float) {
        let error = Self.wrap(target - heading)
        heading = Self.wrap(heading + max(-rate * dt, min(rate * dt, error * (1 - exp(-dt * rate)))))
    }

    /// 游得越快，尾巴擺得越快；滑行時幅度小。
    mutating func beatTail(length: Float, dt: Float) {
        let rate = 3.6 + min(260, speed) / length * 6.4
        // 胸鰭用一半的相位，所以兩圈才歸零。
        phase = (phase + rate * dt).truncatingRemainder(dividingBy: 4 * .pi)
        let target = min(0.62, 0.20 + speed / length * 0.13)
        swing += (target - swing) * (1 - exp(-dt / 0.10))
    }

    static func wrap(_ angle: Float) -> Float { angle - 2 * .pi * ((angle + .pi) / (2 * .pi)).rounded(.down) }

    static func smooth(_ low: Float, _ high: Float, _ value: Float) -> Float {
        let t = min(1, max(0, (value - low) / (high - low)))
        return t * t * (3 - 2 * t)
    }
}
