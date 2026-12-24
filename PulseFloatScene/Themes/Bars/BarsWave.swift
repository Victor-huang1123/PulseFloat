import PulseFloatCore
import simd

/// 一下大鼓（或很重的貝斯起音）在直條上推出的行進波，由最低音掃向最高音。位置是 0...1（最左柱到最右柱）。
///
/// 真正的大鼓：光沿著管子竄到頂、柱子抬起、把峰值帽拋起來，一路走到最右邊。
/// 貝斯起音：同樣的速度，但只照亮管底、像水面的漣漪，走到一半就散了。
struct BarsWave: Equatable {
    /// 波走完全程的時間（秒）。
    static let duration: Float = 0.74
    /// 光由管底竄到最高處的延遲（以橫向距離表示）：波前往後斜，柱頂在光到達時才被頂起。
    static let slant: Float = 0.055

    /// 波前的位置。
    var front: Float
    /// 亮度與抬升的幅度（已乘上跳動力度）。
    var light: Float
    var lift: Float
    /// 光能爬多高（最高柱高的倍數）。
    var climb: Float
    /// 波前前緣的寬度、後方柱子回彈的距離、光拖在後面的長度。前緣短、尾巴長，靜止的一格也看得出往哪裡走。
    var lead: Float
    var wake: Float
    var trail: Float

    /// 打下後 age 秒的波；已經走完或散掉時為 nil。
    init?(age: Float, strength: Float, amount: Float) {
        let front = Self.front(age), force = Self.force(strength)
        // 小的一下走不遠。
        let range = 0.5 + 1.2 * force, fade = 1 - Self.smooth(0.4 * range, range, front)
        guard strength > 0, age < Self.duration, fade > 0 else { return nil }
        self.front = front
        light = fade * (0.26 + 0.74 * force) * min(1.25, 0.35 + 0.65 * amount)
        lift = fade * (0.22 + 0.78 * force) * amount
        climb = 0.42 + 1.6 * force
        // 柔和模式的波比較寬、比較軟。
        let soft = 1 + 0.7 * max(0, 1 - amount)
        lead = 0.018 * soft
        wake = 0.062 * soft
        trail = (0.07 + 0.05 * force) * soft
    }

    /// 強度 0...1 → 0（貝斯起音，多半在 0.5 以下）...1（真正的大鼓）。
    static func force(_ strength: Float) -> Float { smooth(0.4, 0.9, strength) }

    /// 波前的位置：出發快、到尾端稍微放慢，看得出力道是從鼓點來的；眼睛仍跟得上。
    static func front(_ age: Float) -> Float {
        let left = 1 - min(1, max(0, age / duration))
        return -0.05 + 1.3 * (1 - left * left.squareRoot())
    }

    /// x 處的抬升：波前之前先微微下沉（預備），波前抬起，後方越過平衡點再收回（尾流）。
    func lift(at x: Float, delay: Float = 0) -> Float {
        let d = front - x - delay
        guard d > -8 * lead, d < 5 * wake else { return 0 }
        if d < 0 {
            let near = d / lead, dip = (d + 2.7 * lead) / (1.3 * lead)
            return lift * (exp(-near * near) - 0.2 * exp(-dip * dip))
        }
        let u = d / wake
        return lift * exp(-1.35 * u) * cos(2.3 * u)
    }

    static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }
}

/// 一下大鼓的紀錄：波由 `age` 決定，火花在波前經過時從峰值帽上拋出。
struct BarsKick {
    var age: Float = 0
    var strength: Float
    /// 還要拋出幾顆火花、下一顆在哪裡（0...1）。
    var embers = 0
    var nextEmber: Float = 0
}

/// 一下小鼓、拍手或 hi-hat：光只在柱頂和峰值帽上閃一下（像光掃過冰晶），不進到管子裡，不會和大鼓的波搶畫面。
struct BarsGlint {
    static let duration: Float = 0.32
    var age: Float = 0
    var strength: Float
    var seed: Float
    /// 出發的位置 0...1；要等一幀，頻譜長起來才知道是哪些柱子在跳。
    var origin: Float?

    /// 第 index 柱（位置 x）柱頂的亮度。每柱強弱不同，看起來才像晶體的反光。
    func light(at x: Float, index: Int) -> Float {
        guard let origin, age < Self.duration else { return 0 }
        let d = (x - origin) / (0.05 + 0.07 * strength + 0.4 * age)
        guard abs(d) < 2.6 else { return 0 }
        let grain = (Float(index) * 0.618_034 + seed).truncatingRemainder(dividingBy: 1)
        return strength * exp(-d * d - age / 0.075) * (0.25 + 0.75 * grain * grain)
    }
}

/// 找出高頻打擊從哪裡出發：這一刻往上跳的柱子（右側三分之二）的重心。
struct BarsOriginLocator {
    private var slow: [Float] = []
    private(set) var origin: Float = 0.8

    mutating func update(_ values: [Float], dt: Float) {
        let count = values.count
        if slow.count != count { slow = values }
        guard count > 0, dt > 0 else { return }
        let follow = 1 - exp(-dt / 0.1)
        var total: Float = 0, moment: Float = 0, index = 0
        while index < count {
            let x = (Float(index) + 0.5) / Float(count)
            let rise = max(0, values[index] - slow[index])
            slow[index] += (values[index] - slow[index]) * follow
            if x > 0.33 { total += rise; moment += rise * x }
            index += 1
        }
        origin = total > 1e-3 ? min(0.96, moment / total) : 0.8
    }
}
