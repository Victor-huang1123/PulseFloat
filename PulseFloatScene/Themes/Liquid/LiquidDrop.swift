import PulseFloatCore
import simd

/// 液態金屬的爆點：張力把所有液滴收成一顆屏息的圓球，爆點那一幀圓球砸成一池水銀，竄起一頂王冠。
///
/// 分鏡（秒）：0...0.15 圓球壓扁、視角抬高；0.05...0.4 王冠升起、指狀水柱伸長；0.25...1.35 水珠被甩出去，
/// 0.6 前後幾乎停在空中；0.95...1.5 中央回彈的水柱；1.35...2.2 整池分裂成平常那一排液滴。
/// 全部是 `drop.age` 的解析函數：不論何時被打斷都會演完並接回 `LiquidPool`（它在背後照常前進）。
struct LiquidDrop {
    /// 與 MSL 的 `LiquidCrown` 逐位元相同。
    struct Crown: BitwiseCopyable {
        var camera = SIMD4<Float>(0, 1, 0, 0), pool = SIMD4<Float>(), wall = SIMD4<Float>(), finger = SIMD4<Float>()
        var jet = SIMD4<Float>(), wave = SIMD4<Float>(), kick0 = SIMD4<Float>(), kick1 = SIMD4<Float>()
    }

    static let fingerLimit = 20
    /// 王冠底部（水池液面）的高度；左右放寬的比例讓它更適合扁長的視窗。
    static let level: Float = -0.262
    static let stretch: Float = 1.22
    /// 這之後畫面交還給平常的 shader。
    static let end: Float = 2.24

    /// 平滑後的張力；爆點時由 `held` 接手。
    private(set) var tension: Float = 0
    private(set) var age: Float = 0
    private(set) var strength: Float = 0
    private(set) var seed: Float = 0
    private var amount: Float = 1

    var isSettled: Bool { tension == 0 && strength == 0 }
    /// 需要王冠 shader 的時段。
    var isActive: Bool { strength > 0 && age < Self.end }

    mutating func update(beat: BeatField, amount: Float) {
        self.amount = amount
        (age, strength, seed) = (beat.drop.age, beat.drop.strength, beat.drop.seed)
        if beat.dropHit != nil { tension = 0 }
        tension = approach(tension, beat.tension, dt: beat.dt, attack: 0.35, release: 0.45, snap: 2e-3)
    }

    // MARK: - 液滴

    /// 收斂的程度 0...1：先慢後快再穩住。
    var gather: Float { Self.smooth(tension) }
    /// 交還給平常的 shader 之後，王冠 shader 沒有的毛細波與寬的融合由 0 漸漸回來；平常是 1。
    var landed: Float { strength > 0 ? Self.ramp(age, Self.end, 2.4) : 1 }
    /// 平常的晃動、漣漪、燈光擺動還剩多少。
    var calm: Float { isActive ? 0 : (1 - gather) * landed }

    /// 依張力或爆點的進度調整一顆液滴的位置、半徑與橢圓；半徑為 0 表示看不見。
    func place(_ body: LiquidPool.Body, index: Int, beat: BeatField) -> (position: SIMD2<Float>, radius: Float, wobble: SIMD2<Float>) {
        if isActive { return emerge(body, index: index) }
        let g = gather
        guard g > 0 else { return (body.position, body.radius, body.wobble) }
        let inside = ball(beat)
        if index == LiquidPool.main {
            let radius = body.radius + (inside.radius - body.radius) * g
            return (body.position * (1 - g) + inside.position * g, radius, body.wobble * (1 - 0.92 * g))
        }
        // 併入圓球之後藏在赤道內側，只在自己那段頻率響的時候把表面頂起一點點：左低右高，仍然看得到音樂。
        let across = (Float(index) - 4.5) / 3.5
        let radius = body.radius + (0.074 - body.radius) * g
        let depth = inside.radius - radius - 0.018 + 0.028 * body.level
        let angle = across * 1.25
        let hidden = inside.position + SIMD2(sin(angle), (index % 2 == 0 ? 0.55 : -0.55) * cos(angle)) * depth
        return (body.position * (1 - g) + hidden * g, radius, body.wobble * (1 - g))
    }

    /// 張力滿時的圓球：跟著低音極輕微地呼吸，隨音量微微震顫。
    private func ball(_ beat: BeatField) -> (position: SIMD2<Float>, radius: Float) {
        let shiver = 0.0022 * tension * tension * beat.level
        return (SIMD2(beat.wave(41) * shiver, 0.01 + beat.wave(53, 1.1) * shiver), 0.286 + 0.010 * beat.bass + 0.012 * beat.kick)
    }

