import Foundation
import PulseFloatCore
import simd

/// 面板上的一塊矩形（格）。
struct LedWindow: Sendable, Equatable {
    var left = 0, bottom = 0, columns = 1, rows = 1
}

/// 爆點的舞台燈牆演出。張力：面板從外圈一格一格熄掉，中央剩一塊有跑馬框的小看板，裡面仍是頻譜。
/// 爆點：方形震波 → 兩道刷亮（頻譜是鏤空的模板）→ 往外推的箭頭波 → 頻譜由最底下一列一列升回來。
/// 每一格都是 `drop.age` 的函數（餘暉也是解析的），所以一定會落地；只有張力的低通與跑馬框的相位是狀態。
struct LedShow: Sendable {
    /// 每顆燈（排列同 `LedMatrix.cells`）：x 顏色位置（0...1 是配色，超出的部分轉到鄰近的色相）、y 亮度、z 發熱、w 平常的頻譜留下多少。
    private(set) var cells: [SIMD4<Float>] = []
    private(set) var window = LedWindow()
    private(set) var isActive = false
    private var tight: Float = 0
    private var chase: Float = 0

    /// 各段開始的秒數；震波、刷亮、箭頭波、升起。
    private static let shockTravel: Float = 0.37
    private static let wipes: (Float, Float) = (0.44, 0.76), wipeTravel: Float = 0.26
    private static let wave: Float = 1.08, waveTravel: Float = 0.24
    private static let rise: Float = 1.74, riseTravel: Float = 0.44, end: Float = 2.36

    /// 前進低通並決定頻譜佔用哪一塊；回傳 nil 表示整塊面板（平常）。
    mutating func advance(beat: BeatField, columns: Int, rows: Int) -> LedWindow? {
        tight = beat.dropHit == nil ? approach(tight, beat.tension, dt: beat.dt, attack: 0.3, release: 0.4, snap: 4e-3) : 0
        chase += beat.dt * (3 + 22 * tight * tight)
        if chase > 7200 { chase -= 7200 }
        let full = LedWindow(left: 0, bottom: 0, columns: columns, rows: rows)
        window = full
        isActive = tight > 0 || (beat.drop.strength > 0 && beat.drop.age < Self.end)
        guard isActive else { return nil }
        // 前三成張力就收掉一半：平靜的間奏停在中段時已經是一塊完整的小看板。
        let k = pow(tight, 0.7)
        let sides = (k * max(0, Float(columns) / 2 - max(7, Float(columns) * 0.17))).rounded()
        let ends = (k * max(0, Float(rows) / 2 - max(2.6, Float(rows) * 0.2))).rounded()
        window = LedWindow(left: Int(sides), bottom: Int(ends), columns: max(1, columns - 2 * Int(sides)), rows: max(1, rows - 2 * Int(ends)))
        return window == full ? nil : window
    }

    mutating func paint(beat: BeatField, matrix: LedMatrix, amount: Float) {
        guard isActive else { return }
        if cells.count != matrix.cells.count { cells = [SIMD4<Float>](repeating: .zero, count: matrix.cells.count) }
        if beat.drop.strength > 0, beat.drop.age < Self.end {
            paintDrop(beat: beat, matrix: matrix, amount: amount)
        } else {
            paintBoard(matrix: matrix, amount: amount)
        }
    }

    // MARK: - 張力：小看板

    private mutating func paintBoard(matrix: LedMatrix, amount: Float) {
        let columns = matrix.columns
        // 框在看板外隔一格；縮到一半以前框還在面板外面。
        let left = window.left - 2, right = window.left + window.columns + 1
        let bottom = window.bottom - 2, top = window.bottom + window.rows + 1
        let across = right - left, up = top - bottom
        let glow = min(1, tight * 2.4) * (0.75 + 0.25 * min(1.2, amount)), step = Int(chase)
        var index = 0
        while index < cells.count {
            let column = index % columns, row = index / columns
            let inside = column >= window.left && column < window.left + window.columns && row >= window.bottom && row < window.bottom + window.rows
            var cell = SIMD4<Float>(1, 0, 0, inside ? 1 : 0.0)
            if column >= left, column <= right, row >= bottom, row <= top, column == left || column == right || row == bottom || row == top {
                // 沿著框順時針的第幾格；每六格一段光往前跑，張力越高跑得越快。
                let along = row == top ? column - left : column == right ? across + top - row
                    : row == bottom ? across + up + right - column : 2 * across + up + row - bottom
                let phase = ((along - step) % 6 + 6) % 6
                let corner = (column == left || column == right) && (row == top || row == bottom)
                let light: Float = corner ? 1 : phase < 2 ? 0.95 : phase == 5 || phase == 2 ? 0.5 : 0.3
                cell.y = light * glow
                cell.z = (corner || phase == 1 ? 0.55 : 0) * tight * tight
            }
            cells[index] = cell
            index += 1
        }
    }

    // MARK: - 爆點

    /// 波前到達後亮多久：先停一下、再依指數退去。
    private static func afterglow(_ since: Float, hold: Float, tau: Float) -> Float {
        since < 0 ? 0 : exp(-max(0, since - hold) / tau)
    }

    private static func noise(_ a: Int, _ b: Int) -> Float {
        var x = UInt32(truncatingIfNeeded: a &* 374_761_393 &+ b &* 668_265_263)
        x = (x ^ (x >> 13)) &* 1_274_126_177
        return Float((x ^ (x >> 16)) & 0xFFFF) / 65535
    }

