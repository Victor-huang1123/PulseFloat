import Foundation

import PulseFloatCore

/// 地形的歷史：環狀緩衝裡的一列列頻譜切片。即時列每幀覆寫；音訊時鐘每前進 1/rate 秒提交一列，整片大地往後退一格，
/// 著色器用 `flow` 的小數部分平滑捲動，不會一格一格跳。CPU 只管資料，山的形狀由著色器長出來（`TerrainFieldShader`）。
struct TerrainHistory {
    /// 頻率方向的欄數與保留的切片數。
    let columns: Int
    let rows: Int
    /// 音訊時鐘每秒新增幾列。
    let rate: Double
    /// 每列 columns + 1 格，最後一格是整列的資訊。x：高度 0...1（整列資訊：這一列有沒有音樂 0...1）、y：大鼓打下時留下的記號 0...1。
    private(set) var cells: [SIMD2<Float>]
    /// 即時列所在的槽；往前一個槽是最新提交的一列。
    private(set) var head = 0
    /// 累計提交的列數，到 `wrap` 折回：能被所有噪聲格與線條層級整除，折回時山的紋理與線條都接得起來。
    private(set) var count = 0
    private(set) var fraction: Double = 0
    static let wrap = 4608

    private var fast: [Float]
    private var slow: [Float]
    private var kernel: TerrainKernel
    private var lastTime: Double?
    private var isBlank = true
    /// 快速成分（鼓點的起伏）的比例，其餘是慢速成分（持續的音色，連成往遠方延伸的山）。
    private static let quick: Float = 0.6

    /// `old` 不為 nil 時把已經長出來的大地重新取樣過來（切換畫質）。
    init(columns: Int, rows: Int, rate: Double, from old: TerrainHistory? = nil) {
        self.columns = max(4, columns)
        self.rows = max(8, rows)
        self.rate = max(1, rate)
        cells = [SIMD2<Float>](repeating: .zero, count: (self.columns + 1) * self.rows)
        fast = [Float](repeating: 0, count: self.columns)
        slow = fast
        kernel = TerrainKernel(columns: self.columns, bands: 64)
        guard let old else { return }
        // 稜線停在同一個地方：靜止時換畫質再換回來，畫面不變。
        let slices = ((Double(old.count) + old.fraction) * self.rate / old.rate).truncatingRemainder(dividingBy: Double(Self.wrap))
        (count, fraction) = (Int(slices), slices - slices.rounded(.down))
        if !old.isBlank { resample(old) }
    }

    private mutating func resample(_ old: TerrainHistory) {
        (isBlank, lastTime) = (false, old.lastTime)
        var k = 0
        while k < rows {
            let back = min(old.rows - 1, Int((Double(k) * old.rate / rate).rounded())), row = slot(k) * (columns + 1)
            var j = 0
            while j < columns {
                let x = Float(j) * Float(old.columns - 1) / Float(columns - 1), i = Int(x), t = x - Float(i)
                let a = old.cell(back: back, column: i), b = old.cell(back: back, column: min(old.columns - 1, i + 1))
                cells[row + j] = a + (b - a) * t
                if k == 0 { fast[j] = cells[row + j].x; slow[j] = fast[j] }
                j += 1
            }
            cells[row + columns] = old.cell(back: back, column: old.columns)
            k += 1
        }
    }

    /// 即時列的高度（最前面的稜線）。
    func live(_ column: Int) -> Float { cells[head * (columns + 1) + min(columns - 1, max(0, column))].x }
    /// 第 k 列（0 是即時列）的高度與記號，測試用。
    func cell(back k: Int, column: Int) -> SIMD2<Float> { cells[slot(k) * (columns + 1) + min(columns, max(0, column))] }

    private func slot(_ k: Int) -> Int { ((head - k) % rows + rows) % rows }

    /// 大地完全沉下去之後清空；下一次有音樂時從前緣重新長出來。
    mutating func clear() {
        guard !isBlank else { return }
        isBlank = true
        var i = 0
        while i < cells.count { cells[i] = .zero; i += 1 }
        i = 0
        while i < columns { fast[i] = 0; slow[i] = 0; i += 1 }
    }

    /// 前進一幀。`stamp` 是這一幀大鼓的包絡，會留在切片上跟著往後退。
    mutating func advance(values: [Float], features f: AudioFeatures, dt: Float, stamp: Float) {
        var delta = 0.0
        if let lastTime { delta = f.time - lastTime }
        lastTime = f.time.isFinite ? f.time : nil
        if !delta.isFinite || delta < 0 || delta > 0.5 { delta = 0 }
        let activity = Double(BeatField.unit(f.activity))
        guard activity > 0 else { return }
        isBlank = false
        // 聲音停下時頻段值幾乎立刻歸零，時鐘還會多走一小段：乘上 activity²，凍結的大地保留最後的音樂形狀。
        delta *= activity * activity
        fraction += delta * rate
        var commits = 0
        while fraction >= 1, commits < 8 {
            commit()
            fraction -= 1
            commits += 1
        }
        if fraction >= 1 { fraction -= fraction.rounded(.down) }
        follow(values, step: Float(min(delta, Double(max(dt, 1.0 / 240)))), activity: Float(activity), stamp: min(1, stamp))
    }

    private mutating func commit() {
        let from = head * (columns + 1)
        head = (head + 1) % rows
        count = (count + 1) % Self.wrap
        // 掉幀時一次跨過好幾列，中間的列沿用上一刻的形狀。
        let to = head * (columns + 1)
        var i = 0
        while i <= columns { cells[to + i] = cells[from + i]; i += 1 }
    }

    /// 頻段值（容忍 NaN、任何長度）經過空間核，再以快慢兩種速度追隨。
    private mutating func follow(_ values: [Float], step: Float, activity: Float, stamp: Float) {
        if values.count != kernel.bands { kernel = TerrainKernel(columns: columns, bands: values.count) }
        let rise = 1 - exp(-step / 0.018), fall = 1 - exp(-step / 0.10), slowRise = 1 - exp(-step / 0.25), slowFall = 1 - exp(-step / 0.5)
        let row = head * (columns + 1), taps = kernel.taps
        var j = 0
        while j < columns {
            var goal: Float = 0, t = 0
            let first = kernel.start[j], count = kernel.count[j]
            while t < count {
                goal += kernel.weights[j * taps + t] * BeatField.unit(values[first + t])
                t += 1
            }
            goal = min(1, max(0, goal))
            fast[j] += (goal - fast[j]) * (goal > fast[j] ? rise : fall)
            slow[j] += (goal - slow[j]) * (goal > slow[j] ? slowRise : slowFall)
            cells[row + j] = SIMD2(Self.quick * fast[j] + (1 - Self.quick) * slow[j], stamp)
            j += 1
        }
        cells[row + columns] = SIMD2(activity, stamp)
    }
}
