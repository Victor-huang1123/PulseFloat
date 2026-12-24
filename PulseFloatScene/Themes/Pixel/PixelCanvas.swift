import Foundation

/// 色盤索引（一共 32 色，0 是透明）。每一段由暗到亮；色相在 `PixelColors` 裡跟著明度偏移。
enum Ink {
    static let clear: UInt8 = 0, line: UInt8 = 1
    static let sky: UInt8 = 2       // 5 階：天頂 → 地平線
    static let far: UInt8 = 7       // 2 階
    static let mid: UInt8 = 9       // 3 階
    static let ground: UInt8 = 12   // 4 階
    static let cover: UInt8 = 16    // 3 階：草、沙、雪、苔
    static let cloth: UInt8 = 19    // 3 階：主角的圍巾與魔力
    static let skin: UInt8 = 22     // 2 階
    static let grey: UInt8 = 24, white: UInt8 = 25
    static let gold: UInt8 = 26     // 3 階
    static let foe: UInt8 = 29      // 3 階：小怪與魔王

    /// 加在 world 的索引上：不受夜色影響（大王）。
    static let glowing: UInt8 = 64

    /// 字串畫的字元。
    static func index(_ character: UInt8) -> UInt8 {
        switch character {
        case UInt8(ascii: "#"): line
        case UInt8(ascii: "1"): sky
        case UInt8(ascii: "3"): sky + 2
        case UInt8(ascii: "5"): sky + 4
        case UInt8(ascii: "B"): ground
        case UInt8(ascii: "b"): ground + 1
        case UInt8(ascii: "e"): ground + 2
        case UInt8(ascii: "E"): ground + 3
        case UInt8(ascii: "n"): cover
        case UInt8(ascii: "m"): cover + 1
        case UInt8(ascii: "G"): cover + 2
        case UInt8(ascii: "q"): cloth
        case UInt8(ascii: "r"): cloth + 1
        case UInt8(ascii: "R"): cloth + 2
        case UInt8(ascii: "S"): skin
        case UInt8(ascii: "s"): skin + 1
        case UInt8(ascii: "g"): grey
        case UInt8(ascii: "w"): white
        case UInt8(ascii: "o"): gold
        case UInt8(ascii: "y"): gold + 1
        case UInt8(ascii: "Y"): gold + 2
        case UInt8(ascii: "d"): foe
        case UInt8(ascii: "f"): foe + 1
        case UInt8(ascii: "F"): foe + 2
        default: clear
        }
    }
}

/// 一張小圖：字串畫，不含外框線（`PixelCanvas.outline` 統一加上）。
struct PixelSprite: Sendable {
    let width: Int
    let height: Int
    let pixels: [UInt8]

    init(_ art: String) {
        let rows = art.split(separator: "\n").map { Array($0.utf8) }
        let width = rows.map(\.count).max() ?? 0
        self.width = width
        height = rows.count
        pixels = rows.flatMap { row in (0..<width).map { $0 < row.count ? Ink.index(row[$0]) : Ink.clear } }
    }
}

/// 有順序的抖動（4×4 Bayer，1/32...31/32）。
@inline(__always)
func pixelDither(_ x: Int, _ y: Int) -> Float {
    let a = x ^ y, b = x
    let value = ((a & 1) << 3) | ((b & 1) << 2) | (a & 2) | ((b & 2) >> 1)
    return (Float(value) + 0.5) / 16
}

/// 0...1 的整數雜湊；同樣的輸入永遠得到同樣的值。
@inline(__always)
func pixelHash(_ a: Int, _ b: Int = 0) -> Float {
    var h = UInt32(truncatingIfNeeded: a) &* 0x9E37_79B1 ^ UInt32(truncatingIfNeeded: b) &* 0x85EB_CA77
    h ^= h >> 15
    h = h &* 0xC2B2_AE3D
    h ^= h >> 13
    return Float(h & 0xFFFF) / 65536
}

/// 索引色的小畫布：所有圖形都落在整數格上，沒有半透明。y 向下。
final class PixelCanvas {
    private(set) var width = 0
    private(set) var height = 0
    private(set) var pixels: UnsafeMutablePointer<UInt8>
    private var capacity: Int
    /// 之後畫的東西整體平移（組合身體部位時用）。
    var originX = 0, originY = 0

