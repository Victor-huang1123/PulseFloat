import PulseFloatCore
import simd

/// 一次打擊在直條上的紀錄。
struct BarsPulse: Equatable {
    var age: Float = 0
    var strength: Float
    /// true 是大鼓（從最低音端掃過全寬）、false 是高頻打擊（在 origin 附近盪開）。
    var isKick: Bool
    /// 出發的位置 0...1。
    var origin: Float
    /// 高頻打擊要等一幀，頻譜長起來才知道是哪些柱子在跳。
    var isReady: Bool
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

/// 一次打擊在直條上推出的行進波。位置都是 0...1（最左柱到最右柱）。
struct BarsWave: Equatable {
    /// 起點與目前離起點的距離。
    var origin: Float
    var radius: Float
    /// 亮度與抬升的幅度（已乘上動態強度）。
    var light: Float
    var lift: Float
    /// 波前前緣與後方尾流的寬度。
    var lead: Float
    var wake: Float
    /// 光從管底竄到管頂的延遲（以橫向距離表示）：波前因此往後斜，柱頂在光到達時才被頂起。
    var climb: Float { 2.3 * lead }

    /// 目前這個脈衝的波；還沒判定或已經走完時為 nil。
    static func make(_ pulse: BarsPulse, amount: Float) -> BarsWave? {
        let kick: Float = pulse.isKick ? 1 : 0, duration = 0.42 + 0.26 * kick
        guard pulse.isReady, pulse.strength > 0, pulse.age < duration else { return nil }
        // 出發快、到尾端放慢，看得出力道是從鼓點來的。
        let t = pulse.age / duration, eased = 1 - pow(1 - t, 1.9)
        let reach = 0.17 + 0.09 * pulse.strength
        let fade = (1 - 0.25 * t) * (1 - smooth(0.66, 1, t))
        let power = (0.35 + 0.65 * pulse.strength) * fade
        return BarsWave(origin: pulse.origin + (-0.05 - pulse.origin) * kick,
                        radius: eased * (reach + (1.22 - reach) * kick),
                        light: power * (0.5 + 0.6 * kick) * min(1.35, 0.3 + 0.7 * amount),
                        lift: power * (0.4 + 0.6 * kick) * amount,
                        lead: 0.014 + 0.014 * kick, wake: 0.045 + 0.095 * kick)
    }

    /// x 處的抬升：波前之前先微微下沉（預備），波前抬起，後方越過平衡點再收回（尾流）。
    func lift(at x: Float, delay: Float = 0) -> Float {
        let d = radius - abs(x - origin) - delay
        guard d > -8 * lead, d < 5 * wake else { return 0 }
        if d < 0 {
            let front = d / lead, dip = (d + 2.7 * lead) / (1.3 * lead)
            return lift * (exp(-front * front) - 0.24 * exp(-dip * dip))
        }
        let u = d / wake
        return lift * exp(-1.35 * u) * cos(2.3 * u)
    }

    static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }
}