    private mutating func paintDrop(beat: BeatField, matrix: LedMatrix, amount: Float) {
        let age = beat.drop.age, seed = beat.drop.seed
        let power = min(1, (0.62 + 0.38 * beat.drop.strength) * (0.78 + 0.22 * amount))
        let columns = matrix.columns, rows = matrix.rows, halfX = Float(columns) / 2, halfY = Float(rows) / 2
        /// 每次演出不同：箭頭／菱形／對角線，以及刷亮的方向。
        let figure = Int(seed * 3) % 3, outward = Int(seed * 11) % 2 == 0
        let frame = Int(age * 18), pulse = beat.kick
        let line = Float(rows + 2) * Self.easeInOut((age - Self.rise) / Self.riseTravel)
        let leave = 1 - min(1, max(0, (age - 2.16) / 0.2))
        var index = 0
        while index < cells.count {
            let column = index % columns, row = index / columns
            let dx = Float(column) + 0.5 - halfX, dy = Float(row) + 0.5 - halfY, ax = abs(dx), ay = abs(dy)
            let state = matrix.cells[index], bar = min(1, state.x), crest = state.x * state.w
            var cell = SIMD4<Float>(0, 0, 0, 1)

            // 一、方形震波：三圈同心方框由中央往外；第一圈經過之後頻譜才亮回來。
            let far = floor(max(ax, ay)), along = min(1, far / halfX)
            let arrival = far < 3 ? 0 : Self.shockTravel * (1 - pow(1 - along, 0.62))
            cell.w = age >= arrival ? 0.75 : 0
            var ring = 0
            while ring < 3 {
                let since = age - arrival - Float(ring) * 0.13
                let light = Self.afterglow(since, hold: 0.03, tau: 0.075 - 0.012 * Float(ring)) * (1 - 0.16 * Float(ring))
                if light > cell.y {
                    cell.y = light
                    cell.x = ring == 1 ? 0.95 : 0.1 + 0.5 * (1 - light)
                    cell.z = max(0, light - 0.7) * (ring == 0 ? 3 : 1.6)
                }
                ring += 1
            }

            // 二、兩道刷亮：先左右、再上下。柱子是亮的、其餘是深色的底，頻譜一直看得見。
            var painted = -Float.infinity, shade: Float = 0
            let fromX = (outward ? ax : halfX - ax) / halfX, fromY = (outward ? halfY - ay : ay) / halfY
            let first = age - Self.wipes.0 - floor(fromX * halfX) / halfX * Self.wipeTravel
            let second = age - Self.wipes.1 - floor(fromY * halfY) / halfY * Self.wipeTravel
            if first >= 0 { painted = first; shade = 0 }
            if second >= 0 { painted = second; shade = 1 }
            if painted >= 0 {
                let head = Self.afterglow(painted, hold: 0.045, tau: 0.045), settle = Self.afterglow(painted, hold: 0.05, tau: 0.16)
                let body = bar * (0.62 + 0.16 * settle + 0.12 * pulse) + (1 - bar) * (0.1 + 0.2 * settle)
                let tint = shade == 0 ? 0.35 - 0.62 * fromX : 0.9 + 0.8 * fromY
                cell = SIMD4(tint, max(head, body), max(head * 0.85, crest * 0.4), 0)
            }

            // 三、全彩的箭頭波：從中央蓋過去，一階一階往外推，拖著餘暉；格子裡灑亮點。
            let diagonal: Float = switch figure {
            case 0: ax + ay * 1.0
            case 1: ax - ay * 1.0 + halfY
            default: Float(column + row) * 0.5
            }
            let since = age - Self.wave - floor(diagonal) / (halfX + halfY) * Self.waveTravel
            if since >= 0 {
                let period: Float = 11, moved = (age - Self.wave) * 30
                let q = floor(diagonal - moved), wrapped = q - period * floor(q / period)
                // wrapped 由 0（剛過去）到 period（正要到）：前緣最亮，後面是一階一階變暗的尾巴。
                let tail = wrapped / (period - 1), light = 0.1 + 0.9 * min(1, tail * 1.18) * min(1, tail * 1.18)
                let hue = 0.74 - 1.1 * cos((diagonal / (halfX + halfY) * 1.1 - age * 0.8 + seed) * 2 * .pi)
                let head = Self.afterglow(since, hold: 0.02, tau: 0.05)
                let spark: Float = Self.noise(index, frame + Int(seed * 997)) > 0.965 ? 1 : 0
                cell = SIMD4(hue, max(head, max(light, spark * 0.95, bar * 0.34)), max(head * 0.7, max(spark * 0.8, tail > 0.95 ? 0.35 + 0.3 * pulse : 0)), 0)
            }
            cell.y *= power * leave
            cell.z *= power * leave

            // 四、頻譜由最底下一列一列升回來，升到哪裡，哪一列就亮成一條線。
            if age >= Self.rise {
                let below = line - Float(row)
                if below >= 1 {
                    let light = Self.afterglow(below - 1, hold: 0, tau: 0.8) * power * leave
                    cell = SIMD4(1, light, light * 0.8, 1)
                }
            }
            cells[index] = cell
            index += 1
        }
    }

    private static func easeInOut(_ x: Float) -> Float {
        let t = min(1, max(0, x))
        return t * t * (3 - 2 * t)
    }
}
