import Foundation
import simd

/// 「森林」一章的圖稿。
extension PopupArt {
    /// 一層層的針葉：tiers 層，由頂端往下變寬，邊緣是參差的尖角。
    private static func firTiers(_ d: inout PopupDrawing, top: Float, bottom: Float, half: Float, tiers: Int, slim: Float) {
        for i in 0..<tiers {
            let t = Float(i) / Float(tiers), next = Float(i + 1) / Float(tiers)
            let peak = top - (top - bottom) * t * 0.98, base = top - (top - bottom) * next - 0.05
            let w = half * (0.34 + 0.66 * pow(next, slim)), sway: Float = i % 2 == 0 ? 0.012 : -0.012
            d.poly(.cut, [[sway * 0.4, peak + 0.02], [w * 0.5 + sway, (peak + base) * 0.5 + 0.015], [w, base], [w * 0.66, base + 0.028], [w * 0.40, base - 0.018],
                          [w * 0.14, base + 0.022], [-w * 0.18, base - 0.016], [-w * 0.46, base + 0.026], [-w * 0.72, base - 0.004], [-w, base + 0.012], [-w * 0.5 + sway, (peak + base) * 0.5 + 0.015]])
            // 受光的半邊貼一片淺色的紙。
            d.poly(.first, [[-0.004, peak - 0.03], [-0.004, base + 0.045], [-w * 0.42, base + 0.05], [-w * 0.78, base + 0.035]])
        }
    }

