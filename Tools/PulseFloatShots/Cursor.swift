import CoreGraphics
import Foundation
import PulseFloatScene

/// 示範用的游標：看影片的人才知道畫面在回應什麼。App 自己不畫游標。
///
/// `ctx` 的原點在左下角；`tip` 是箭頭尖端離左上角的像素距離，`scale` 是每 pt 幾個像素。按下時箭頭縮一下，尖端散出一圈細光。
func drawCursor(_ ctx: CGContext, tip: CGPoint, canvasHeight: Int, scale: CGFloat, sincePress: Double) {
    ctx.saveGState()
    defer { ctx.restoreGState() }
    ctx.translateBy(x: tip.x, y: CGFloat(canvasHeight) - tip.y)
    ctx.scaleBy(x: scale, y: -scale)
    if sincePress < 0.4 {
        let t = CGFloat(sincePress / 0.4), radius = 4 + 13 * (1 - (1 - t) * (1 - t))
        let ring = CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2)
        ctx.setLineWidth(1.6 * (1 - t) + 0.3)
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.75 * (1 - t)))
        ctx.strokeEllipse(in: ring)
    }
    let squeeze = CGFloat(1 - 0.18 * exp(-pow((sincePress - 0.04) / 0.09, 2)))
    ctx.scaleBy(x: squeeze, y: squeeze)
    let arrow = CGMutablePath()
    arrow.move(to: .zero)
    arrow.addLine(to: CGPoint(x: 12.6, y: 9.6))
    arrow.addQuadCurve(to: CGPoint(x: 5.6, y: 12), control: CGPoint(x: 7.4, y: 9.9))
    arrow.addQuadCurve(to: CGPoint(x: 1.4, y: 17), control: CGPoint(x: 3.4, y: 13.9))
    arrow.closeSubpath()
    ctx.setLineJoin(.round)
    ctx.setShadow(offset: CGSize(width: 0, height: -1.2 * scale), blur: 3 * scale, color: CGColor(gray: 0, alpha: 0.5))
    ctx.setStrokeColor(CGColor(srgbRed: 0.05, green: 0.06, blue: 0.09, alpha: 0.95))
    ctx.setLineWidth(3)
    ctx.addPath(arrow)
    ctx.strokePath()
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
    ctx.setLineWidth(0.9)
    ctx.addPath(arrow)
    ctx.drawPath(using: .fillStroke)
}

extension PointerPlayer {
    /// 在 `ctx` 裡的畫面（左上角在 `origin`，每 pt `scale` 個像素）畫出游標；不在畫面上時不畫。
    func draw(in ctx: CGContext, origin: CGPoint = .zero, canvasHeight: Int, scale: CGFloat, size: CGFloat = 1) {
        guard let cursor else { return }
        drawCursor(ctx, tip: CGPoint(x: origin.x + CGFloat(cursor.x) * scale, y: origin.y + CGFloat(cursor.y) * scale),
                   canvasHeight: canvasHeight, scale: scale * size, sincePress: sincePress)
    }
}
