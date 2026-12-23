import PulseFloatCore
import simd

/// 主圖的 CPU 狀態：重新取樣過的即時頻譜、峰值、燈絲上奔跑的熱點，以及最近十二列歷史（環狀緩衝）。
/// 資料排列與 `HUDShaders` 相同：歷史 `rows` 列、即時、峰值、熱度。
struct HUDSpectrum {
    static let columns = 192
    static let rows = 12
    /// 每列歷史間隔（秒）。
    private static let interval: Float = 0.08

    /// 沿燈絲移動的一次撥弦：大鼓由低往高，高頻由高往低。
    private struct Pluck {
        var age: Float = 0
        var strength: Float
        var isKick: Bool
        var duration: Float { isKick ? 0.62 : 0.36 }
    }

    private(set) var data = [Float](repeating: 0, count: (rows + 3) * columns)
    /// 最新一列歷史的索引。
    private(set) var head = 0
    /// 最新一列離開前景的進度 0...1。
    private(set) var phase: Float = 0
    private var plucks: [Pluck] = []
    private var quietRows = HUDSpectrum.rows
    private var tangents: [Float] = []

    /// 歷史全部是平的、沒有熱點：捲動也已經停下。
    var isSettled: Bool { quietRows >= Self.rows && plucks.isEmpty && phase == 0 }

    mutating func update(frame: SpectrumFrame, beat: BeatField, amount: Float) {
        let dt = beat.dt
        var i = 0
        while i < plucks.count {
            plucks[i].age += dt
            if plucks[i].age >= plucks[i].duration { plucks.remove(at: i) } else { i += 1 }
        }
        if let hit = beat.kickHit { plucks.append(Pluck(strength: hit.strength, isKick: true)) }
        if let hit = beat.snapHit { plucks.append(Pluck(strength: hit.strength * 0.7, isKick: false)) }
        while plucks.count > 5 { plucks.removeFirst() }

        let live = Self.rows * Self.columns
        resample(frame.values, into: live)
        resample(frame.peaks, into: live + Self.columns)
        pluck(live: live, heat: live + 2 * Self.columns, amount: amount)

        var loud = false
        i = live
        while i < live + Self.columns { if data[i] != 0 { loud = true; break }; i += 1 }
        guard loud || !isSettled else { return }
        phase += dt / Self.interval
        while phase >= 1 {
            phase -= 1
            head = (head + 1) % Self.rows
            i = 0
            while i < Self.columns { data[head * Self.columns + i] = data[live + i]; i += 1 }
            quietRows = loud ? 0 : min(Self.rows, quietRows + 1)
            if quietRows == Self.rows { phase = 0 }
        }
    }

    /// 單調三次內插：頻段之間是平滑的弧線，又不會在尖峰旁邊過衝。
    private mutating func resample(_ values: [Float], into start: Int) {
        let n = values.count
        guard n > 1 else {
            let v = BeatField.sample(values, 0)
            var i = 0
            while i < Self.columns { data[start + i] = v < 0.004 ? 0 : v; i += 1 }
            return
        }
        if tangents.count != n { tangents = [Float](repeating: 0, count: n) }
        var i = 0
        while i < n {
            let left = i > 0 ? BeatField.sample(values, i) - BeatField.sample(values, i - 1) : 0
            let right = i < n - 1 ? BeatField.sample(values, i + 1) - BeatField.sample(values, i) : 0
            tangents[i] = left * right <= 0 ? 0 : 2 * left * right / (left + right)
            i += 1
        }
        let step = Float(n) / Float(Self.columns - 1)
        i = 0
        while i < Self.columns {
            // 頻段的中心在 (k + 0.5) / n，兩端水平延伸。
            let x = min(Float(n - 1), max(0, Float(i) * step - 0.5)), k = min(n - 2, Int(x)), t = x - Float(k)
            let a = BeatField.sample(values, k), b = BeatField.sample(values, k + 1), t2 = t * t, t3 = t2 * t
            let v = a * (2 * t3 - 3 * t2 + 1) + tangents[k] * (t3 - 2 * t2 + t) + b * (3 * t2 - 2 * t3) + tangents[k + 1] * (t3 - t2)
            data[start + i] = v < 0.004 ? 0 : min(1, v)
            i += 1
        }
    }

    private mutating func pluck(live: Int, heat: Int, amount: Float) {
        var i = 0
        while i < Self.columns { data[heat + i] = 0; i += 1 }
        var p = 0
        while p < plucks.count {
            let pluck = plucks[p]
            p += 1
            let t = pluck.age / pluck.duration, travel = 1 - pow(1 - t, 1.8)
            let center = pluck.isKick ? travel * 1.04 : 1 - travel * 0.7
            let width: Float = pluck.isKick ? 0.040 : 0.020
            let fade = pluck.strength * pow(1 - t, 0.7) * min(1, pluck.age / 0.03 + 0.3)
            let lift = fade * min(1.4, amount) * (pluck.isKick ? 0.085 : 0.045)
            let first = max(0, Int((center - 5 * width) * Float(Self.columns))), last = min(Self.columns - 1, Int((center + 5 * width) * Float(Self.columns)))
            i = first
            while i <= last {
                var q = (Float(i) / Float(Self.columns - 1) - center) / width
                if !pluck.isKick { q = -q }
                // 墨西哥帽波形：前後微微下沉，中間拱起；熱度在後方拖出尾巴。
                let wave = (1 - q * q) * exp(-q * q * 0.5)
                let value = data[live + i]
                data[live + i] = min(1, max(0, value + lift * wave * (0.35 + 0.65 * min(1, value * 3))))
                data[heat + i] = min(1, data[heat + i] + fade * (q > 0 ? exp(-q * q) : exp(q * 0.62)))
                i += 1
            }
        }
    }
}