    var forest: PopupDrawing {
        switch self {
        case .fir:
            var d = PopupDrawing(0.60, 2.6, pixels: 432)
            d.line(.cut, 0, -0.1, 0, 2.3, 0.035)
            Self.firTiers(&d, top: 2.54, bottom: 0.05, half: 0.27, tiers: 11, slim: 0.55)
            return d
        case .spruce:
            var d = PopupDrawing(0.46, 2.6, pixels: 432)
            d.line(.cut, 0, -0.1, 0, 2.3, 0.03)
            Self.firTiers(&d, top: 2.55, bottom: 0.05, half: 0.20, tiers: 15, slim: 0.4)
            return d
        case .birch:
            var d = PopupDrawing(0.60, 2.6, pixels: 432)
            d.poly(.cut, [[-0.040, -0.1], [-0.026, 2.1], [0.026, 2.1], [0.040, -0.1]])
            for (x, y, r) in [(0, 2.36, 0.16), (-0.13, 2.22, 0.13), (0.13, 2.20, 0.14), (0.02, 2.10, 0.17), (-0.09, 2.02, 0.11), (0.12, 2.02, 0.10)] as [(Float, Float, Float)] {
                d.disc(.cut, x, y, r)
                d.disc(.first, x, y, r + 0.01)
            }
            for (x, y, r) in [(-0.05, 2.38, 0.09), (-0.15, 2.23, 0.07), (0.08, 2.19, 0.085), (-0.03, 2.07, 0.07)] as [(Float, Float, Float)] { d.disc(.second, x, y, r) }
            for k in 0..<14 {
                let y = 0.10 + Float(k) * 0.135, side: Float = k % 2 == 0 ? -1 : 1
                d.line(.line, side * 0.034, y, side * 0.006, y + 0.008, 0.008)
            }
            d.line(.cut, 0.01, 1.72, 0.12, 1.90, 0.010)
            d.line(.cut, -0.01, 1.55, -0.10, 1.70, 0.008)
            return d
        case .poplar:
            var d = PopupDrawing(0.42, 2.6, pixels: 432)
            d.line(.cut, 0, -0.1, 0, 1.0, 0.026)
            d.curve(.cut, [[0, 2.54], [0.09, 2.30], [0.15, 1.85], [0.165, 1.35], [0.13, 0.85], [0.06, 0.52], [-0.06, 0.50], [-0.13, 0.85], [-0.165, 1.35], [-0.15, 1.85], [-0.09, 2.30]])
            d.curve(.first, [[-0.015, 2.42], [-0.015, 1.6], [-0.015, 0.70], [-0.10, 0.90], [-0.135, 1.35], [-0.12, 1.82], [-0.07, 2.22]])
            for k in 0..<9 {
                let y = 0.72 + Float(k) * 0.18, w = 0.09 - abs(Float(k) - 3.5) * 0.009
                d.line(.line, 0, y, w, y + 0.10, 0.004)
                d.line(.line, 0, y + 0.03, -w, y + 0.13, 0.004)
            }
            d.line(.line, 0, 0.5, 0, 2.3, 0.005)
            return d
        case .castle:
            var d = PopupDrawing(2.1, 2.3, pixels: 384)
            let towers: [(Float, Float, Float, Float)] = [(0, 0.20, 1.52, 0.60), (-0.40, 0.13, 1.18, 0.44), (0.42, 0.14, 1.32, 0.46), (-0.74, 0.17, 0.80, 0.46), (0.78, 0.15, 0.90, 0.42)]
            d.box(.cut, -0.86, -0.1, 0.88, 0.62)
            for k in 0..<10 { d.box(.cut, -0.86 + Float(k) * 0.18, 0.6, -0.76 + Float(k) * 0.18, 0.70) }
            for (x, w, h, roof) in towers {
                d.box(.cut, x - w, -0.1, x + w, h)
                d.box(.cut, x - w - 0.03, h - 0.10, x + w + 0.03, h)
                d.poly(.cut, [[x - w - 0.055, h - 0.01], [x, h + roof], [x + w + 0.055, h - 0.01]])
                d.poly(.first, [[x - w - 0.09, h], [x, h + roof + 0.03], [x + w + 0.09, h]])
                d.line(.cut, x, h + roof - 0.06, x, h + roof + 0.12, 0.009)
                d.poly(.cut, [[x, h + roof + 0.12], [x + 0.12, h + roof + 0.085], [x, h + roof + 0.05]])
                d.poly(.second, [[x + 0.005, h + roof + 0.13], [x + 0.13, h + roof + 0.085], [x + 0.005, h + roof + 0.04]])
                d.box(.second, x - 0.035, h - 0.36, x + 0.035, h - 0.20, round: 0.035)
                d.line(.line, x - w, h - 0.11, x + w, h - 0.11, 0.006)
            }
            d.windows(.second, columns: [-0.08, 0.08], from: 0.86, to: 0.86, step: 1, w: 0.06, h: 0.15, round: 0.03)
            d.box(.line, -0.13, -0.1, 0.13, 0.34, round: 0.12)
            return d
        case .hills:
            var d = PopupDrawing(5.0, 1.2, pixels: 164)
            d.curve(.cut, [[-2.45, 0.42], [-1.9, 0.80], [-1.35, 0.62], [-0.8, 0.95], [-0.2, 0.60], [0.35, 0.72], [0.95, 0.52], [1.6, 0.88], [2.1, 0.58], [2.45, 0.44], [2.44, -0.2], [0, -0.25], [-2.44, -0.2]])
            for k in 0..<22 {
                let x = -2.3 + Float(k) * 0.215, y = 0.62 + 0.20 * sin(x * 2.5 + 1.2) * sin(x * 1.1), h = 0.16 + 0.08 * abs(sin(Float(k) * 1.9))
                d.poly(.cut, [[x - 0.07, y - 0.2], [x, y + h], [x + 0.07, y - 0.2]])
            }
            d.curve(.first, [[-2.5, 0.16], [-1.6, 0.42], [-0.9, 0.24], [0.1, 0.40], [1.0, 0.22], [1.9, 0.40], [2.5, 0.2], [2.5, -0.3], [0, -0.4], [-2.5, -0.3]])
            return d
        case .bigFir:
            var d = PopupDrawing(1.20, 2.4, pixels: 320)
            d.line(.cut, 0, -0.1, 0, 2.0, 0.055)
            Self.firTiers(&d, top: 2.34, bottom: 0.22, half: 0.56, tiers: 7, slim: 0.75)
            return d
        case .mushroom:
            var d = PopupDrawing(0.60, 0.56, pixels: 160)
            d.curve(.cut, [[-0.055, 0.30], [-0.045, 0.16], [-0.085, -0.05], [0.085, -0.05], [0.045, 0.16], [0.055, 0.30]])
            d.curve(.cut, [[-0.27, 0.27], [-0.23, 0.42], [-0.08, 0.53], [0.08, 0.53], [0.23, 0.42], [0.27, 0.27], [0, 0.245]])
            d.curve(.first, [[-0.28, 0.28], [-0.24, 0.43], [-0.08, 0.55], [0.08, 0.55], [0.24, 0.43], [0.28, 0.28], [0, 0.262]])
            for (x, y, r) in [(-0.13, 0.40, 0.040), (0.02, 0.46, 0.034), (0.14, 0.37, 0.042), (0.00, 0.34, 0.026)] as [(Float, Float, Float)] { d.disc(.second, x, y, r) }
            return d
        case .fern:
            var d = PopupDrawing(2.6, 0.50, pixels: 120)
            d.box(.cut, -1.24, -0.1, 1.24, 0.06)
            for i in 0..<31 {
                let x = -1.2 + Float(i) * 0.08, lean = 0.10 * sin(Float(i) * 2.1), h = 0.22 + 0.20 * abs(sin(Float(i) * 1.37))
                d.poly(.cut, [[x - 0.035, 0], [x + lean * 0.4 - 0.022, h * 0.55], [x + lean, h], [x + lean * 0.4 + 0.022, h * 0.55], [x + 0.035, 0]])
                if i % 3 == 0 { d.poly(.first, [[x - 0.035, 0], [x + lean * 0.4 - 0.022, h * 0.55], [x + lean, h], [x + 0.004, 0]]) }
            }
            return d
        case .deer:
            var d = PopupDrawing(0.80, 0.92, pixels: 184)
            d.curve(.cut, [[-0.27, 0.62], [-0.18, 0.67], [-0.12, 0.60], [-0.06, 0.47], [0.10, 0.44], [0.26, 0.46], [0.33, 0.38], [0.29, 0.28], [0.12, 0.27], [-0.05, 0.27], [-0.15, 0.36], [-0.20, 0.52], [-0.30, 0.55]])
            for (x, k) in [(-0.09, -0.01), (-0.02, 0.02), (0.21, 0.02), (0.28, -0.015)] as [(Float, Float)] { d.poly(.cut, [[x - 0.03, 0.34], [x + k - 0.013, -0.05], [x + k + 0.013, -0.05], [x + 0.035, 0.34]]) }
            for (x0, y0, x1, y1) in [(-0.16, 0.64, -0.10, 0.76), (-0.10, 0.76, -0.12, 0.90), (-0.10, 0.76, 0.00, 0.86), (-0.13, 0.70, -0.02, 0.74),
                                     (-0.19, 0.65, -0.24, 0.77), (-0.24, 0.77, -0.20, 0.90), (-0.24, 0.77, -0.33, 0.86), (-0.22, 0.72, -0.31, 0.75)] as [(Float, Float, Float, Float)] {
                d.line(.cut, x0, y0, x1, y1, 0.011)
            }
            d.poly(.cut, [[0.31, 0.44], [0.38, 0.42], [0.32, 0.36]])
            for (x, y) in [(0.02, 0.40), (0.10, 0.36), (0.17, 0.41), (0.24, 0.37)] as [(Float, Float)] { d.disc(.first, x, y, 0.017) }
            d.disc(.line, -0.225, 0.605, 0.011)
            return d
        case .dragonHead:
            var d = PopupDrawing(1.0, 0.76, pixels: 264)
            d.curve(.cut, [[-0.46, 0.30], [-0.42, 0.40], [-0.26, 0.42], [-0.12, 0.54], [0.06, 0.56], [0.24, 0.48], [0.40, 0.40], [0.42, 0.20], [0.26, 0.12], [0.08, 0.18], [-0.04, 0.24], [-0.24, 0.26]])
            d.curve(.cut, [[-0.36, 0.13], [-0.20, 0.20], [0.02, 0.24], [0.16, 0.20], [0.10, 0.09], [-0.10, 0.08], [-0.28, 0.08]])
            d.poly(.cut, [[0.00, 0.50], [0.34, 0.74], [0.16, 0.46]])
            d.poly(.cut, [[0.14, 0.46], [0.47, 0.60], [0.28, 0.40]])
            d.poly(.first, [[0.02, 0.50], [0.34, 0.74], [0.15, 0.465]])
            d.poly(.first, [[0.16, 0.455], [0.47, 0.60], [0.27, 0.41]])
            for k in 0..<5 {
                let x = -0.38 + Float(k) * 0.075
                d.poly(.cut, [[x - 0.02, 0.285], [x, 0.215], [x + 0.02, 0.285]])
                d.poly(.second, [[x - 0.018, 0.27], [x, 0.215], [x + 0.018, 0.27]])
            }
            d.oval(.second, -0.05, 0.43, 0.055, 0.040)
            d.oval(.line, -0.055, 0.43, 0.014, 0.036)
            d.disc(.line, -0.41, 0.355, 0.016)
            for k in 0..<3 { d.line(.line, 0.14 + Float(k) * 0.08, 0.24, 0.17 + Float(k) * 0.08, 0.36, 0.005) }
            return d
        case .dragonPlate:
            var d = PopupDrawing(0.72, 0.86, pixels: 184)
            d.curve(.cut, [[0, 0.62], [0.20, 0.58], [0.31, 0.38], [0.24, 0.14], [0, 0.04], [-0.24, 0.14], [-0.31, 0.38], [-0.20, 0.58]])
            d.poly(.cut, [[-0.10, 0.56], [0, 0.84], [0.10, 0.56]])
            d.poly(.first, [[-0.09, 0.60], [0, 0.85], [0.09, 0.60]])
            d.oval(.second, 0, 0.26, 0.15, 0.19)
            for k in 0..<3 { d.line(.line, -0.14, 0.17 + Float(k) * 0.08, 0.14, 0.17 + Float(k) * 0.08, 0.005) }
            return d
        case .dragonWing:
            // 摺扇一樣的翅膀：翼骨由左下的關節放射出去，邊緣是一段段的弧。
            var d = PopupDrawing(1.8, 1.4, pixels: 320)
            let tips: [SIMD2<Float>] = [[-0.62, 1.34], [-0.05, 1.32], [0.45, 1.14], [0.78, 0.80], [0.86, 0.38]], root = SIMD2<Float>(-0.84, 0.10)
            var edge: [SIMD2<Float>] = [root]
            for i in tips.indices {
                edge.append(tips[i])
                if i + 1 < tips.count { edge.append((tips[i] + tips[i + 1]) / 2 + (root - (tips[i] + tips[i + 1]) / 2) * 0.17) }
            }
            edge.append([0.30, 0.18])
            edge.append([-0.20, 0.02])
            d.poly(.cut, edge)
            for (i, tip) in tips.enumerated() {
                d.line(.first, root.x, root.y, tip.x, tip.y, 0.020)
                if i > 0 {
                    let a = tips[i - 1], b = tip
                    d.poly(.second, [root + (a - root) * 0.35 + (b - a) * 0.07, root + (a - root) * 0.74 + (b - a) * 0.12, root + (b - root) * 0.74 - (b - a) * 0.12, root + (b - root) * 0.35 - (b - a) * 0.07])
                }
            }
            return d
        default:
            var d = PopupDrawing(0.9, 0.50, pixels: 132)
            d.curve(.cut, [[-0.42, 0.30], [-0.10, 0.31], [0.16, 0.24], [0.20, 0.16], [-0.10, 0.12], [-0.42, 0.10]])
            d.poly(.cut, [[0.10, 0.20], [0.24, 0.46], [0.43, 0.20], [0.24, 0.03]])
            d.poly(.first, [[0.14, 0.20], [0.25, 0.41], [0.39, 0.20], [0.25, 0.07]])
            for k in 0..<3 { d.poly(.cut, [[-0.36 + Float(k) * 0.18, 0.28], [-0.27 + Float(k) * 0.18, 0.42], [-0.22 + Float(k) * 0.18, 0.28]]) }
            return d
        }
    }
}
