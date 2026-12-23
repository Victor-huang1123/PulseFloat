import CoreGraphics
import CoreText
import Foundation
import Metal
import PulseFloatCore

/// 畫一次就不再改變的筆墨：右下角的坡岸與古松、一葉小舟、朱印。單通道遮罩，著色器再上墨色或泥金。
/// 圖集 1024 × 512：左半是古松，右上是小舟，右下是印章。
@MainActor
enum InkArt {
    static let width = 1024, height = 512

    static func makeTexture(_ context: GPUContext) -> (any MTLTexture)? {
        guard let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                     space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        // y 向下，與著色器一致。
        canvas.translateBy(x: 0, y: CGFloat(height))
        canvas.scaleBy(x: 1, y: -1)
        canvas.setLineCap(.round)
        canvas.setLineJoin(.round)
        canvas.saveGState()
        canvas.clip(to: CGRect(x: 0, y: 0, width: 508, height: 512))
        drawPine(canvas)
        canvas.restoreGState()
        drawBoat(canvas)
        drawSeal(canvas)
        return upload(canvas, context)
    }

    // MARK: - 古松

    private static func drawPine(_ canvas: CGContext) {
        var random = Dice(state: 41)
        // 坡岸：三塊由遠到近、由高到低的石頭，頂上一筆濃，往下幾筆順著石面。
        drawRock(canvas, [CGPoint(x: 300, y: 470), CGPoint(x: 352, y: 424), CGPoint(x: 420, y: 402), CGPoint(x: 470, y: 388), CGPoint(x: 540, y: 392)], &random)
        drawRock(canvas, [CGPoint(x: 214, y: 500), CGPoint(x: 262, y: 462), CGPoint(x: 318, y: 446), CGPoint(x: 366, y: 456), CGPoint(x: 408, y: 492), CGPoint(x: 424, y: 520)], &random)
        drawRock(canvas, [CGPoint(x: 366, y: 520), CGPoint(x: 398, y: 474), CGPoint(x: 446, y: 450), CGPoint(x: 540, y: 446)], &random)
        drawRock(canvas, [CGPoint(x: 120, y: 516), CGPoint(x: 156, y: 494), CGPoint(x: 204, y: 486), CGPoint(x: 246, y: 498), CGPoint(x: 268, y: 520)], &random)

        // 主幹向左探出，枝條橫展；兩株一高一低。
        let trunk = [CGPoint(x: 404, y: 424), CGPoint(x: 388, y: 366), CGPoint(x: 408, y: 306), CGPoint(x: 374, y: 246), CGPoint(x: 330, y: 194), CGPoint(x: 316, y: 128), CGPoint(x: 282, y: 84)]
        let small = [CGPoint(x: 452, y: 408), CGPoint(x: 458, y: 350), CGPoint(x: 438, y: 296), CGPoint(x: 456, y: 240)]
        let branches: [[CGPoint]] = [
            [CGPoint(x: 398, y: 326), CGPoint(x: 330, y: 312), CGPoint(x: 262, y: 322), CGPoint(x: 196, y: 306)],
            [CGPoint(x: 372, y: 244), CGPoint(x: 302, y: 246), CGPoint(x: 238, y: 230), CGPoint(x: 166, y: 236)],
            [CGPoint(x: 352, y: 216), CGPoint(x: 410, y: 190), CGPoint(x: 462, y: 182)],
            [CGPoint(x: 324, y: 164), CGPoint(x: 268, y: 160), CGPoint(x: 214, y: 146)],
            [CGPoint(x: 318, y: 134), CGPoint(x: 366, y: 112), CGPoint(x: 402, y: 104)]
        ]
        // 雙鉤：外緣濃、中間留淡，幹才有圓度。
        stroke(canvas, trunk, from: 25, to: 7, gray: 0.97)
        stroke(canvas, trunk.map { CGPoint(x: $0.x + 2, y: $0.y) }, from: 16, to: 1.5, gray: 0.46)
        stroke(canvas, small, from: 14, to: 4, gray: 0.78)
        for branch in branches { stroke(canvas, branch, from: 9, to: 3, gray: 0.88) }
        // 樹皮。
        for i in 0..<9 {
            let t = CGFloat(i) / 9, p = point(on: trunk, at: 0.04 + t * 0.62)
            stroke(canvas, [CGPoint(x: p.x - 7, y: p.y + 6), CGPoint(x: p.x, y: p.y + 2), CGPoint(x: p.x + 5, y: p.y - 5)], from: 3.4, to: 1.4, gray: 0.9)
        }
        let pads: [(x: CGFloat, y: CGFloat, r: CGFloat)] = [
            (196, 300, 46), (254, 304, 50), (322, 296, 44), (160, 228, 44), (222, 218, 54), (292, 230, 46), (464, 170, 46), (412, 176, 44),
            (208, 138, 42), (262, 142, 46), (404, 94, 42), (356, 100, 42), (282, 74, 48), (318, 64, 36), (456, 228, 42), (430, 282, 36), (482, 262, 34)]
        for pad in pads { drawNeedles(canvas, pad.x, pad.y, pad.r, &random) }
    }

