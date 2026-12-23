import Foundation
import PulseFloatCore
import simd

/// 點陣面板的 CPU 狀態：每顆燈的亮度與螢光粉餘暉、下墜的峰值、大鼓的背景漣漪、hi-hat 的單點閃光。
/// 值型別、只靠 `frame` 與 dt 前進；靜音後全部收斂到精確的 0。
struct LedMatrix: Sendable {
    private(set) var columns = 0
    private(set) var rows = 0
    /// 每顆燈（由下往上、由左往右）：x 頻譜亮度、y 背景漣漪、z 白熱程度、w 離柱頂多近（1 是柱頂）。
    private(set) var cells: [SIMD4<Float>] = []
    /// 沒有任何燈的亮度還在變化。
    private(set) var isSettled = true

    private struct Ripple: Sendable {
        var age: Float
        var strength: Float
        /// 這一幀與上一幀波前走到的比例 0...1。
        var front: Float = 0
        var previous: Float = 0
    }

    private struct Sparkle: Sendable {
        var cell: Int
        var delay: Float
        var strength: Float
    }

    private var ripples: [Ripple] = []
    private var sparkles: [Sparkle] = []
    private var heights: [Float] = []
    private var seed: UInt64 = 0x51_7C_C1_B7_27_22_0A_95

    /// 漣漪的壽命（秒）；`isSettled` 之前一定會結束。
    static let rippleLifetime: Float = 1.35

    mutating func resize(columns: Int, rows: Int) {
        guard columns != self.columns || rows != self.rows else { return }
        self.columns = max(1, columns)
        self.rows = max(1, rows)
        cells = [SIMD4<Float>](repeating: .zero, count: self.columns * self.rows)
        heights = [Float](repeating: 0, count: self.columns)
        sparkles.removeAll(keepingCapacity: true)
    }

    mutating func update(frame: SpectrumFrame, beat: BeatField, strikes: StrikeSplitter, amount: Float) {
        guard columns > 0, rows > 0 else { return }
        let dt = beat.dt
        advanceRipples(dt: dt, kick: strikes.kick, amount: amount)
        let rise = 1 - exp(-dt / 0.014), fall = exp(-dt / 0.085), wash = exp(-dt / 0.095), cool = exp(-dt / 0.05)
        let full = Float(rows)
        var brightest: Float = 0
        var column = 0
        while column < columns {
            let raw = StrikeSplitter.resample(frame.values, column, of: columns) * full
            let height = raw < 0.01 ? 0 : raw
            let peak = StrikeSplitter.resample(frame.peaks, column, of: columns) * full
            // 柱頂往上衝的那一刻比較亮，像剛通電的燈。
            let surge = min(0.45, max(0, height - heights[column]) * 0.2) * min(1.3, amount)
            heights[column] = height
            let peakRow = peak > height + 0.6 && peak > 0.6 ? min(rows - 1, Int(peak)) : -1
            var row = 0
            while row < rows {
                let index = row * columns + column
                var cell = cells[index]
                // 最上面那顆用 PWM 亮度表示小數部分，移動才平順。
                let target = min(1, max(0, height - Float(row)))
                let bar = row == peakRow ? max(0.8, target) : target
                cell.x = bar > cell.x ? cell.x + (bar - cell.x) * rise : max(bar, cell.x * fall)
                cell.z *= cool
                if surge > 0.05, target > 0, target < 1 { cell.z = max(cell.z, surge) }
                if row == peakRow { cell.z = max(cell.z, 0.22) }
                let wave = rippleLight(column: column, row: row)
                // 波前掃過亮著的燈時多一點電，漣漪才會貫穿整塊面板。
                if wave > 0.1, target > 0 { cell.z = max(cell.z, wave * 0.4) }
                cell.y = max(wave, cell.y * wash)
                // 柱身比柱頂暗一點，整塊才有層次；峰值點永遠是最亮的那一級。
                cell.w = row == peakRow ? 1 : target > 0 ? exp(-(height - Float(row)) / 4.5) : cell.w * wash
                if cell.x < 0.004 { cell.x = 0 }
                if cell.w < 0.004 { cell.w = 0 }
                if cell.y < 0.004 { cell.y = 0 }
                if cell.z < 0.004 { cell.z = 0 }
                brightest = max(brightest, cell.max())
                cells[index] = cell
                row += 1
            }
            column += 1
        }
        if strikes.snap > 0 { scatter(strength: strikes.snap, amount: amount) }
        lightSparkles(dt: dt)
        isSettled = brightest == 0 && ripples.isEmpty && sparkles.isEmpty
    }