    /// 爆點期間：圓球砸進水池，最後每顆液滴由水池裡長回自己的位置。
    private func emerge(_ body: LiquidPool.Body, index: Int) -> (position: SIMD2<Float>, radius: Float, wobble: SIMD2<Float>) {
        if age < 0.17 {
            guard index == LiquidPool.main else { return (.zero, 0, .zero) }
            let u = age / 0.17
            return (SIMD2(0, 0.01 - 0.25 * u.squareRoot()), 0.286 * (1 - u * u), SIMD2(0.20 + 0.14 * u, 0))
        }
        // 水池收成一條水銀繩，繩子像真的液柱一樣斷成一顆顆珠子：珠子坐在繩子上長大，再彈回自己的位置。
        let start = 1.44 + 0.030 * abs(Float(index) - 3.5), u = (age - start) / 0.62
        guard u > 0 else { return (.zero, 0, .zero) }
        let settle = Self.smooth((u - 0.35) / 0.55), ring = exp(-4 * u) * sin(15 * u)
        let position = SIMD2(body.position.x, rope + (body.position.y - rope) * settle)
        return (position, body.radius * pow(Self.smooth(u / 0.80), 0.55), body.wobble * settle + SIMD2(0.30 * ring * (1 - settle), 0))
    }

    /// 水池中心的高度：收成繩子之後升回畫面中央。
    private var rope: Float { Self.level + (0.005 - Self.level) * Self.ramp(age, 1.42, 1.86) }

    // MARK: - 水珠

    static let droplets = 19

    /// 第 index 顆被甩出去的水珠：位置（z 朝向觀看者）、半徑、速度方向的拉長；看不見時半徑為 0。
    func droplet(_ index: Int) -> (position: SIMD3<Float>, radius: Float, stretch: SIMD2<Float>) {
        let i = Float(index), n = Float(Self.droplets)
        if index == Self.droplets - 1 { return pearl }
        let a = Self.random(i, seed), b = Self.random(i + 40, seed), c = Self.random(i + 80, seed)
        let launch = 0.17 + 0.13 * a, landing = 1.22 + 0.24 * b, hang: Float = 0.62
        guard age > launch, age < landing else { return (.zero, 0, .zero) }
        // 高速攝影的慢動作：0.6 秒前後時間幾乎停住。
        let s = age < hang ? (age - hang) / (hang - launch) : (age - hang) / (landing - hang)
        let u = 0.5 + 0.5 * (0.16 * s + 0.84 * s * s * s)
        // 左右均勻分到整個寬度，前後交錯。
        let even = (i + 0.5 + 0.7 * (c - 0.5)) / (n - 1) * 2 - 1
        let across = even * (1.45 - 0.45 * abs(even))
        let far = across * 1.13, side: Float = index % 2 == 0 ? 1 : -1
        let from = SIMD3(0.48 * across + 0.16 * (across < 0 ? -1 : 1), Self.level + 0.20, side * 0.24 * (1 - across * across).squareRoot())
        let to = SIMD3(far, Self.level, side * 0.16 * (1 - across * across))
        let top = (0.10 + 0.27 * b + 0.03 * a - 0.04 * abs(across)) * power
        let lift = max(0.08, top - 0.5 * (from.y + to.y))
        // 橫向先快後慢（空氣阻力）：停在空中時已經鋪滿整個寬度。
        let wide = 1 - (1 - u) * (1 - u) * (1 - u)
        let position = SIMD3(from.x + (to.x - from.x) * wide, from.y + (to.y - from.y) * u + 4 * lift * u * (1 - u), from.z + (to.z - from.z) * u)
        let velocity = SIMD2(to.x - from.x, to.y - from.y + 4 * lift * (1 - 2 * u)) * (0.16 + 2.52 * s * s)
        let size = (0.019 + 0.030 * a * a + (index % 4 == 1 ? 0.016 : 0)) * Self.smooth((age - launch) / 0.08) * (1 - Self.smooth((age - landing + 0.05) / 0.05))
        let speed = max(1e-4, simd_length(velocity))
        // 剛離開時被拉長，停在空中時是微微晃動的圓珠。
        let ring = 0.10 * sin(age * 17 + 9 * c) * exp(-1.6 * (age - launch))
        let double = SIMD2(velocity.x * velocity.x - velocity.y * velocity.y, 2 * velocity.x * velocity.y) / (speed * speed)
        return (position, size, double * (min(0.26, 0.09 * speed) + ring))
    }

    /// 中央水柱頂端拋出的一顆大珠。
    private var pearl: (position: SIMD3<Float>, radius: Float, stretch: SIMD2<Float>) {
        let u = (age - 0.95) / 0.54
        guard u > 0, u < 1 else { return (.zero, 0, .zero) }
        let y = Self.level + 0.02 + 4 * 0.58 * power * u * (1 - u)
        return (SIMD3(0, y, 0), 0.043 * Self.smooth(u / 0.2) * (1 - Self.smooth((u - 0.9) / 0.1)), SIMD2(-0.16 * (1 - 2 * u) * (1 - 2 * u), 0))
    }

