import PulseFloatCore
import simd

/// 儀表的版面（pt，原點左上）。視窗很大時整台等比放大一些，字才不會小得可憐，也留下空間放更多刻度。
struct HUDLayout: Equatable {
    /// 版面尺寸與放大倍率：視窗的 pt 是版面的 `unit` 倍。
    let size: SIMD2<Float>, unit: Float
    /// 縮圖與很小的視窗：只有玻璃、曲線與瀑布。
    let isCompact: Bool
    /// 前景曲線（還沒加上弧度）。
    let left, right, base, rise: Float
    /// 立體的尺度：以 155 pt 高為 1。
    let depth: Float

    static let marks: [(hertz: Float, label: String, isMinor: Bool)] = [
        (60, "60", false), (125, "125", true), (250, "250", false), (500, "500", true), (1000, "1k", false),
        (2000, "2k", true), (4000, "4k", false), (8000, "8k", true), (16000, "16k", false),
    ]

    init(window: SIMD2<Float> = SIMD2(402, 155)) {
        let room = min(window.x / 540, window.y / 208)
        // 以 1/4 為一級，拖曳縮放時文字圖集才不會一直重畫。
        unit = min(2.5, max(1, (room * 4).rounded(.down) / 4))
        size = SIMD2(max(1, window.x), max(1, window.y)) / unit
        isCompact = size.y < 88 || size.x < 220
        depth = size.y / 155
        let inset = isCompact ? size.x * 0.12 : 46 * min(1.2, depth)
        (left, right) = (inset, size.x - inset)
        base = isCompact ? size.y * 0.80 : size.y - 32 * min(1.35, max(1, depth))
        rise = isCompact ? size.y * 0.54 : (size.y - 32) * 0.52
    }

    var center: SIMD2<Float> { size / 2 }
    var showsMinorMarks: Bool { size.x > 520 }
    /// 眼睛離畫面多遠、稜線的間距、曲面在兩端往觀眾彎多少。
    var distance: Float { 420 * depth }
    var gap: Float { 26 * depth }
    var bend: Float { 22 * depth }
    var ring: (center: SIMD2<Float>, radius: Float) { (SIMD2(size.x - 31, 30), 15) }

    static func position(_ hertz: Float) -> Float { log(hertz / 30) / log(16000 / 30) }

    /// 前景的一點（頻率位置 0...1、高度 0...1）平常畫在哪裡；和 shader 的 `hud_spot`、`hud_clip` 相同。
    func place(_ x: Float, _ value: Float, eye: SIMD2<Float>) -> SIMD2<Float> {
        let side = x * 2 - 1, z = bend * side * side
        let world = SIMD2((left + right) / 2 + side * (right - left) / 2, base - rise * value)
        return eye + (world - eye) * (distance / (distance - z))
    }

    /// 畫面上的 x 對應的頻率位置。
    func frequency(under x: Float, eye: SIMD2<Float>) -> Float {
        var side: Float = 0, i = 0
        while i < 4 {
            let flat = eye.x + (x - eye.x) * (distance - bend * side * side) / distance
            side = min(1, max(-1, (flat - (left + right) / 2) / max(1, (right - left) / 2)))
            i += 1
        }
        return (side + 1) / 2
    }
}