    // MARK: - 大鼓：從左下角的低音端擴散的漣漪

    private mutating func advanceRipples(dt: Float, kick: Float, amount: Float) {
        var index = 0
        while index < ripples.count {
            ripples[index].age += dt
            ripples[index].previous = ripples[index].front
            // 先快後慢：打下去的力道很快衝出去，末端慢慢散開。
            ripples[index].front = 1 - exp(-2.7 * ripples[index].age)
            if ripples[index].age >= Self.rippleLifetime { ripples.remove(at: index) } else { index += 1 }
        }
        if kick > 0 {
            if ripples.count >= 4 { ripples.removeFirst() }
            ripples.append(Ripple(age: 0, strength: kick * (0.45 + 0.55 * amount)))
        }
    }

    /// 波前掃到這顆燈時的亮度；第二圈較弱，跟在後面。
    private func rippleLight(column: Int, row: Int) -> Float {
        guard !ripples.isEmpty else { return 0 }
        let x = Float(column) + 0.5, y = Float(row) + 0.5
        let distance = (x * x + y * y * 1.2).squareRoot()
        let reach = Float(columns) * 1.12
        var light: Float = 0
        var index = 0
        while index < ripples.count {
            let ripple = ripples[index]
            // 波前一幀可能跨過好幾格：掃過的格子都要點亮，才不會留下條紋。
            let front = reach * ripple.front, swept = max(0.001, front - reach * ripple.previous)
            let behind = front - distance
            let left = 1 - ripple.age / Self.rippleLifetime, fade = left * (2 - left)
            let crest = Self.crest(behind, swept: swept), second = Self.crest(behind - 6.5, swept: swept) * 0.4
            let near = 0.6 + 0.4 * exp(-distance / (reach * 0.42))
            light = max(light, ripple.strength * fade * near * max(crest, second))
            index += 1
        }
        return min(1, light)
    }

    /// behind 是這顆燈在波前後方幾格；波前前後各一格漸層，這一幀掃過的整段都是亮的。
    private static func crest(_ behind: Float, swept: Float) -> Float {
        let outside = max(-behind, behind - swept)
        return min(1, max(0, 1.2 - outside))
    }

    // MARK: - 鈸：高音柱上方空白處的單點閃光

    private mutating func random() -> Float {
        seed ^= seed << 13
        seed ^= seed >> 7
        seed ^= seed << 17
        return Float(seed >> 40) / Float(1 << 24)
    }

    private mutating func scatter(strength: Float, amount: Float) {
        let count = Int((2 + 10 * strength) * amount)
        var made = 0
        while made < count && sparkles.count < 48 {
            made += 1
            let along = random()
            let column = min(columns - 1, Int(Float(columns) * (0.42 + 0.58 * along.squareRoot())))
            let clear = Int(heights[column]) + 2
            guard clear < rows else { continue }
            let lift = random()
            let row = min(rows - 1, clear + Int(Float(rows - clear) * lift * 0.92))
            sparkles.append(Sparkle(cell: row * columns + column, delay: random() * 0.15, strength: 0.5 + 0.5 * strength))
        }
    }

    private mutating func lightSparkles(dt: Float) {
        var index = 0
        while index < sparkles.count {
            sparkles[index].delay -= dt
            if sparkles[index].delay > 0 {
                index += 1
                continue
            }
            let sparkle = sparkles[index]
            if sparkle.cell < cells.count {
                cells[sparkle.cell].x = max(cells[sparkle.cell].x, sparkle.strength)
                cells[sparkle.cell].z = max(cells[sparkle.cell].z, sparkle.strength * 0.9)
                cells[sparkle.cell].w = 1
            }
            sparkles.swapAt(index, sparkles.count - 1)
            sparkles.removeLast()
        }
    }
}