    private static func drawRock(_ canvas: CGContext, _ crest: [CGPoint], _ random: inout Dice) {
        let body = CGMutablePath(), steps = 24
        for i in 0...steps {
            let p = point(on: crest, at: CGFloat(i) / CGFloat(steps))
            if i == 0 { body.move(to: p) } else { body.addLine(to: p) }
        }
        body.addLine(to: CGPoint(x: point(on: crest, at: 1).x, y: 540))
        body.addLine(to: CGPoint(x: point(on: crest, at: 0).x, y: 540))
        body.closeSubpath()
        canvas.addPath(body)
        canvas.setFillColor(gray: 0.30, alpha: 1)
        canvas.fillPath()
        for i in 0..<15 {
            let t = (CGFloat(i) + random.next(0.1...0.9)) / 15, p = point(on: crest, at: t), lean = (t - 0.42) * 46, drop = random.next(20...54)
            stroke(canvas, [CGPoint(x: p.x, y: p.y + 6), CGPoint(x: p.x + lean * 0.7, y: p.y + drop * 0.55), CGPoint(x: p.x + lean, y: p.y + drop)],
                   from: random.next(4...8), to: 1, gray: random.next(0.5...0.82))
        }
        stroke(canvas, crest, from: 6, to: 8, gray: 0.96)
    }

    /// 一團松針：扁的傘形，外緣是放射的細針，底部較濃。
    private static func drawNeedles(_ canvas: CGContext, _ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ random: inout Dice) {
        canvas.setFillColor(gray: 0.44, alpha: 0.9)
        canvas.fillEllipse(in: CGRect(x: x - r * 0.72, y: y - r * 0.34, width: r * 1.44, height: r * 0.46))
        for i in 0..<4 {
            let cx = x + (CGFloat(i) - 1.5) * r * 0.42, cy = y + random.next(-4...4)
            for j in 0..<15 {
                let angle = .pi * (0.04 + 0.92 * CGFloat(j) / 14) + random.next(-0.05...0.05)
                let reach = r * 0.60 * random.next(0.82...1.08)
                stroke(canvas, [CGPoint(x: cx, y: cy), CGPoint(x: cx - cos(angle) * reach, y: cy - sin(angle) * reach * 0.80)], from: 3.6, to: 1.6,
                       gray: random.next(0.72...1.0))
            }
        }
    }

    // MARK: - 小舟

    private static func drawBoat(_ canvas: CGContext) {
        canvas.saveGState()
        canvas.translateBy(x: 512, y: 0)
        canvas.clip(to: CGRect(x: 4, y: 4, width: 504, height: 248))
        let hull = CGMutablePath()
        hull.move(to: CGPoint(x: 40, y: 172))
        hull.addCurve(to: CGPoint(x: 476, y: 158), control1: CGPoint(x: 140, y: 212), control2: CGPoint(x: 360, y: 212))
        hull.addCurve(to: CGPoint(x: 100, y: 226), control1: CGPoint(x: 420, y: 236), control2: CGPoint(x: 220, y: 246))
        hull.addCurve(to: CGPoint(x: 40, y: 172), control1: CGPoint(x: 70, y: 216), control2: CGPoint(x: 52, y: 194))
        canvas.addPath(hull)
        canvas.setFillColor(gray: 1, alpha: 1)
        canvas.fillPath()
        // 竹篷。
        let roof = CGMutablePath()
        roof.move(to: CGPoint(x: 226, y: 198))
        roof.addCurve(to: CGPoint(x: 388, y: 196), control1: CGPoint(x: 236, y: 104), control2: CGPoint(x: 374, y: 104))
        roof.closeSubpath()
        canvas.addPath(roof)
        canvas.setFillColor(gray: 0.62, alpha: 1)
        canvas.fillPath()
        canvas.addPath(roof)
        canvas.setStrokeColor(gray: 1, alpha: 1)
        canvas.setLineWidth(9)
        canvas.strokePath()
        // 船頭的人與長篙。
        canvas.setFillColor(gray: 1, alpha: 1)
        canvas.fillEllipse(in: CGRect(x: 122, y: 76, width: 26, height: 28))
        stroke(canvas, [CGPoint(x: 104, y: 86), CGPoint(x: 135, y: 68), CGPoint(x: 166, y: 86)], from: 9, to: 9, gray: 1)
        stroke(canvas, [CGPoint(x: 136, y: 108), CGPoint(x: 140, y: 150), CGPoint(x: 142, y: 196)], from: 24, to: 32, gray: 0.95)
        stroke(canvas, [CGPoint(x: 178, y: 20), CGPoint(x: 120, y: 128), CGPoint(x: 66, y: 236)], from: 6, to: 7, gray: 0.95)
        canvas.restoreGState()
    }

