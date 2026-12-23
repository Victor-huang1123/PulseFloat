import PulseFloatCore
import simd

/// 直條自己的起音紀錄。`BeatPulse.lowness` 看的是當下低頻的總量，貝斯一直響時連 hi-hat 都會被當成大鼓；
/// 這裡改看「這一刻哪些柱子往上跳」，波才會從真正發聲的位置出發。
struct BarsPulse: Equatable {
    var age: Float
    var strength: Float
    /// 1 是大鼓（掃過全寬）、0 是其他起音（在 origin 附近盪開）。
    var kick: Float = 0
    /// 往上跳的柱子的重心 0...1。
    var origin: Float = 0.8
    /// 起音後的下一幀才判定（第一幀頻譜還沒長起來）。
    var isReady = false
}

/// 從柱高的變化找出起音的位置。
struct BarsOnsetLocator {
    private var slow: [Float] = []
    private var low: Float = 0
    private var high: Float = 0
    private var total: Float = 0
    private var moment: Float = 0

    mutating func update(_ values: [Float], dt: Float) {
        let count = values.count
        if slow.count != count { slow = values }
        guard count > 0, dt > 0 else { return }
        low = 0; high = 0; total = 0; moment = 0
        let follow = 1 - exp(-dt / 0.1)
        var lows: Float = 0, highs: Float = 0, index = 0
        while index < count {
            let x = (Float(index) + 0.5) / Float(count)
            let rise = max(0, values[index] - slow[index])
            slow[index] += (values[index] - slow[index]) * follow
            total += rise
            moment += rise * x
            if x < 0.3 { low += rise; lows += 1 } else if x > 0.6 { high += rise; highs += 1 }
            index += 1
        }
        low /= max(1, lows)
        high /= max(1, highs)
        total /= Float(count)
        moment /= Float(count)
    }

    /// 依目前的上升分布判定這次起音的種類、位置與份量。
    func resolve(_ pulse: inout BarsPulse) {
        pulse.isReady = true
        pulse.kick = BarsWave.smooth(0.008, 0.045, low) * BarsWave.smooth(0.08, 0.28, low / max(1e-4, low + high))
        pulse.origin = total > 1e-4 ? min(0.96, max(0.04, moment / total)) : 0.8
        pulse.strength *= 0.3 + 0.7 * BarsWave.smooth(0.002, 0.03, total)
    }
}

/// 一次起音在直條上推出的行進波。位置都是 0...1（最左柱到最右柱）。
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
        let kick = pulse.kick, duration = 0.42 + 0.26 * kick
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
