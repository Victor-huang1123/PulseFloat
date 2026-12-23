import CoreGraphics
import CoreText
import Foundation
import Metal
import PulseFloatCore
import simd

/// 用 Core Graphics 畫一次的印刷品：VU 表的刻度盤，與沒有封面時的圓標。
@MainActor
enum VinylPrints {
    /// 指針角度（rad）：0...1 的偏轉對應左右各約 44 度；與 `v_meter` 相同。
    private static let sweep = 1.24
    private static let halfWidth = 29.5, halfHeight = 21.5, pivotY = -29.0

    private static func bitmap(_ width: Int, _ height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: SceneMaterials.sRGB,
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    }

    private static func color(_ c: SIMD3<Float>, _ alpha: Double = 1) -> CGColor {
        CGColor(srgbRed: Double(c.x), green: Double(c.y), blue: Double(c.z), alpha: alpha)
    }

    private static func line(_ text: String, size: Double, color: CGColor, tracking: Double = 0, heavy: Bool = true) -> (line: CTLine, bounds: CGRect) {
        let font = CTFontCreateUIFontForLanguage(heavy ? .emphasizedSystem : .system, size, nil) ?? CTFontCreateWithName("Helvetica Neue" as CFString, size, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            NSAttributedString.Key(kCTKernAttributeName as String): NSNumber(value: tracking),
        ]))
        return (line, CTLineGetBoundsWithOptions(line, .useGlyphPathBounds))
    }

    /// 以 (x, y) 為中心寫字。
    private static func draw(_ text: String, at point: CGPoint, size: Double, color: CGColor, tracking: Double = 0, in ctx: CGContext) {
        let made = line(text, size: size, color: color, tracking: tracking)
        ctx.textPosition = CGPoint(x: point.x - made.bounds.midX, y: point.y - made.bounds.midY)
        CTLineDraw(made.line, ctx)
    }

    /// 兩面刻度盤並排在一張 1024×373 的圖上：左邊低頻、右邊高頻。
    static func dials(_ context: GPUContext) -> (any MTLTexture)? {
        guard let ctx = bitmap(1024, 373) else { return nil }
        let unit = 512 / (halfWidth * 2)
        ctx.scaleBy(x: unit, y: unit)
        ctx.translateBy(x: halfWidth, y: halfHeight)
        dial("LOW", in: ctx)
        ctx.translateBy(x: halfWidth * 2, y: 0)
        dial("HIGH", in: ctx)
        return ctx.makeImage().flatMap { ArtworkTexture.upload($0, context: context) }
    }

    private static func dial(_ name: String, in ctx: CGContext) {
        let ink = CGColor(srgbRed: 0.07, green: 0.06, blue: 0.06, alpha: 1), red = CGColor(srgbRed: 0.80, green: 0.07, blue: 0.04, alpha: 1)
        let pivot = CGPoint(x: 0, y: pivotY), radius = 38.5
        func angle(_ deflection: Double) -> Double { .pi / 2 - (deflection - 0.5) * sweep }
        func point(_ deflection: Double, _ r: Double) -> CGPoint {
            CGPoint(x: pivot.x + cos(angle(deflection)) * r, y: pivot.y + sin(angle(deflection)) * r)
        }
        func deflection(_ vu: Double) -> Double { 0.02 + 0.93 * pow(10, (vu - 3) / 20) }
        ctx.setLineCap(.butt)
        ctx.setStrokeColor(ink)
        ctx.setLineWidth(0.55)
        ctx.addArc(center: pivot, radius: radius, startAngle: angle(deflection(-20)), endAngle: angle(deflection(0)), clockwise: true)
        ctx.strokePath()
        ctx.setStrokeColor(red)
        ctx.setLineWidth(2.2)
        ctx.addArc(center: pivot, radius: radius + 0.8, startAngle: angle(deflection(0)), endAngle: angle(deflection(3)), clockwise: true)
        ctx.strokePath()
        let marks: [(vu: Double, text: String?)] = [(-20, "20"), (-10, "10"), (-7, nil), (-5, "5"), (-4, nil), (-3, "3"), (-2, nil), (-1, nil), (0, "0"), (1, nil), (2, nil), (3, "+3")]
        for mark in marks {
            let d = deflection(mark.vu), tint = mark.vu >= 0 ? red : ink
            ctx.setStrokeColor(tint)
            ctx.setLineWidth(mark.text == nil ? 0.5 : 0.85)
            ctx.move(to: point(d, radius - 0.2))
            ctx.addLine(to: point(d, radius + (mark.text == nil ? 2.2 : 3.4)))
            ctx.strokePath()
            if let text = mark.text { draw(text, at: point(d, radius + 7.0), size: 5.3, color: tint, in: ctx) }
        }
        draw("VU", at: CGPoint(x: 0, y: -4.5), size: 7.2, color: ink, in: ctx)
        draw(name, at: CGPoint(x: -20.5, y: -16.6), size: 4.2, color: ink, tracking: 0.35, in: ctx)
    }

    /// 沒有封面時的圓標：配色的紙、一圈細線與沿著圓弧排的字。
    static func label(_ colors: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>), context: GPUContext) -> (any MTLTexture)? {
        let side = 512
        guard let ctx = bitmap(side, side) else { return nil }
        ctx.scaleBy(x: Double(side) / 200, y: Double(side) / 200)
        ctx.translateBy(x: 100, y: 100)
        let dark = colors.0 * 0.12 + SIMD3<Float>(repeating: 0.03)
        let paper = lifted(colors.1, 0.12), cream = SIMD3<Float>(0.95, 0.92, 0.86)
        ctx.setFillColor(color(cream))
        ctx.fill(CGRect(x: -100, y: -100, width: 200, height: 200))
        // 下半是配色，上半是米白紙；中間的色帶讓轉動一眼看得出來。
        ctx.setFillColor(color(paper))
        ctx.fill(CGRect(x: -100, y: -100, width: 200, height: 92))
        ctx.setFillColor(color(colors.2))
        ctx.fill(CGRect(x: -100, y: -8, width: 200, height: 7))
        ctx.setFillColor(color(dark))
        ctx.fill(CGRect(x: -100, y: -1, width: 200, height: 2.4))
        ctx.setStrokeColor(color(dark, 0.55))
        ctx.setLineWidth(1)
        ctx.strokeEllipse(in: CGRect(x: -91, y: -91, width: 182, height: 182))
        draw("PULSEFLOAT", at: CGPoint(x: 0, y: 56), size: 21, color: color(dark), tracking: 1.4, in: ctx)
        draw("STEREO", at: CGPoint(x: -52, y: 18), size: 10.5, color: color(dark), tracking: 1.2, in: ctx)
        draw("33⅓ RPM", at: CGPoint(x: 53, y: 18), size: 10.5, color: color(dark), tracking: 0.6, in: ctx)
        draw("LONG PLAY", at: CGPoint(x: 0, y: -52), size: 13, color: color(dark), tracking: 2, in: ctx)
        draw("SIDE A", at: CGPoint(x: 0, y: -71), size: 9.5, color: color(dark), tracking: 1.6, in: ctx)
        return ctx.makeImage().flatMap { ArtworkTexture.upload($0, context: context) }
    }
}
