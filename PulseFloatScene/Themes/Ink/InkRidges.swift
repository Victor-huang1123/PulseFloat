import Foundation
import PulseFloatCore

/// 五層山的稜線。最前面是現在的頻譜，越遠是越早之前的；山形（峰的位置、碎石的起伏）是固定的畫稿，
/// 音樂只決定每座峰長多高，所以看起來是山，不是長條圖。
struct InkRidges {
    static let layers = 5
    static let samples = 640
    private static let controls = 30
    /// 頻譜歷史：每格 1/40 秒；最遠一層約 0.7 秒前。
    private static let slots = 32
    private static let slotTime: Float = 0.025

    /// 一層山的畫稿：feet 山腳高於水面多少、rest 靜止時的高度、rise 音樂最多再長多少（單位都是畫紙高度）、delay 秒。
    private struct Layer {
        let feet, rest, rise, delay: Float
        /// 峰：位置 0...1、寬度、高度。
        let peaks: [SIMD3<Float>]
    }

    private static let plan: [Layer] = [
        Layer(feet: 0, rest: 0.25, rise: 0.34, delay: 0, peaks: [
            SIMD3(0.035, 0.050, 0.62), SIMD3(0.135, 0.050, 1.00), SIMD3(0.215, 0.045, 0.70), SIMD3(0.305, 0.060, 0.80), SIMD3(0.420, 0.060, 0.42),
            SIMD3(0.540, 0.070, 0.22), SIMD3(0.700, 0.050, 0.20), SIMD3(0.800, 0.050, 0.40), SIMD3(0.930, 0.060, 0.62)]),
        Layer(feet: 0.045, rest: 0.24, rise: 0.27, delay: 0.10, peaks: [
            SIMD3(0.070, 0.060, 0.62), SIMD3(0.235, 0.050, 0.86), SIMD3(0.375, 0.050, 1.00), SIMD3(0.465, 0.040, 0.70), SIMD3(0.590, 0.060, 0.42),
            SIMD3(0.745, 0.060, 0.36), SIMD3(0.875, 0.050, 0.72), SIMD3(0.985, 0.050, 0.56)]),
        Layer(feet: 0.10, rest: 0.22, rise: 0.22, delay: 0.23, peaks: [
            SIMD3(0.020, 0.050, 0.90), SIMD3(0.175, 0.060, 0.72), SIMD3(0.310, 0.050, 0.90), SIMD3(0.525, 0.060, 0.84), SIMD3(0.655, 0.060, 0.52),
            SIMD3(0.800, 0.050, 0.66), SIMD3(0.950, 0.050, 0.92)]),
        Layer(feet: 0.16, rest: 0.18, rise: 0.17, delay: 0.40, peaks: [
            SIMD3(0.100, 0.070, 0.95), SIMD3(0.270, 0.060, 0.70), SIMD3(0.440, 0.070, 0.98), SIMD3(0.610, 0.060, 0.66), SIMD3(0.760, 0.070, 0.48),
            SIMD3(0.900, 0.060, 0.80)]),
        Layer(feet: 0.22, rest: 0.15, rise: 0.12, delay: 0.62, peaks: [
            SIMD3(0.030, 0.080, 0.70), SIMD3(0.200, 0.080, 1.00), SIMD3(0.380, 0.080, 0.70), SIMD3(0.560, 0.090, 0.95), SIMD3(0.720, 0.080, 0.58),
            SIMD3(0.860, 0.080, 0.78), SIMD3(0.990, 0.070, 0.60)])
    ]

    /// 固定的山形 0...1（layers × samples）。
    private static let shape: [Float] = makeShape()
    /// 每個取樣點落在哪一格控制點，以及三次 B-spline 的四個權重。
    private static let weights: [SIMD4<Float>] = (0..<samples).map { i in
        let t = splinePosition(i), f = t - t.rounded(.down), g = 1 - f
        return SIMD4(g * g * g, 3 * f * f * f - 6 * f * f + 4, 3 * g * g * g - 6 * g * g + 4, f * f * f) / 6
    }

    /// 稜線高於水面多少（layers × samples，最前面的一層在最前）；後半是抹平過的同一份，給山體的紋理當座標，
    /// 不然每一筆皴都會重複稜線的鋸齒，看起來像木紋。
    private(set) var heights = [Float](repeating: 0, count: 2 * layers * samples)
    private var current = [Float](repeating: 0, count: controls)
    private var history = [Float](repeating: 0, count: slots * controls)
    private var blended = [Float](repeating: 0, count: controls)
    private var newest = 0
    private var elapsed: Float = 0
    private var quietFor: Float = 10

    init() { rebuild() }

    /// 山都回到靜止的高度，而且歷史裡也沒有聲音。
    var isAtRest: Bool { quietFor > Float(Self.slots) * Self.slotTime }

    /// 某一層在 0...1 位置的高度（測試用）。
    func height(layer: Int, at position: Float) -> Float {
        heights[layer * Self.samples + min(Self.samples - 1, max(0, Int(position * Float(Self.samples - 1))))]
    }

