import Foundation
import PulseFloatCore
import simd

/// 把最近的聲音樣本整理成示波器要畫的訊號：去直流、低通、觸發點、自動增益與 XY 圖形的諧波。
/// 陣列在建立時配置好，之後每幀重複使用。
struct ScopeSignal {
    static let length = SpectrumFrame.waveLength
    /// 一次掃描顯示的樣本數（約 25 毫秒）；其餘的留給觸發點移動。
    static let window = 1200
    /// 比對波形時每隔幾個樣本取一點。
    private static let stride = 8
    /// 最前面的樣本受濾波器起步影響，不當觸發點。
    private static let settling = 128
    private static let shapeCount = window / stride
    /// XY 圖形用到第幾個諧波。
    static let harmonicCount = 5

    /// x 光束畫的中央聲道（2 kHz 以上收到三成）、y 左右差、z 低通後的中央聲道（觸發用）、w 未處理的中央聲道。
    private(set) var samples = [SIMD4<Float>](repeating: .zero, count: length)
    /// 掃描從第幾個樣本開始。
    private(set) var offset: Float = 0
    /// 有波形時 1，靜音後收到 0；乘在所有振幅上。
    private(set) var level: Float = 0
    /// 讓波峰落在約六成高度的倍率。
    private(set) var gain: Float = 1
    /// 主要週期的各次諧波（x、y 中央聲道的複數振幅，z、w 左右差的），相位以基頻為準、總長度為 1。
    /// XY 圖形由它們畫成封閉曲線：持續的音站住不動，沒有低音的段落也不會變成亂線。
    private(set) var harmonics = [SIMD4<Float>](repeating: .zero, count: harmonicCount)
    /// 這一刻的音量相對於最近幾秒最大的比例 0...1。
    private(set) var loudness: Float = 0

    private var peak: Float = 0
    private var recent: Float = 0
    private var period: Float = 480
    private var offsetDC: Float = 0
    private var raw = [SIMD4<Float>](repeating: .zero, count: harmonicCount)
    /// 上一次畫出來的低通波形，下一幀的觸發點要和它最像。
    private var shape = [Float](repeating: 0, count: shapeCount)
    private var hasShape = false

    var isSettled: Bool { level == 0 }

    mutating func update(wave: [SIMD2<Float>], dt: Float) {
        let hasWave = wave.count >= 256
        let isStarting = level == 0
        level = approach(level, hasWave ? 1 : 0, dt: dt, attack: 0.03, release: 0.12, snap: 0.004)
        guard hasWave else {
            if level == 0 { hasShape = false }
            return
        }
        load(wave, dt: dt, isStarting: isStarting)
        let loud = loudest()
        // 增益慢慢放大、快快縮小：安靜與大聲的母帶都在同樣的高度，拍子之間的起伏仍然保留。
        peak = isStarting ? loud : approach(peak, loud, dt: dt, attack: 0.10, release: 4, snap: 0)
        recent = isStarting ? loud : approach(recent, loud, dt: dt, attack: 0.05, release: 0.25, snap: 0)
        loudness = min(1, recent / max(1e-4, peak))
        // 拍子之間的小聲段落稍微拉高（起伏剩七成），線才不會貼在中央。
        gain = 1 / max(0.02, peak * pow(max(0.1, loudness), 0.3))
        trigger(dt: dt, isStarting: isStarting)
        analyze(dt: dt, isStarting: isStarting)
    }

    private mutating func load(_ wave: [SIMD2<Float>], dt: Float, isStarting: Bool) {
        let missing = max(0, Self.length - wave.count), first = wave.count - (Self.length - missing)
        var i = 0, mean: Float = 0
        while i < Self.length {
            let raw = i >= missing ? wave[first + i - missing] : .zero
            let left = raw.x.isFinite ? min(4, max(-4, raw.x)) : 0, right = raw.y.isFinite ? min(4, max(-4, raw.y)) : 0
            let mid = (left + right) * 0.5
            samples[i] = SIMD4(0, (left - right) * 0.5, 0, mid)
            mean += mid
            i += 1
        }
        // 43 毫秒的平均會跟著低音的相位晃動，直流要慢慢估，整條線才不會上下抖。
        offsetDC = isStarting ? mean / Float(Self.length) : approach(offsetDC, mean / Float(Self.length), dt: dt, attack: 0.6, release: 0.6, snap: 0)
        mean = offsetDC
        // 往前、往後各濾一次：相位不變，低通波形與原波形的過零點對得上（低頻約 150 Hz）。
        // 光束像示波器的頻寬限制：滿滿的鈸聲只留下細毛，線才不會糊成一塊。
        let k = SIMD4<Float>(0.25, 0, 0.019, 0)
        var a = SIMD4(samples[0].w - mean, 0, samples[0].w - mean, 0), b = a
        i = 0
        while i < Self.length {
            let mid = samples[i].w - mean
            a += (SIMD4(mid, 0, mid, 0) - a) * k
            b += (a - b) * k
            samples[i] = SIMD4(a.x, samples[i].y, b.z, mid)
            i += 1
        }
        a = samples[Self.length - 1]
        i = Self.length - 1
        while i >= 0 {
            let raw = samples[i].w
            a += (samples[i] - a) * k
            samples[i] = SIMD4(a.x + (raw - a.x) * 0.28, samples[i].y, a.z, raw)
            i -= 1
        }
    }

