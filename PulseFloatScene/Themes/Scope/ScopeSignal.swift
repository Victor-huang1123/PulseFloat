import Foundation
import PulseFloatCore
import simd

/// 把最近的聲音樣本整理成示波器要畫的訊號：去直流、低通、觸發點、自動增益與 XY 圖形的延遲。
/// 陣列在建立時配置好，之後每幀重複使用。
struct ScopeSignal {
    static let length = SpectrumFrame.waveLength
    /// 一次掃描顯示的樣本數（約 25 毫秒）；其餘的留給觸發點移動。
    static let window = 1200
    /// 比對波形時每隔幾個樣本取一點。
    private static let stride = 8
    private static let shapeCount = window / stride

    /// x 光束畫的中央聲道（2 kHz 以上收到三成）、y 低通後的左右差、z 低通後的中央聲道（觸發與 XY 圖形用）、w 未處理的中央聲道。
    private(set) var samples = [SIMD4<Float>](repeating: .zero, count: length)
    /// 掃描從第幾個樣本開始。
    private(set) var offset: Float = 0
    /// 有波形時 1，靜音後收到 0；乘在所有振幅上。
    private(set) var level: Float = 0
    /// 讓波峰落在約六成高度的倍率。
    private(set) var gain: Float = 1
    /// XY 圖形的倍率與延遲（樣本數，約四分之一個主要週期）。
    private(set) var knotGain: Float = 1
    private(set) var delay: Float = 90

    private var peak: Float = 0
    private var spread: Float = 0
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
        load(wave)
        let loud = measure()
        // 增益慢慢放大、快快縮小：安靜與大聲的母帶都在同樣的高度，拍子之間的起伏仍然保留。
        peak = isStarting ? loud.peak : approach(peak, loud.peak, dt: dt, attack: 0.10, release: 4, snap: 0)
        spread = isStarting ? loud.spread : approach(spread, loud.spread, dt: dt, attack: 0.12, release: 0.8, snap: 0)
        gain = 1 / max(0.02, peak)
        knotGain = 1 / max(0.008, spread)
        trigger(dt: dt, isStarting: isStarting)
    }

    private mutating func load(_ wave: [SIMD2<Float>]) {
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
        mean /= Float(Self.length)
        // 往前、往後各濾一次：相位不變，低通波形與原波形的過零點對得上（低頻約 150 Hz）。
        // 光束像示波器的頻寬限制：滿滿的鈸聲只留下細毛，線才不會糊成一塊。
        let k = SIMD4<Float>(0.25, 0.05, 0.019, 0)
        var a = SIMD4(samples[0].w - mean, samples[0].y, samples[0].w - mean, 0), b = a
        i = 0
        while i < Self.length {
            let mid = samples[i].w - mean
            a += (SIMD4(mid, samples[i].y, mid, 0) - a) * k
            b += (a - b) * k
            samples[i] = SIMD4(a.x, b.y, b.z, mid)
            i += 1
        }
        a = samples[Self.length - 1]
        i = Self.length - 1
        while i >= 0 {
            let raw = samples[i].w
            a += (samples[i] - a) * k
            samples[i] = SIMD4(a.x + (raw - a.x) * 0.28, a.y, a.z, raw)
            i -= 1
        }
    }

    private func measure() -> (peak: Float, spread: Float) {
        var i = 0, peak: Float = 0, square: Float = 0
        while i < Self.length {
            peak = max(peak, abs(samples[i].x))
            square += samples[i].z * samples[i].z
            i += 1
        }
        return (peak, (square / Float(Self.length)).squareRoot())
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
                if i <= last {
                    let value = score(i)
                    if value > bestScore { bestScore = value; best = i }
                }
            }
            i += 1
        }
        if bestScore == -Float.infinity {
            // 很低的音在可移動的範圍內可能沒有過零點：改成逐格比對。
            i = 0
            while i <= last {
                let value = score(i)
                if value > bestScore { bestScore = value; best = i }
                i += 16
            }
        }
        offset = Float(best)
        i = 0
        while i < Self.shapeCount {
            let value = samples[best + i * Self.stride].z
            shape[i] = hasShape ? shape[i] * 0.5 + value * 0.5 : value
            i += 1
        }
        hasShape = true
        if crossings > 1 {
            let quarter = min(230, max(30, Float(lastCrossing - firstCrossing) / Float(crossings - 1) * 0.25))
            delay = isStarting ? quarter : approach(delay, quarter, dt: dt, attack: 0.5, release: 0.5, snap: 0)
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
