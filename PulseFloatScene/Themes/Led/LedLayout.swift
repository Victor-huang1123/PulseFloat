import PulseFloatCore
import simd

/// 點陣板的版面（像素）：燈的欄列數、間距、左上角。爆點時整面牆拆成 6×4 顆燈的小板。
struct LedLayout: Equatable {
    let columns, rows: Int
    /// 相鄰兩顆燈的距離（像素，整數，每顆燈的邊緣才會一樣銳利）與第一顆燈那一格的左上角。
    let pitch: Float
    let origin: SIMD2<Float>
    let size: SIMD2<Float>

    static let tile = SIMD2(6, 4)

    init(width: Int, height: Int, scale: Float) {
        size = SIMD2(Float(max(1, width)), Float(max(1, height)))
        let points = size.y / scale
        // 縮圖 8 列；一般視窗 16 列，大視窗的燈變大也變多。
        let wanted: Float = points < 60 ? 8 : min(points / 9, min(24, 15 + max(0, points - 155) / 32))
        pitch = max(2, (size.y * 0.955 / max(1, wanted)).rounded())
        rows = max(1, min(64, Int(size.y * 0.985 / pitch)))
        columns = max(1, min(128, Int(size.x * 0.985 / pitch)))
        origin = SIMD2(((size.x - Float(columns) * pitch) / 2).rounded(), ((size.y - Float(rows) * pitch) / 2).rounded())
    }

    /// 小板的格數。
    var tiles: SIMD2<Int> { SIMD2((columns + Self.tile.x - 1) / Self.tile.x, (rows + Self.tile.y - 1) / Self.tile.y) }

    /// 像素座標落在第幾格（可以在板子外）；y 由下往上數。
    func cell(at point: SIMD2<Float>) -> SIMD2<Float> {
        let g = (point - origin) / pitch
        return SIMD2(g.x - 0.5, Float(rows) - 0.5 - g.y)
    }
}