    private func loudest() -> Float {
        var i = 0, peak: Float = 0
        while i < Self.length {
            peak = max(peak, abs(samples[i].x))
            i += 1
        }
        return peak
    }

    /// 以主要週期的 1...5 倍頻率投影（Hann 窗），相位轉到以基頻為零，再慢慢跟上。
    private mutating func analyze(dt: Float, isStarting: Bool) {
        let step = 2, turn = 2 * Float.pi * Float(step) / period, hann = 2 * Float.pi * Float(step) / Float(Self.length)
        var h = 0
        while h < Self.harmonicCount {
            let angle = turn * Float(h + 1), spin = SIMD2(cos(angle), sin(angle)), open = SIMD2(cos(hann), sin(hann))
            var phasor = SIMD2<Float>(1, 0), window = SIMD2<Float>(1, 0), sum = SIMD4<Float>.zero, i = 0
            while i < Self.length {
                let weight = 1 - window.x
                sum += SIMD4(phasor.x * samples[i].w, -phasor.y * samples[i].w, phasor.x * samples[i].y, -phasor.y * samples[i].y) * weight
                phasor = Self.multiply(phasor, spin)
                window = Self.multiply(window, open)
                i += step
            }
            raw[h] = sum
            h += 1
        }
        let base = SIMD2(raw[0].x, -raw[0].y), size = max(1e-6, simd_length(base)), back = base / size
        var turnBack = back, total: Float = 0
        h = 0
        while h < Self.harmonicCount {
            let mid = Self.multiply(SIMD2(raw[h].x, raw[h].y), turnBack), side = Self.multiply(SIMD2(raw[h].z, raw[h].w), turnBack)
            raw[h] = SIMD4(mid.x, mid.y, side.x, side.y)
            total += simd_length_squared(raw[h])
            turnBack = Self.multiply(turnBack, back)
            h += 1
        }
        let scale = 1 / max(1e-5, total.squareRoot()), follow = isStarting ? 1 : 1 - exp(-dt / 0.07)
        h = 0
        while h < Self.harmonicCount {
            harmonics[h] += (raw[h] * scale - harmonics[h]) * follow
            h += 1
        }
    }

    private static func multiply(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> SIMD2<Float> {
        SIMD2(a.x * b.x - a.y * b.y, a.x * b.y + a.y * b.x)
    }

    /// 在低通波形上升過零的位置中，選和上一次畫面最像的一個：持續的音會站住不動。
    private mutating func trigger(dt: Float, isStarting: Bool) {
        let last = Self.length - Self.window
        var best = 0, bestScore = -Float.infinity, crossings = 0, firstCrossing = 0, lastCrossing = 0
        var i = 1
        while i < Self.length {
            if samples[i - 1].z < 0, samples[i].z >= 0 {
                if crossings == 0 { firstCrossing = i }
                lastCrossing = i
                crossings += 1
                if i >= Self.settling, i <= last {
                    let value = score(i)
                    if value > bestScore { bestScore = value; best = i }
                }
            }
            i += 1
        }
        if bestScore == -Float.infinity {
            // 很低的音在可移動的範圍內可能沒有過零點：改成逐格比對。
            i = Self.settling
            while i <= last {
                let value = score(i)
                if value > bestScore { bestScore = value; best = i }
                i += 16
            }
        }
        // 過零點落在兩個樣本之間：帶上小數，線才不會左右抖一個樣本。
        let before = best > 0 ? samples[best - 1].z : 0, at = samples[best].z
        offset = Float(best) - (before < 0 && at >= 0 ? at / max(1e-9, at - before) : 0)
        i = 0
        while i < Self.shapeCount {
            let value = samples[best + i * Self.stride].z
            shape[i] = hasShape ? shape[i] * 0.5 + value * 0.5 : value
            i += 1
        }
        hasShape = true
        if crossings > 1 {
            let found = min(1000, max(120, Float(lastCrossing - firstCrossing) / Float(crossings - 1)))
            period = isStarting ? found : approach(period, found, dt: dt, attack: 0.12, release: 0.12, snap: 0)
        }
    }

    /// 從 start 開始的波形和上一次的相似程度 -1...1。
    private func score(_ start: Int) -> Float {
        guard hasShape else { return -Float(start) * 1e-4 }
        var i = 0, cross: Float = 0, mine: Float = 0, theirs: Float = 0
        while i < Self.shapeCount {
            let a = samples[start + i * Self.stride].z, b = shape[i]
            cross += a * b
            mine += a * a
            theirs += b * b
            i += 1
        }
        return cross / max(1e-9, (mine * theirs).squareRoot())
    }
}