    init(width: Int, height: Int) {
        capacity = max(1, width * height)
        pixels = .allocate(capacity: capacity)
        pixels.initialize(repeating: 0, count: capacity)
        self.width = width
        self.height = height
    }

    deinit { pixels.deallocate() }

    /// 只在尺寸改變時重新配置。
    func resize(width: Int, height: Int) {
        guard width != self.width || height != self.height else { return }
        if width * height > capacity {
            pixels.deallocate()
            capacity = width * height
            pixels = .allocate(capacity: capacity)
        }
        self.width = width
        self.height = height
        clear()
    }

    func clear() { pixels.update(repeating: 0, count: width * height) }

    @inline(__always)
    func put(_ x: Int, _ y: Int, _ ink: UInt8) {
        let px = x + originX, py = y + originY
        if px >= 0, py >= 0, px < width, py < height { pixels[py * width + px] = ink }
    }

    @inline(__always)
    func get(_ x: Int, _ y: Int) -> UInt8 {
        let px = x + originX, py = y + originY
        return px >= 0 && py >= 0 && px < width && py < height ? pixels[py * width + px] : 0
    }

    func rect(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ ink: UInt8) {
        var row = 0
        while row < h {
            var column = 0
            while column < w { put(x + column, y + row, ink); column += 1 }
            row += 1
        }
    }

    func disc(_ cx: Int, _ cy: Int, _ radius: Float, _ ink: UInt8) {
        let r = Int(radius.rounded(.up)), limit = radius * radius + radius * 0.6
        var y = -r
        while y <= r {
            var x = -r
            while x <= r {
                if Float(x * x + y * y) <= limit { put(cx + x, cy + y, ink) }
                x += 1
            }
            y += 1
        }
    }

    func line(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, _ ink: UInt8, thick: Bool = false) {
        let steps = max(abs(x1 - x0), abs(y1 - y0))
        var i = 0
        while i <= steps {
            let t = steps == 0 ? 0 : Float(i) / Float(steps)
            let x = x0 + Int((Float(x1 - x0) * t).rounded()), y = y0 + Int((Float(y1 - y0) * t).rounded())
            put(x, y, ink)
            if thick { put(x + 1, y, ink) }
            i += 1
        }
    }

    /// recolor 不為 0 時整張圖用同一個顏色（受擊閃白、陰影）。
    func draw(_ sprite: PixelSprite, _ x: Int, _ y: Int, flipped: Bool = false, recolor: UInt8 = 0) {
        var row = 0
        while row < sprite.height {
            var column = 0
            while column < sprite.width {
                let ink = sprite.pixels[row * sprite.width + column]
                if ink != 0 { put(x + (flipped ? sprite.width - 1 - column : column), y + row, recolor == 0 ? ink : recolor) }
                column += 1
            }
            row += 1
        }
    }

    /// 沿著輪廓外側加一圈墨線。
    func outline(_ ink: UInt8 = Ink.line) {
        // 用一個不會出現在色盤裡的值先做記號，新畫的線才不會再長出線。
        let mark: UInt8 = 255
        var y = 0
        while y < height {
            var x = 0
            while x < width {
                let i = y * width + x
                if pixels[i] == 0 {
                    let near = (x > 0 && solid(pixels[i - 1])) || (x + 1 < width && solid(pixels[i + 1]))
                        || (y > 0 && solid(pixels[i - width])) || (y + 1 < height && solid(pixels[i + width]))
                    if near { pixels[i] = mark }
                }
                x += 1
            }
            y += 1
        }
        var i = 0
        while i < width * height {
            if pixels[i] == mark { pixels[i] = ink }
            i += 1
        }
    }

    @inline(__always)
    private func solid(_ value: UInt8) -> Bool { value != 0 && value != 255 }

    /// 把另一張畫布疊上來；(anchorX, anchorY) 是 source 裡對準 (x, y) 的點。
    func stamp(_ source: PixelCanvas, _ x: Int, _ y: Int, anchorX: Int, anchorY: Int, recolor: UInt8 = 0, flag: UInt8 = 0, flipped: Bool = false) {
        var row = 0
        while row < source.height {
            var column = 0
            while column < source.width {
                let ink = source.pixels[row * source.width + column]
                if ink != 0 { put(x + (flipped ? anchorX - column : column - anchorX), y + row - anchorY, (recolor == 0 || ink == Ink.line ? ink : recolor) | flag) }
                column += 1
            }
            row += 1
        }
    }
}