    // MARK: - 王冠

    /// 高度隨強度與動態效果；上緣不能碰到視窗。
    private var power: Float { min(1.06, (0.72 + 0.28 * strength) * (0.90 + 0.10 * amount)) }
    /// 每次 14...19 根手指。
    var fingers: Int { 14 + Int(seed * 5.99) }

    func crown(beat: BeatField) -> Crown {
        var crown = Crown()
        let t = age, back = 1 - Self.ramp(t, 1.36, 2.16)
        let pitch = 0.37 * Self.ramp(t, 0, 0.24) * back
        crown.camera = SIMD4(sin(pitch), cos(pitch), rope, 0.075 - 0.045 * Self.ramp(t, 1.5, 2.0))
        // 水池：往兩側攤開，最後變薄、分裂。
        let open = 1 - exp(-t / 0.13)
        let narrow = Self.ramp(t, 1.24, 1.66), thin = Self.ramp(t, 1.66, 2.14)
        crown.pool = SIMD4(0.16 + 0.98 * open - 0.04 * narrow, (0.12 + 0.33 * open) * (1 - narrow) + 0.034 * narrow, 0.036 * min(1, t / 0.05) * (1 - thin) - 0.05 * thin, 1 - narrow)
        // 王冠：竄起、停住、張開著坐回水裡。
        let up = 1 - exp(-max(0, t - 0.02) / 0.085), down = Self.ramp(t, 0.74, 1.16)
        let height = 0.300 * power * up * (1 - down)
        let radius = 0.20 + 0.23 * (1 - exp(-t / 0.20)) + 0.05 * t + 0.10 * down
        crown.wall = SIMD4(radius, height, (0.10 + 0.13 * Self.smooth(t / 0.7)) * (1 - down), 0.0105 + 0.010 * down)
        let reach = 0.145 * (1 - exp(-max(0, t - 0.10) / 0.11)) * (1 - 0.55 * Self.ramp(t, 0.45, 0.95)) * (1 - down)
        crown.finger = SIMD4(Float(fingers), reach * power * (1 + 0.20 * beat.kick), 0.0125, Self.stretch)
        // 中央回彈的水柱。
        let j = (t - 0.86) / 0.58, jet = j > 0 && j < 1 ? sin(.pi * pow(j, 0.8)) : 0
        crown.jet = SIMD4(0.44 * power * jet, 0.026 + 0.016 * (1 - jet), jet, seed * 2 * .pi)
        // 王冠底部往外跑的一圈浪，加上最近兩下大鼓的漣漪。
        crown.wave = SIMD4(radius + 0.62 * t, 0.030 * exp(-1.9 * t), 24, 0.0045 * Self.ramp(t, 0.5, 1.1))
        var index = 0, first = BeatPulse(), second = BeatPulse()
        while index < beat.kicks.slots.count {
            let kick = beat.kicks.slots[index]
            if kick.strength > 0, kick.age < 1, kick.age < t - 0.02 {
                if first.strength == 0 || kick.age < first.age { (first, second) = (kick, first) } else if second.strength == 0 || kick.age < second.age { second = kick }
            }
            index += 1
        }
        crown.kick0 = Self.ring(first, amount: amount, phase: Float(beat.angle(2.6)))
        crown.kick1 = Self.ring(second, amount: amount, phase: 0)
        return crown
    }

    private static func ring(_ kick: BeatPulse, amount: Float, phase: Float) -> SIMD4<Float> {
        SIMD4(0.10 + 1.25 * kick.age, 0.019 * kick.strength * min(1.2, amount) * exp(-2.4 * kick.age), 30, phase)
    }

    /// 第 index 根手指：角度、長度倍率、外傾、尖端水珠的半徑。角度位置由左到右就是頻率，那一段響就伸長。
    func finger(_ index: Int, levels: (Float) -> Float) -> SIMD4<Float> {
        let i = Float(index), n = Float(fingers)
        let a = Self.random(i, seed), b = Self.random(i + 31, seed), c = Self.random(i + 67, seed)
        let angle = (i + 0.5 + 0.42 * (a - 0.5)) / n * 2 * .pi
        let level = levels(0.5 + 0.5 * cos(angle))
        return SIMD4(angle, 0.45 + 0.75 * b + 0.45 * level, 0.40 + 0.35 * c, 0.015 + 0.013 * c)
    }

    // MARK: - 工具

    static func smooth(_ x: Float) -> Float { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }
    static func ramp(_ x: Float, _ from: Float, _ to: Float) -> Float { smooth((x - from) / (to - from)) }
    private static func random(_ index: Float, _ seed: Float) -> Float {
        // seed 乘進每一項：第二次爆點的手指與水珠完全是另一種排法。
        let x = sin(index * 12.9898 + seed * 78.233) * 437.585
        return x - x.rounded(.down)
    }
}