    // MARK: - 印章

    private static func drawSeal(_ canvas: CGContext) {
        var random = Dice(state: 7)
        canvas.saveGState()
        canvas.translateBy(x: 512, y: 256)
        canvas.setFillColor(gray: 1, alpha: 1)
        canvas.addPath(CGPath(roundedRect: CGRect(x: 14, y: 14, width: 228, height: 228), cornerWidth: 26, cornerHeight: 26, transform: nil))
        canvas.fillPath()
        // 白文「音」：字是留出來的紙色。
        canvas.setBlendMode(.copy)
        let font = CTFontCreateWithName("STSongti-TC-Black" as CFString, 196, nil)
        let text = NSAttributedString(string: "音", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)])
        let line = CTLineCreateWithAttributedString(text)
        let box = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        canvas.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        canvas.textPosition = CGPoint(x: 128 - box.midX, y: 128 + box.midY)
        CTLineDraw(line, canvas)
        // 邊角磨損。
        canvas.setFillColor(gray: 0, alpha: 1)
        for _ in 0..<34 {
            let along = random.next(10...246), side = Int(random.next(0...3.99)), r = random.next(1.5...6)
            let p = switch side {
            case 0: CGPoint(x: along, y: 15)
            case 1: CGPoint(x: along, y: 241)
            case 2: CGPoint(x: 15, y: along)
            default: CGPoint(x: 241, y: along)
            }
            canvas.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
        }
        canvas.restoreGState()
    }

    // MARK: - 筆

    /// 一筆：沿折線（Catmull-Rom 平滑）由粗到細。
    private static func stroke(_ canvas: CGContext, _ points: [CGPoint], from: CGFloat, to: CGFloat, gray: CGFloat) {
        canvas.setStrokeColor(gray: gray, alpha: 1)
        let steps = max(2, points.count * 7)
        var last = point(on: points, at: 0)
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps), next = point(on: points, at: t)
            canvas.setLineWidth(from + (to - from) * t)
            canvas.move(to: last)
            canvas.addLine(to: next)
            canvas.strokePath()
            last = next
        }
    }

    private static func point(on points: [CGPoint], at t: CGFloat) -> CGPoint {
        let position = min(1, max(0, t)) * CGFloat(points.count - 1), i = min(points.count - 2, Int(position)), f = position - CGFloat(i)
        let a = points[max(0, i - 1)], b = points[i], c = points[i + 1], d = points[min(points.count - 1, i + 2)]
        func blend(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> CGFloat {
            0.5 * (2 * b + (c - a) * f + (2 * a - 5 * b + 4 * c - d) * f * f + (3 * b - a - 3 * c + d) * f * f * f)
        }
        return CGPoint(x: blend(a.x, b.x, c.x, d.x), y: blend(a.y, b.y, c.y, d.y))
    }

    /// 決定性的亂數：每次都畫出同一棵樹。
    private struct Dice {
        var state: UInt64
        mutating func next(_ range: ClosedRange<CGFloat>) -> CGFloat {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return range.lowerBound + (range.upperBound - range.lowerBound) * CGFloat(state >> 40) / CGFloat(1 << 24)
        }
    }

    // MARK: - 上傳

    /// 各級 mip 由 CPU 平均出來：畫面上只有幾十像素大，不縮小會出現鋸齒。
    private static func upload(_ canvas: CGContext, _ context: GPUContext) -> (any MTLTexture)? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: width, height: height, mipmapped: true)
        descriptor.usage = .shaderRead
        descriptor.storageMode = context.uploadStorageMode
        descriptor.mipmapLevelCount = 6
        guard let texture = context.device.makeTexture(descriptor: descriptor), let data = canvas.data else { return nil }
        texture.label = "ink art"
        let bytes = data.assumingMemoryBound(to: UInt8.self), stride = canvas.bytesPerRow
        var level = [UInt8](repeating: 0, count: width * height)
        var y = 0
        while y < height {
            var x = 0
            while x < width { level[y * width + x] = bytes[y * stride + x]; x += 1 }
            y += 1
        }
        var w = width, h = height, mip = 0
        while mip < 6 {
            texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: mip, withBytes: level, bytesPerRow: w)
            var smaller = [UInt8](repeating: 0, count: w / 2 * (h / 2))
            y = 0
            while y < h / 2 {
                var x = 0
                while x < w / 2 {
                    let i = y * 2 * w + x * 2
                    smaller[y * (w / 2) + x] = UInt8((Int(level[i]) + Int(level[i + 1]) + Int(level[i + w]) + Int(level[i + w + 1]) + 2) / 4)
                    x += 1
                }
                y += 1
            }
            level = smaller
            w /= 2
            h /= 2
            mip += 1
        }
        return texture
    }
}