    mutating func update(beat: BeatField, values: [Float], amount: Float) {
        guard !(isAtRest && beat.isAtRest && beat.activity == 0) else { return }
        // 動態強度只調整多出來的起伏，柔和模式的山仍然跟著音樂。
        let gain = 0.72 + 0.28 * amount
        var loudest: Float = 0, i = 0
        while i < Self.controls {
            let x = Float(i) / Float(Self.controls - 1)
            let band = BeatField.resample(values, i, of: Self.controls)
            // 低頻所在的主峰由大鼓頂起，讓拍子在山形上也看得到。
            let lift = beat.kick * 0.26 * max(0, 1 - abs(x - 0.16) / 0.26)
            let target = min(1.25, (pow(band, 1.25) * (0.86 + 0.34 * x) + lift) * gain)
            // 頻譜的尾巴會停在極小的正值：當成 0，山才會真的靜下來。
            current[i] = approach(current[i], target < 0.002 ? 0 : target, dt: beat.dt, attack: 0.035, release: 0.24)
            loudest = max(loudest, current[i])
            i += 1
        }
        elapsed += beat.dt
        while elapsed >= Self.slotTime {
            elapsed -= Self.slotTime
            newest = (newest + 1) % Self.slots
            i = 0
            while i < Self.controls { history[newest * Self.controls + i] = current[i]; i += 1 }
        }
        quietFor = loudest > 0 ? 0 : quietFor + beat.dt
        if isAtRest { elapsed = 0 }
        rebuild()
    }

    private mutating func rebuild() {
        var layer = 0
        while layer < Self.layers {
            let plan = Self.plan[layer]
            // 兩格之間內插，遠山才不會一格一格跳。
            let back = max(0, (plan.delay - elapsed) / Self.slotTime), whole = min(Self.slots - 2, Int(back)), part = min(1, back - Float(whole))
            let near = (newest - whole + Self.slots) % Self.slots * Self.controls, far = (newest - whole - 1 + 2 * Self.slots) % Self.slots * Self.controls
            var i = 0
            while i < Self.controls {
                blended[i] = plan.delay == 0 ? current[i] : history[near + i] + (history[far + i] - history[near + i]) * part
                i += 1
            }
            let base = layer * Self.samples
            i = 0
            while i < Self.samples {
                let first = Int(Self.splinePosition(i)), w = Self.weights[i]
                let music = w.x * blended[max(0, first - 1)] + w.y * blended[first] + w.z * blended[min(Self.controls - 1, first + 1)]
                    + w.w * blended[min(Self.controls - 1, first + 2)]
                heights[base + i] = plan.feet + Self.shape[base + i] * (plan.rest + plan.rise * music)
                i += 1
            }
            smooth(from: base, to: base + Self.layers * Self.samples)
            layer += 1
        }
    }

    /// 移動平均，兩端以邊緣的值補滿。
    private mutating func smooth(from source: Int, to target: Int) {
        let radius = 15, last = Self.samples - 1
        var sum: Float = 0, i = -radius
        while i <= radius { sum += heights[source + min(last, max(0, i))]; i += 1 }
        i = 0
        while i <= last {
            heights[target + i] = sum / Float(2 * radius + 1)
            sum += heights[source + min(last, i + radius + 1)] - heights[source + max(0, i - radius)]
            i += 1
        }
    }

    private static func splinePosition(_ i: Int) -> Float { Float(i) / Float(samples - 1) * (Float(controls) - 1.001) }

    // MARK: - 畫稿

    private static func makeShape() -> [Float] {
        var result = [Float](repeating: 0, count: layers * samples)
        for (index, layer) in plan.enumerated() {
            let seed = Float(index) * 37.7
            for i in 0..<samples {
                let x = Float(i) / Float(samples - 1)
                // 把座標扭一下，山的兩側才不會對稱。
                let bent = x + (noise(x * 9 + seed) - 0.5) * 0.050 + (noise(x * 31 + seed) - 0.5) * 0.012
                var tallest: Float = 0.10
                for peak in layer.peaks {
                    let distance = abs(bent - peak.x) / peak.y
                    tallest = max(tallest, peak.z * exp(-pow(distance, 1.55) * 0.85))
                }
                var crag: Float = 0, amplitude: Float = 0.5, frequency: Float = 26
                for octave in 0..<5 {
                    crag += amplitude * (1 - abs(noise(x * frequency + seed * Float(octave + 2)) * 2 - 1) - 0.5)
                    amplitude *= 0.52
                    frequency *= 2.1
                }
                // 遠山只剩柔和的輪廓。
                result[index * samples + i] = max(0.03, tallest * (1 + crag * (0.34 - 0.04 * Float(index))))
            }
        }
        return result
    }

    private static func noise(_ x: Float) -> Float {
        let cell = x.rounded(.down), f = x - cell, s = f * f * (3 - 2 * f)
        func hash(_ n: Float) -> Float {
            var bits = UInt32(bitPattern: Int32(n)) &* 2_654_435_761
            bits = (bits ^ (bits >> 15)) &* 2_246_822_519
            return Float((bits ^ (bits >> 13)) & 0xFFFF) / 65_535
        }
        return hash(cell) + (hash(cell + 1) - hash(cell)) * s
    }
}
