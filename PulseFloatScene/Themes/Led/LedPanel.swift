import Foundation
import PulseFloatCore
import simd

/// 一顆燈這一幀的樣子（與 MSL 的 `LedLamp` 逐位元相同）。
struct LedLamp: BitwiseCopyable {
    /// 亮度 0...1（過載時更高）、白熱程度、配色位置（超出 0...1 的部分轉到鄰近的色相）、鏡面閃光。
    var light = SIMD4<Float>.zero
    /// 被推出面板多高（間距的倍數）、往哪裡歪、保留。
    var lean = SIMD4<Float>.zero
}

/// 平常的點陣板：頻譜柱與磷光般的餘暉、落下的峰值燈、大鼓一圈圈把燈往外頂的壓力波、
/// 小鼓的過載、hi-hat 的閃光。只靠 `frame` 與 dt 前進；靜音後全部收斂到剛好是 0。
struct LedPanel {
    private(set) var columns = 0, rows = 0
    /// 由下往上、由左往右。
    private(set) var lamps: [LedLamp] = []
    /// 沒有任何東西還在變化。
    private(set) var isSettled = true

    /// 慢慢熄掉的磷光（比燈暗、顏色更深）與過載、閃光的殘值。
    private var glow: [Float] = [], over: [Float] = [], glint: [Float] = []
    /// 每一欄的峰值燈：位置、停留、速度。
    private var caps: [SIMD3<Float>] = []
    private var random = SplitMix(seed: 0x4C45_4420)

    mutating func resize(columns: Int, rows: Int) {
        guard columns != self.columns || rows != self.rows else { return }
        let old = (columns: self.columns, rows: self.rows, lamps: lamps, glow: glow, caps: caps)
        (self.columns, self.rows) = (max(1, columns), max(1, rows))
        let count = self.columns * self.rows
        lamps = [LedLamp](repeating: LedLamp(), count: count)
        glow = [Float](repeating: 0, count: count)
        over = glow
        glint = glow
        caps = [SIMD3<Float>](repeating: .zero, count: self.columns)
        // 換格數發生在 update 之後、畫之前：熄著的燈也要先有自己的顏色，不然會有一幀整片偏色。
        for index in lamps.indices { lamps[index].light.z = hue(index % self.columns, index / self.columns) }
        guard !old.lamps.isEmpty else { return }
        // 拖曳改變大小時把亮度依相對位置搬過去，畫面才不會閃黑。
        for index in lamps.indices {
            let column = index % self.columns * old.columns / self.columns, row = index / self.columns * old.rows / self.rows
            var light = old.lamps[row * old.columns + column].light
            light.z = lamps[index].light.z
            (lamps[index].light, glow[index]) = (light, old.glow[row * old.columns + column])
        }
        for column in caps.indices { caps[column].x = old.caps[column * old.columns / self.columns].x * Float(self.rows) / Float(old.rows) }
    }

    /// 燈在配色上的位置：主要由下往上，也略微由左往右。
    private func hue(_ column: Int, _ row: Int) -> Float {
        (0.78 * Float(row) + 0.22 * Float(column) / Float(max(1, columns - 1)) * Float(rows)) / Float(max(1, rows - 1))
    }

    mutating func update(frame: SpectrumFrame, beat: BeatField, amount: Float) {
        guard columns > 0, rows > 0 else { return }
        let dt = beat.dt, full = Float(rows), rise = 1 - exp(-dt / 0.013), push = min(1.4, 0.4 + 0.6 * amount)
        // 熄滅分兩段：先很快暗下來，最後一點光拖得比較久。
        let fast = exp(-dt / 0.055), slow = exp(-dt / 0.20), cool = exp(-dt / 0.075), wink = exp(-dt / 0.06)
        var brightest: Float = 0, column = 0
        while column < columns {
            let raw = BeatField.resample(frame.values, column, of: columns) * full * 0.93, height = raw < 0.02 ? 0 : raw
            fall(column, height: height, dt: dt)
            let cap = caps[column].x, capRow = Int(cap), capPart = cap - Float(capRow), hasCap = cap > height + 0.35 && cap > 0.3
            var row = 0
            while row < rows {
                let index = row * columns + column, up = Float(row)
                // 柱頂那一顆用亮度表示小數，頻譜才會平順地升降；越往下越暗，柱子才有重量也有層次。
                let part = min(1, max(0, height - up)), depth = height - up
                let target = part * (0.30 + 0.70 * exp(-max(0, depth - 0.6) / (0.17 * full)))
                var level = lamps[index].light.x
                level = target > level ? level + (target - level) * rise : max(target, level * fast)
                glow[index] = max(level * 0.42, glow[index] * slow)
                over[index] *= cool
                glint[index] *= wink
                var light = SIMD4(max(level, glow[index]), max(0, over[index]), hue(column, row), glint[index])
                light.y += 0.22 * part * exp(-max(0, depth) / 1.2)
                if hasCap {
                    // 峰值燈落在兩格之間時由兩顆分著亮。
                    let share = row == capRow ? 1 - capPart : (row == capRow + 1 ? capPart : 0)
                    light.x = max(light.x, 1.05 * share * share * (3 - 2 * share))
                    light.y = max(light.y, 0.62 * share)
                }
                light.x += 0.55 * over[index]
                if light.x < 0.004 { light.x = 0 }
                if glow[index] < 0.004 { glow[index] = 0 }
                if over[index] < 0.004 { over[index] = 0 }
                if glint[index] < 0.004 { glint[index] = 0 }
                if light.y < 0.004 { light.y = 0 }
                lamps[index] = LedLamp(light: light)
                brightest = max(brightest, light.x, light.w)
                row += 1
            }
            column += 1
        }
        if let hit = beat.snapHit { scatter(hit, frame: frame, amount: amount) }
        ripple(beat, push: push)
        isSettled = brightest == 0 && beat.kicks.isEmpty && !caps.contains { $0.x > 0 }
    }

