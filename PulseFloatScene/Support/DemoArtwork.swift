import CoreGraphics
import Foundation
import PulseFloatCore

/// 程式畫出來的示範封面（沒有任何版權素材）；給截圖、測試與影片使用。
public enum DemoArtwork {
    /// variant 0：夕陽與海、1：幾何唱片、2：霓虹波形。
    public static func image(_ variant: Int = 0, side: Int = 512) -> CGImage? {
        guard side > 0, let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: SceneMaterials.sRGB,
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let s = CGFloat(side)
        func color(_ r: Int, _ g: Int, _ b: Int, _ a: CGFloat = 1) -> CGColor { RGB(red: r, green: g, blue: b).cgColor(alpha: a) }
        func vertical(_ colors: [CGColor], _ rect: CGRect) {
            guard let gradient = CGGradient(colorsSpace: SceneMaterials.sRGB, colors: colors as CFArray, locations: nil) else { return }
            ctx.saveGState()
            ctx.clip(to: rect)
            ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: rect.maxY), end: CGPoint(x: 0, y: rect.minY), options: [])
            ctx.restoreGState()
        }
        switch abs(variant) % 3 {
        case 0:
            vertical([color(38, 20, 72), color(214, 62, 108), color(255, 176, 74)], CGRect(x: 0, y: s * 0.36, width: s, height: s * 0.64))
            ctx.setFillColor(color(255, 232, 170))
            ctx.fillEllipse(in: CGRect(x: s * 0.31, y: s * 0.34, width: s * 0.38, height: s * 0.38))
            vertical([color(120, 40, 96), color(22, 14, 48)], CGRect(x: 0, y: 0, width: s, height: s * 0.38))
            var i = 0
            while i < 9 {
                let y = s * (0.34 - CGFloat(i) * 0.036), w = s * (0.36 - CGFloat(i) * 0.028)
                ctx.setFillColor(color(255, 200, 130, 0.75 - CGFloat(i) * 0.07))
                ctx.fill(CGRect(x: s / 2 - w / 2 + (i % 2 == 0 ? s * 0.02 : -s * 0.02), y: y, width: w, height: s * 0.012))
                i += 1
            }
        case 1:
            ctx.setFillColor(color(238, 230, 214)); ctx.fill(CGRect(x: 0, y: 0, width: s, height: s))
            ctx.setFillColor(color(18, 92, 122)); ctx.fillEllipse(in: CGRect(x: s * 0.10, y: s * 0.22, width: s * 0.62, height: s * 0.62))
            ctx.setFillColor(color(236, 92, 58)); ctx.fillEllipse(in: CGRect(x: s * 0.42, y: s * 0.12, width: s * 0.44, height: s * 0.44))
            ctx.setFillColor(color(246, 190, 66)); ctx.fill(CGRect(x: s * 0.62, y: s * 0.62, width: s * 0.26, height: s * 0.26))
            ctx.setStrokeColor(color(238, 230, 214)); ctx.setLineWidth(s * 0.006)
            var r = s * 0.06
            while r < s * 0.30 { ctx.strokeEllipse(in: CGRect(x: s * 0.41 - r, y: s * 0.53 - r, width: r * 2, height: r * 2)); r += s * 0.03 }
        default:
            vertical([color(8, 8, 26), color(28, 8, 56)], CGRect(x: 0, y: 0, width: s, height: s))
            let lines = [color(0, 245, 212), color(241, 91, 181), color(155, 93, 229), color(254, 228, 64)]
            var line = 0
            while line < lines.count {
                ctx.setStrokeColor(lines[line]); ctx.setLineWidth(s * 0.018)
                var x: CGFloat = 0
                while x <= s {
                    let y = s * 0.5 + sin(x / s * 9 + CGFloat(line) * 0.9) * s * (0.10 + 0.07 * CGFloat(line)) * sin(x / s * .pi)
                    if x == 0 { ctx.move(to: CGPoint(x: x, y: y)) } else { ctx.addLine(to: CGPoint(x: x, y: y)) }
                    x += s / 128
                }
                ctx.strokePath()
                line += 1
            }
        }
        return ctx.makeImage()
    }

    /// 程式畫的 App 圖示（圓角方形、透明背景），種類是 `.appIcon`。
    public static func appIcon(side: Int = 256) -> CenterArtwork? {
        guard side > 0, let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: SceneMaterials.sRGB,
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let gradient = CGGradient(colorsSpace: SceneMaterials.sRGB, colors: [RGB(red: 88, green: 214, blue: 141).cgColor(), RGB(red: 16, green: 122, blue: 87).cgColor()] as CFArray,
                                        locations: nil) else { return nil }
        let s = CGFloat(side)
        let body = CGRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8)
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: body, cornerWidth: s * 0.18, cornerHeight: s * 0.18, transform: nil))
        ctx.clip()
        ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: s), end: .zero, options: [])
        ctx.restoreGState()
        // 白色的音符：符頭、符桿與旗。
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: s * 0.33, y: s * 0.27, width: s * 0.19, height: s * 0.15))
        ctx.fill(CGRect(x: s * 0.485, y: s * 0.34, width: s * 0.035, height: s * 0.38))
        ctx.move(to: CGPoint(x: s * 0.485, y: s * 0.72))
        ctx.addQuadCurve(to: CGPoint(x: s * 0.68, y: s * 0.50), control: CGPoint(x: s * 0.66, y: s * 0.66))
        ctx.addQuadCurve(to: CGPoint(x: s * 0.52, y: s * 0.60), control: CGPoint(x: s * 0.62, y: s * 0.59))
        ctx.closePath()
        ctx.fillPath()
        return ctx.makeImage().map { CenterArtwork(id: "demo-app", image: $0, kind: .appIcon) }
    }

    /// 包成 `CenterArtwork`。
    public static func artwork(_ variant: Int = 0) -> CenterArtwork? {
        image(variant).map { CenterArtwork(id: "demo-\(variant)", image: $0, kind: .cover) }
    }
}
