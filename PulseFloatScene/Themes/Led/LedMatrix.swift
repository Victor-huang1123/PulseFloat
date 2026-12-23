import Foundation
import PulseFloatCore
import simd

/// 點陣面板的 CPU 狀態：每顆燈的亮度與螢光粉餘暉、下墜的峰值、大鼓掃過整塊面板的漣漪、hi-hat 的單點閃光。
/// 值型別、只靠 `frame` 與 dt 前進；靜音後全部收斂到精確的 0。
struct LedMatrix: Sendable {
    private(set) var columns = 0
    private(set) var rows = 0
    /// 每顆燈（由下往上、由左往右）：x 頻譜亮度、y 漣漪、z 發熱程度、w 離柱頂多近（1 是柱頂）。
    private(set) var cells: [SIMD4<Float>] = []
    /// 沒有任何燈的亮度還在變化。
    private(set) var isSettled = true

    private struct Ripple: Sendable {
        var age: Float = 0
        var strength: Float
        /// 走到第幾圈就停：真正的大鼓掃過整塊面板，輕的貝斯只在低音那一角泛起一小片。
        var reach: Float
    }

    private struct Sparkle: Sendable {
        var cell: Int
        var delay: Float
        var strength: Float
    }

    private var ripples: [Ripple] = []
    private var sparkles: [Sparkle] = []
    private var heights: [Float] = []
    /// 每顆燈在以低音角為圓心的第幾圈；同一圈同時亮，波前才是一格一格的。
    private var rings: [Int] = []
    /// 這一幀每一圈的漣漪亮度。
    private var waves: [Float] = []
    private var seed: UInt64 = 0x51_7C_C1_B7_27_22_0A_95

    /// 波前走完全程的秒數、最亮的那一段停留多久、之後餘光退去的時間常數。
    private static let rippleTravel: Float = 0.8, rippleHold: Float = 0.025, rippleTrail: Float = 0.1

    /// 換格數時把原本的亮度依相對位置搬到新的格子：拖曳改變視窗大小時畫面才不會閃黑、下一幀也不會誤判成整排往上衝。
    mutating func resize(columns: Int, rows: Int) {
        guard columns != self.columns || rows != self.rows else { return }
        let oldColumns = self.columns, oldRows = self.rows, oldCells = cells
        self.columns = max(1, columns)
        self.rows = max(1, rows)
        cells = [SIMD4<Float>](repeating: .zero, count: self.columns * self.rows)
        // 無限大：下一幀沒有上一刻的高度可比，不算往上衝。
        heights = [Float](repeating: .infinity, count: self.columns)
        if !oldCells.isEmpty {
            for index in cells.indices {
                let column = index % self.columns * oldColumns / self.columns, row = index / self.columns * oldRows / self.rows
                cells[index] = oldCells[row * oldColumns + column]
            }
        }
        rings = (0..<cells.count).map { index in
            let x = Float(index % self.columns), y = Float(index / self.columns)
            return Int((x * x + y * y * 1.2).squareRoot())
        }
        waves = [Float](repeating: 0, count: (rings.max() ?? 0) + 1)
        sparkles.removeAll(keepingCapacity: true)
    }

