import Metal
import PulseFloatCore
import simd

/// 儀表的記號：線、弧、方塊、字與表頭。每一筆屬於一個零件（`HUDMotion.Part`），由那個零件的平面擺進空間。
@MainActor
final class HUDInk {
    struct Item: BitwiseCopyable { var a, b, color, kind: SIMD4<Float> }
    /// 一個零件的平面：兩個軸、原點（w 是不透明度）、閃光。
    struct Layer: BitwiseCopyable {
        var x = SIMD4<Float>(1, 0, 0, 0), y = SIMD4<Float>(0, 1, 0, 0), at = SIMD4<Float>(0, 0, 0, 1), light = SIMD4<Float>.zero
    }

    enum Align { case left, center, right }

    private(set) var items: [Item] = []
    var part = HUDMotion.Part.overlay
    private let atlas: TextAtlas
    private var scale: Float = 2
    var texture: (any MTLTexture)? { atlas.texture }

    init(context: GPUContext) {
        atlas = TextAtlas(context: context)
        items.reserveCapacity(512)
    }

    /// scale 是版面每 pt 的像素數。
    func begin(scale: Float) {
        items.removeAll(keepingCapacity: true)
        self.scale = scale
        atlas.beginFrame()
    }

    func rect(_ at: SIMD2<Float>, _ size: SIMD2<Float>, radius: Float = 0, stroke: Float = 0, color: SIMD4<Float>, glow: Float = 0) {
        push(0, SIMD4(at.x, at.y, size.x, size.y), SIMD4(min(radius, size.min() / 2), stroke, 0, 0), color, glow)
    }

    /// 圓頭線段；tail 是起點的濃淡。
    func line(_ from: SIMD2<Float>, _ to: SIMD2<Float>, width: Float, endWidth: Float? = nil, color: SIMD4<Float>, tail: Float = 1, glow: Float = 0) {
        push(1, SIMD4(from.x, from.y, to.x, to.y), SIMD4(width, endWidth ?? width, tail, 0), color, glow)
    }

    /// 圓弧（弧度，畫面上順時針）；tail 是起點的濃淡。
    func arc(_ center: SIMD2<Float>, radius: Float, width: Float, start: Float = 0, sweep: Float = 2 * .pi, color: SIMD4<Float>, tail: Float = 1, glow: Float = 0) {
        guard radius > 0, sweep > 0 else { return }
        push(2, SIMD4(center.x, center.y, radius, width), SIMD4(start, min(2 * .pi, sweep), tail, 0), color, glow)
    }

    func light(_ center: SIMD2<Float>, radius: Float, color: SIMD4<Float>, glow: Float = 0) {
        guard radius > 0 else { return }
        push(4, SIMD4(center.x, center.y, radius, 0), .zero, color, glow)
    }

    func meter(_ at: SIMD2<Float>, _ size: SIMD2<Float>, level: Float, hold: Float, alarm: Float) {
        push(5, SIMD4(at.x, at.y, size.x, size.y), SIMD4(level, hold, alarm, 0), SIMD4(1, 1, 1, 1), 0)
    }

    /// 等寬字逐字排、對齊像素：數字跳動時其他字一點都不動。回傳寬度。
    @discardableResult
    func text(_ string: String, _ at: SIMD2<Float>, size: Float, bold: Bool = false, color: SIMD4<Float>, align: Align = .left, glow: Float = 0) -> Float {
        let font = TextAtlas.Font(size: size, mono: true, weight: bold ? .bold : .regular)
        var width: Float = 0
        for letter in string { width += atlas.glyph(String(letter), font: font, halo: false, scale: scale)?.advance ?? 0 }
        var pen = at.x - (align == .left ? 0 : align == .center ? width / 2 : width)
        for letter in string {
            guard let glyph = atlas.glyph(String(letter), font: font, halo: false, scale: scale) else { continue }
            if glyph.size.x > 0 {
                let left = ((pen + glyph.origin.x) * scale).rounded() / scale, top = ((at.y + glyph.origin.y) * scale).rounded() / scale
                push(3, SIMD4(left, top, glyph.size.x, glyph.size.y), glyph.uv, color, glow)
            }
            pen += glyph.advance
        }
        return width
    }

    private func push(_ kind: Float, _ a: SIMD4<Float>, _ b: SIMD4<Float>, _ color: SIMD4<Float>, _ glow: Float) {
        guard color.w > 0.002 else { return }
        items.append(Item(a: a, b: b, color: color, kind: SIMD4(kind, Float(part.rawValue), glow, 0)))
    }
}
