import PulseFloatCore
import simd

/// 主圖的 CPU 狀態：最近幾秒的頻譜（環狀緩衝）、現在的頻譜、慢慢沉下來的峰值保持線。
/// 資料排列與 `HUDShaders` 相同：歷史 `rows` 列、即時、峰值。
struct HUDSpectrum {
    static let columns = 192, rows = 24
    /// 每列歷史間隔（秒）。
    private static let interval: Float = 0.1

    private(set) var data = [Float](repeating: 0, count: (rows + 2) * columns)
    /// 最新一列歷史的索引。
    private(set) var head = 0
    /// 最新一列離開前景的進度 0...1。
    private(set) var phase: Float = 0
    /// 全部是平的，瀑布也停了。
    private(set) var isSettled = true
    private var rests = [Float](repeating: 0, count: columns)
    private var tangents: [Float] = []
    /// 沒有聲音之後格線已經滑到定位。
    private var drained = false

    private static let live = rows * columns, peak = live + columns

    /// flow 是瀑布的流速：平常 1，張力時停住。
    mutating func update(frame: SpectrumFrame, dt: Float, flow: Float) {
        resample(frame.values)
        var loud = false, i = 0
        while i < Self.columns {
            let value = data[Self.live + i]
            if value > 0 { loud = true }
            i += 1
        }
        guard loud || !isSettled else { return }
        // 聲音停了：瀑布流得快一點，剩下的高度一起沉下去。
        let drain = loud ? 1 : exp(-dt / 0.20)
        var high: Float = 0
        i = 0
        while i < Self.columns {
            let value = data[Self.live + i]
            var held = data[Self.peak + i]
            if value >= held {
                (held, rests[i]) = (value, 0)
            } else {
                rests[i] += dt
                let sink = max(0, rests[i] - 0.4)
                held = max(value, held - (0.05 + 0.55 * sink) * dt * (loud ? 1 : 2))
            }
            data[Self.peak + i] = held
            high = max(high, held)
            i += 1
        }
        // 相鄰的欄各自開始下沉會裂成一段一段的階梯：往鄰居的平均靠，線才是一條完整的弧。
        let ease = min(0.45, 14 * dt)
        var before = data[Self.peak]
        i = 1
        while i < Self.columns - 1 {
            let at = Self.peak + i, now = data[at]
            data[at] = max(data[Self.live + i], now + ((before + data[at + 1]) / 2 - now) * ease)
            before = now
            i += 1
        }
        if drain < 1 {
            i = 0
            while i < Self.live {
                let value = data[i] * drain
                data[i] = value < 0.003 ? 0 : value
                high = max(high, data[i])
                i += 1
            }
        }
        // 快要沉平時慢慢滑完這一格才停，格線剛好停在原位，看不出停下的那一刻。
        let flat = !loud && high == 0, slows = !loud && high < 0.12
        if slows { phase += (1.004 - phase) * (1 - exp(-dt / 0.17)) } else { phase += dt / Self.interval * (loud ? flow : 1) }
        while phase >= 1 {
            phase = slows ? 0 : phase - 1
            head = (head + 1) % Self.rows
            i = 0
            while i < Self.columns { data[head * Self.columns + i] = data[Self.live + i]; i += 1 }
        }
        if slows, phase == 0 { drained = true } else if loud { drained = false }
        if drained { phase = 0 }
        isSettled = flat && drained
    }

    /// 現在的曲線在頻率位置 0...1 的高度。
    func level(at x: Float) -> Float { sample(Self.live, x) }

    private func sample(_ base: Int, _ x: Float) -> Float {
        let c = min(1, max(0, x)) * Float(Self.columns - 1), i = min(Self.columns - 2, Int(c)), t = c - Float(i)
        return data[base + i] * (1 - t) + data[base + i + 1] * t
    }

    /// 離 x 最近的峰（局部最高、而且真的凸出來）；沒有時是 nil。
    func nearestPeak(to x: Float) -> Float? {
        let home = min(1, max(0, x)) * Float(Self.columns - 1)
        var best: Float = .infinity, found: Int?
        var i = 2
        while i < Self.columns - 2 {
            let value = data[Self.live + i]
            if value > 0.06, value >= data[Self.live + i - 1], value > data[Self.live + i + 1],
               value > 0.6 * max(data[Self.live + max(0, i - 8)], data[Self.live + min(Self.columns - 1, i + 8)]) {
                // 高的峰讓人願意多走一點。
                let cost = abs(Float(i) - home) - 14 * value
                if cost < best { (best, found) = (cost, i) }
            }
            i += 1
        }
        return found.map { Float($0) / Float(Self.columns - 1) }
    }

    /// 單調三次內插：頻段之間是平滑的弧線，又不會在尖峰旁邊過衝。
    private mutating func resample(_ values: [Float]) {
        let n = values.count, start = Self.live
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
}