    /// 頻譜目前佔用的那一塊；nil 是整塊面板。張力時縮成中央的小看板。
    mutating func update(frame: SpectrumFrame, beat: BeatField, amount: Float, window: LedWindow? = nil) {
        guard columns > 0, rows > 0 else { return }
        let dt = beat.dt
        advanceRipples(dt: dt, kick: beat.kickNow, amount: amount)
        let rise = 1 - exp(-dt / 0.014), fall = exp(-dt / 0.085), cool = exp(-dt / 0.05)
        let area = window ?? LedWindow(left: 0, bottom: 0, columns: columns, rows: rows)
        let full = Float(area.rows)
        let crest: Float = area.rows == rows ? 4.5 : max(1.6, 4.5 * full / Float(rows))
        var brightest: Float = 0
        var column = 0
        while column < columns {
            let inside = column >= area.left && column < area.left + area.columns
            let raw = inside ? BeatField.resample(frame.values, column - area.left, of: area.columns) * full : 0
            let height = raw < 0.01 ? 0 : raw
            let peak = inside ? BeatField.resample(frame.peaks, column - area.left, of: area.columns) * full : 0
            // 柱頂往上衝的那一刻比較亮，像剛通電的燈。
            let surge = min(0.45, max(0, height - heights[column]) * 0.2) * min(1.3, amount)
            heights[column] = height
            let peakRow = peak > height + 0.6 && peak > 0.6 ? min(rows - 1, area.bottom + Int(peak)) : -1
            var row = 0
            while row < rows {
                let index = row * columns + column
                var cell = cells[index]
                // 最上面那顆用 PWM 亮度表示小數部分，移動才平順。
                let target = row < area.bottom ? 0 : min(1, max(0, height - Float(row - area.bottom)))
                let bar = row == peakRow ? max(0.8, target) : target
                cell.x = bar > cell.x ? cell.x + (bar - cell.x) * rise : max(bar, cell.x * fall)
                cell.z *= cool
                if surge > 0.05, target > 0, target < 1 { cell.z = max(cell.z, surge) }
                if row == peakRow { cell.z = max(cell.z, 0.22) }
                cell.y = waves[rings[index]]
                // 柱身比柱頂暗一點，整塊才有層次；峰值點永遠是最亮的那一級。
                cell.w = row == peakRow ? 1 : target > 0 ? exp(-(height - Float(row - area.bottom)) / crest) : cell.w * fall
                if cell.x < 0.004 { cell.x = 0 }
                if cell.w < 0.004 { cell.w = 0 }
                if cell.z < 0.004 { cell.z = 0 }
                brightest = max(brightest, cell.max())
                cells[index] = cell
                row += 1
            }
            column += 1
        }
        if let hit = beat.snapHit { scatter(strength: hit.strength, amount: amount) }
        lightSparkles(dt: dt)
        isSettled = brightest == 0 && ripples.isEmpty && sparkles.isEmpty
    }

    // MARK: - 大鼓：從左下角的低音端掃過整塊面板的漣漪

    private mutating func advanceRipples(dt: Float, kick: Float, amount: Float) {
        var index = 0
        while index < ripples.count {
            ripples[index].age += dt
            if ripples[index].age >= Self.rippleTravel + Self.rippleTrail * 6 { ripples.remove(at: index) } else { index += 1 }
        }
        if kick > 0 {
            if ripples.count >= 5 { ripples.removeFirst() }
            // 強度 0.75 以上掃到最遠的角落；越輕走得越近、也越暗。
            let far = Float(waves.count) * min(1, 0.16 + 1.12 * kick)
            ripples.append(Ripple(strength: (0.3 + 0.7 * kick) * min(1, 0.42 + 0.58 * amount), reach: max(3, far)))
        }
        var ring = 0
        while ring < waves.count {
            waves[ring] = rippleLight(ring: Float(ring))
            ring += 1
        }
    }

    /// 這一圈現在多亮：波前到的那一刻最亮，接著依時間退去，拖出一道尾巴。先快後慢，像力道慢慢用完。
    private func rippleLight(ring: Float) -> Float {
        var light: Float = 0
        var index = 0
        while index < ripples.count {
            let ripple = ripples[index], along = ring / ripple.reach
            index += 1
            guard along < 1 else { continue }
            let since = ripple.age - Self.rippleTravel * (1 - pow(1 - along, 1 / 1.5))
            guard since >= 0 else { continue }
            let far = max(0, along - 0.5) * 2
            light = max(light, ripple.strength * (1 - 0.75 * far * far) * exp(-max(0, since - Self.rippleHold) / Self.rippleTrail))
        }
        return light < 0.004 ? 0 : light
    }

    // MARK: - 鈸：高音柱上方空白處的單點閃光

    private mutating func random() -> Float {
        seed ^= seed << 13
        seed ^= seed >> 7
        seed ^= seed << 17
        return Float(seed >> 40) / Float(1 << 24)
    }

    private mutating func scatter(strength: Float, amount: Float) {
        let count = Int(((1 + 5 * strength) * amount).rounded())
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