    /// 峰值燈：先停一下，再越掉越快。
    private mutating func fall(_ column: Int, height: Float, dt: Float) {
        var cap = caps[column]
        if height >= cap.x { cap = SIMD3(height, 0.32, 0) } else {
            cap.y -= dt
            if cap.y <= 0 {
                cap.z += 26 * dt
                cap.x = max(height, cap.x - cap.z * dt)
            }
            if cap.x < 0.02 { cap = .zero }
        }
        caps[column] = cap
    }

    // MARK: - 大鼓

    /// 壓力波由低音那一角出發，一圈一圈把燈往外頂、歪向外側。
    private mutating func ripple(_ beat: BeatField, push: Float) {
        guard !beat.kicks.isEmpty || beat.kick > 0 else { return }
        let source = SIMD2(Float(columns) * 0.13, Float(rows) * 0.12), unit = 16 / Float(max(8, rows))
        for pulse in beat.kicks.slots where pulse.strength > 0 {
            let front = 1.2 + pulse.age * 62 * (1 - 0.18 * pulse.age), width = 1.9 + pulse.age * 2.2, force = pulse.strength * push * exp(-pulse.age * 1.75)
            guard force > 0.01 else { continue }
            var row = 0
            while row < rows {
                var column = 0
                while column < columns {
                    let away = SIMD2(Float(column), Float(row)) - source, far = simd_length(away) * unit, d = (far - front) / width
                    if d > -3, d < 2.2 {
                        let index = row * columns + column, bump = exp(-d * d) * force, way = away / max(0.5, simd_length(away))
                        lamps[index].lean.x += bump * 0.85
                        // 波前這一側往外歪、波過去的那一側往回歪。
                        lamps[index].lean.y += way.x * bump * d * -0.9
                        lamps[index].lean.z += way.y * bump * d * -0.9
                        lamps[index].light.x += bump * (0.10 + 0.62 * min(1, lamps[index].light.x * 1.4))
                        lamps[index].light.y += bump * 0.34
                    }
                    column += 1
                }
                row += 1
            }
        }
    }

    // MARK: - 小鼓與 hi-hat

    /// 重的一下讓幾顆亮著的燈過載；每一下都有幾顆熄著的燈罩閃一下。
    private mutating func scatter(_ hit: BeatPulse, frame: SpectrumFrame, amount: Float) {
        if hit.strength > 0.45 {
            var made = 0
            while made < 3 + Int(3 * amount) {
                made += 1
                let column = min(columns - 1, Int(random.next() * Float(columns))), height = BeatField.resample(frame.values, column, of: columns) * Float(rows)
                let row = max(0, min(rows - 1, Int(height * (0.55 + 0.45 * random.next()))))
                for (dx, dy, force) in [(0, 0, Float(1.5)), (1, 0, 0.5), (-1, 0, 0.5), (0, 1, 0.5), (0, -1, 0.5)] {
                    let x = column + dx, y = row + dy
                    if x >= 0, x < columns, y >= 0, y < rows { over[y * columns + x] = max(over[y * columns + x], force * hit.strength) }
                    if x >= 0, x < columns, y >= 0, y < rows { lamps[y * columns + x].light.y = max(lamps[y * columns + x].light.y, force * hit.strength) }
                    if x >= 0, x < columns, y >= 0, y < rows { lamps[y * columns + x].light.x += 0.55 * force * hit.strength }
                }
            }
        }
        var made = 0
        let count = Int(((3 + 7 * hit.strength) * min(1.4, amount)).rounded())
        while made < count {
            made += 1
            let column = min(columns - 1, Int(Float(columns) * (0.35 + 0.65 * random.next().squareRoot()))), top = Int(caps[column].x) + 1
            guard top < rows else { continue }
            let index = min(rows - 1, top + Int(Float(rows - top) * random.next())) * columns + column
            glint[index] = max(glint[index], 0.5 + 0.5 * hit.strength)
            lamps[index].light.w = glint[index]
        }
    }

    // MARK: - 疊上去的演出與觸碰

    mutating func adjust(_ change: (Int, Int, inout LedLamp) -> Void) {
        var row = 0
        while row < rows {
            var column = 0
            while column < columns { change(column, row, &lamps[row * columns + column]); column += 1 }
            row += 1
        }
    }
}
