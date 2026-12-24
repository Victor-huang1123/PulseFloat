import Foundation

/// 用立體的部件堆出魔王：每個部件先墊一圈墨線、再以左上方的光分成幾塊平塗的色階，
/// 看起來就是手工上色的大型角色，而且每個部件都能自己動。
struct PixelSculptor {
    let canvas: PixelCanvas
    /// 由暗到亮。
    typealias Tones = [UInt8]

    func ball(_ cx: Float, _ cy: Float, _ rx: Float, _ ry: Float, _ tones: Tones, bias: Float = 0) {
        let x0 = Int((cx - rx - 2).rounded(.down)), x1 = Int((cx + rx + 2).rounded(.up))
        let y0 = Int((cy - ry - 2).rounded(.down)), y1 = Int((cy + ry + 2).rounded(.up))
        var y = y0
        while y <= y1 {
            var x = x0
            while x <= x1 {
                let dx = (Float(x) + 0.5 - cx), dy = (Float(y) + 0.5 - cy)
                let nx = dx / rx, ny = dy / ry, r2 = nx * nx + ny * ny
                if r2 <= 1 {
                    let nz = (1 - r2).squareRoot()
                    canvas.put(x, y, tone(-0.52 * nx - 0.62 * ny + 0.58 * nz + bias, x, y, tones))
                } else {
                    let ox = dx / (rx + 1.1), oy = dy / (ry + 1.1)
                    if ox * ox + oy * oy <= 1 { canvas.put(x, y, Ink.line) }
                }
                x += 1
            }
            y += 1
        }
    }

    /// 斜角的石塊：上緣與左緣受光，右下在陰影裡，四個角各缺一點。
    func block(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ tones: Tones, chip: Int = 1) {
        var row = -1
        while row <= h {
            var column = -1
            while column <= w {
                let cornerX = min(column, w - 1 - column), cornerY = min(row, h - 1 - row)
                let cut = cornerX + cornerY
                if column < 0 || row < 0 || column == w || row == h {
                    if cut >= chip - 1 { canvas.put(x + column, y + row, Ink.line) }
                } else if cut < chip {
                    if cut >= chip - 1 { canvas.put(x + column, y + row, Ink.line) }
                } else {
                    var level: Float = 0.42 - Float(row) / Float(h) * 0.35 - Float(column) / Float(w) * 0.18
                    if row == 0 || (row == 1 && column < w / 2) { level = 0.95 } else if column == 0 { level = 0.72 }
                    if row >= h - 2 || column == w - 1 { level = -0.1 }
                    canvas.put(x + column, y + row, tone(level, x + column, y + row, tones))
                }
                column += 1
            }
            row += 1
        }
    }

    /// 凸多邊形（順時針）；左半用亮色、右半用暗色，像切開的冰晶。
    func shard(_ tipX: Int, _ tipY: Int, _ baseX: Int, _ baseY: Int, _ width: Int, _ tones: Tones) {
        let steps = max(1, abs(baseY - tipY))
        var i = -1
        while i <= steps {
            let t = Float(max(0, i)) / Float(steps)
            let center = Float(tipX) + Float(baseX - tipX) * t, half = Float(width) * 0.5 * t
            let y = tipY + (baseY > tipY ? i : -i)
            let from = Int((center - half).rounded()), to = Int((center + half).rounded())
            canvas.put(from - 1, y, Ink.line); canvas.put(to + 1, y, Ink.line)
            var x = from
            while x <= to {
                let across = Float(x - from + 1) / Float(to - from + 2)
                canvas.put(x, y, i < 0 ? Ink.line : (across < 0.3 ? tones[tones.count - 1] : (across < 0.62 ? tones[tones.count - 2] : tones[max(0, tones.count - 3)])))
                x += 1
            }
            i += 1
        }
    }

    private func tone(_ light: Float, _ x: Int, _ y: Int, _ tones: Tones) -> UInt8 {
        // 只在色階交界抖動一格，其餘是乾淨的色塊。
        let scaled = (light * 0.86 + 0.12) * Float(tones.count) + (pixelDither(x, y) - 0.5) * 0.34
        return tones[min(tones.count - 1, max(0, Int(scaled.rounded(.down))))]
    }
}
