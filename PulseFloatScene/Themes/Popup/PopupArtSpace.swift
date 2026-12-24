import Foundation
import simd

/// 「太空」一章的圖稿。
extension PopupArt {
    var space: PopupDrawing {
        switch self {
        case .lattice:
            // 發射塔：兩根主柱之間的交叉斜撐是真的鏤空。
            var d = PopupDrawing(0.42, 2.6, pixels: 432)
            for side in [-1, 1] as [Float] { d.line(.cut, side * 0.125, -0.1, side * 0.095, 2.24, 0.018) }
            for k in 0..<12 {
                let y = Float(k) * 0.186, w: Float = 0.122 - Float(k) * 0.0022
                d.line(.cut, -w, y, w, y, 0.010)
                d.line(.cut, -w, y, w, y + 0.186, 0.009)
                d.line(.cut, w, y, -w, y + 0.186, 0.009)
            }
            d.box(.cut, -0.155, 2.20, 0.155, 2.26)
            d.box(.cut, -0.085, 2.25, 0.085, 2.36, round: 0.01)
            d.line(.cut, 0, 2.3, 0, 2.52, 0.010)
            d.disc(.cut, 0, 2.52, 0.030)
            d.box(.first, -0.2, 2.19, 0.2, 2.27)
            d.disc(.second, 0, 2.52, 0.04)
            for y in [0.55, 1.10, 1.65] as [Float] { d.box(.cut, -0.15, y, 0.15, y + 0.05); d.box(.first, -0.2, y, 0.2, y + 0.05) }
            return d
        case .probe:
            var d = PopupDrawing(0.42, 2.6, pixels: 432)
            d.box(.cut, -0.115, -0.1, 0.115, 2.0)
            d.curve(.cut, [[-0.118, 1.95], [-0.115, 2.16], [-0.07, 2.40], [0, 2.54], [0.07, 2.40], [0.115, 2.16], [0.118, 1.95]])
            for side in [-1, 1] as [Float] { d.poly(.cut, [[side * 0.10, 1.30], [side * 0.195, 1.12], [side * 0.195, 0.98], [side * 0.10, 1.08]]) }
            d.box(.first, -0.2, 2.22, 0.2, 2.6)
            d.box(.first, -0.2, 0.98, -0.118, 1.32)
            d.box(.first, 0.118, 0.98, 0.2, 1.32)
            for y in [0.20, 0.72, 1.62] as [Float] { d.box(.first, -0.2, y, 0.2, y + 0.07) }
            d.disc(.second, 0, 2.02, 0.052)
            d.disc(.second, 0, 1.84, 0.034)
            d.box(.second, -0.06, 0.92, 0.06, 1.50, round: 0.02)
            for y in [0.5, 1.02, 1.55, 2.14] as [Float] { d.line(.line, -0.12, y, 0.12, y, 0.005) }
            return d
        case .dish:
            var d = PopupDrawing(0.52, 2.6, pixels: 432)
            d.poly(.cut, [[-0.07, -0.1], [-0.022, 2.1], [0.022, 2.1], [0.07, -0.1]])
            d.poly(.cut, [[-0.235, 2.42], [-0.17, 2.24], [-0.02, 2.13], [0.10, 2.12], [0.215, 2.17]])
            d.curve(.first, [[-0.225, 2.42], [0.0, 2.26], [0.205, 2.18], [0.02, 2.33]])
            d.line(.cut, -0.01, 2.27, 0.075, 2.46, 0.009)
            d.disc(.cut, 0.08, 2.47, 0.030)
            d.disc(.second, 0.08, 2.47, 0.022)
            for k in 0..<4 {
                let y = 0.32 + Float(k) * 0.46
                d.line(.cut, -0.115, y, 0.115, y, 0.014)
                d.disc(.cut, k % 2 == 0 ? 0.13 : -0.13, y + 0.045, 0.045)
                d.disc(.second, k % 2 == 0 ? 0.13 : -0.13, y + 0.045, 0.028)
            }
            return d
        case .habitat:
            var d = PopupDrawing(0.46, 2.6, pixels: 432)
            d.box(.cut, -0.06, -0.1, 0.06, 2.3)
            for k in 0..<6 {
                let y = 0.16 + Float(k) * 0.42, w: Float = k % 2 == 0 ? 0.205 : 0.165
                d.box(.cut, -w, y - 0.085, w, y + 0.085, round: 0.08)
                d.box(.first, -w, y - 0.085, w, y - 0.035)
                d.windows(.second, columns: [-0.10, 0, 0.10], from: y + 0.02, to: y + 0.02, step: 1, w: 0.055, h: 0.055, round: 0.027)
            }
            d.disc(.cut, 0, 2.36, 0.10)
            d.box(.first, -0.2, 2.36, 0.2, 2.48)
            d.line(.cut, 0, 2.4, 0, 2.56, 0.008)
            return d
        case .ridge:
            var d = PopupDrawing(5.0, 1.0, pixels: 144)
            d.curve(.cut, [[-2.45, 0.36], [-2.05, 0.62], [-1.62, 0.56], [-1.30, 0.40], [-0.90, 0.44], [-0.52, 0.70], [-0.12, 0.62], [0.25, 0.38], [0.72, 0.46], [1.05, 0.74], [1.42, 0.68], [1.75, 0.42], [2.12, 0.50], [2.45, 0.40], [2.44, -0.2], [0, -0.3], [-2.44, -0.2]])
            for (x, y, r) in [(-1.85, 0.36, 0.16), (-1.1, 0.22, 0.12), (-0.32, 0.42, 0.18), (0.52, 0.22, 0.13), (1.22, 0.46, 0.17), (2.05, 0.26, 0.12), (-0.72, 0.18, 0.07), (0.88, 0.40, 0.06), (1.66, 0.22, 0.08)] as [(Float, Float, Float)] {
                d.oval(.first, x, y, r, r * 0.62)
                d.oval(.second, x + r * 0.10, y - r * 0.10, r * 0.78, r * 0.44)
            }
            return d
        case .planet:
            var d = PopupDrawing(1.5, 1.5, pixels: 264)
            d.disc(.cut, 0, 0.75, 0.71)
            for (y, h) in [(0.30, 0.10), (0.62, 0.07), (0.84, 0.13), (1.18, 0.06)] as [(Float, Float)] {
                d.curve(.first, [[-0.8, y], [-0.3, y - 0.05], [0.2, y + 0.03], [0.8, y - 0.02], [0.8, y + h], [0.3, y + h + 0.05], [-0.2, y + h - 0.03], [-0.8, y + h + 0.02]])
            }
            d.oval(.second, 0.24, 0.52, 0.13, 0.07)
            d.oval(.second, -0.30, 1.04, 0.08, 0.04)
            return d
        case .ring:
            var d = PopupDrawing(2.8, 2.8, pixels: 264)
            d.disc(.cut, 0, 1.4, 1.36)
            d.disc(.cut, 0, 1.4, 0.90, cut: true)
            d.disc(.first, 0, 1.4, 1.20)
            d.disc(.first, 0, 1.4, 1.08, cut: true)
            d.disc(.second, 0, 1.4, 1.00)
            d.disc(.second, 0, 1.4, 0.96, cut: true)
            return d
        case .dome:
            var d = PopupDrawing(1.6, 0.90, pixels: 184)
            d.disc(.cut, 0, 0.10, 0.62)
            d.box(.cut, -0.76, -0.1, 0.76, 0.14, round: 0.02)
            d.box(.cut, 0.42, 0, 0.74, 0.30, round: 0.05)
            d.disc(.first, 0, 0.12, 0.55)
            d.box(.first, -0.8, -0.8, 0.8, 0.17, cut: true)
            for a in [0.5, 1.05, 1.57, 2.09, 2.64] as [Float] { d.line(.first, 0, 0.12, cos(a) * 0.62, 0.12 + sin(a) * 0.62, 0.014, cut: true) }
            d.disc(.first, 0, 0.12, 0.34, cut: true)
            d.disc(.first, 0, 0.12, 0.31)
            d.box(.second, 0.50, 0.08, 0.66, 0.22, round: 0.04)
            for k in 0..<5 { d.box(.second, -0.66 + Float(k) * 0.22, 0.03, -0.56 + Float(k) * 0.22, 0.09, round: 0.02) }
            return d
        case .rover:
            var d = PopupDrawing(0.90, 0.62, pixels: 160)
            d.box(.cut, -0.34, 0.14, 0.34, 0.30, round: 0.04)
            d.box(.cut, -0.10, 0.26, 0.24, 0.42, round: 0.05)
            for x in [-0.27, 0.0, 0.27] as [Float] { d.disc(.cut, x, 0.10, 0.085); d.disc(.line, x, 0.10, 0.058); d.disc(.second, x, 0.10, 0.022) }
            d.line(.cut, -0.22, 0.28, -0.26, 0.52, 0.010)
            d.oval(.cut, -0.27, 0.54, 0.085, 0.030)
            d.box(.second, 0.02, 0.30, 0.20, 0.385, round: 0.03)
            d.box(.first, -0.4, 0.13, 0.4, 0.20)
            return d
        case .star:
            var d = PopupDrawing(0.56, 0.56, pixels: 132)
            var edge: [SIMD2<Float>] = []
            for i in 0..<10 {
                let a = Float(i) / 10 * 2 * .pi + .pi / 2, r: Float = i % 2 == 0 ? 0.26 : 0.115
                edge.append([cos(a) * r, 0.27 + sin(a) * r])
            }
            d.poly(.cut, edge)
            for i in stride(from: 0, to: 10, by: 2) { d.poly(.first, [[0, 0.27], edge[i], edge[i + 1]]) }
            return d
        case .rocketHull:
            var d = PopupDrawing(0.70, 1.9, pixels: 384)
            d.curve(.cut, [[0, 1.86], [0.13, 1.62], [0.235, 1.26], [0.26, 0.86], [0.225, 0.46], [0.15, 0.20], [0.0, 0.17], [-0.15, 0.20], [-0.225, 0.46], [-0.26, 0.86], [-0.235, 1.26], [-0.13, 1.62]])
            d.box(.cut, -0.12, 0.06, 0.12, 0.24)
            d.box(.first, -0.4, 1.42, 0.4, 1.95)
            d.box(.first, -0.4, 0.36, 0.4, 0.46)
            d.box(.second, -0.4, 1.375, 0.4, 1.40)
            d.box(.second, -0.4, 0.0, 0.4, 0.17)
            d.disc(.second, 0, 1.12, 0.115)
            d.disc(.line, 0, 1.12, 0.082)
            d.disc(.second, 0, 0.78, 0.075)
            d.disc(.line, 0, 0.78, 0.050)
            return d
        case .rocketFin:
            var d = PopupDrawing(0.50, 0.90, pixels: 184)
            d.curve(.cut, [[-0.22, 0.86], [-0.05, 0.66], [0.17, 0.42], [0.23, 0.05], [0.10, 0.18], [-0.06, 0.26], [-0.22, 0.28]])
            d.curve(.first, [[-0.24, 0.74], [-0.08, 0.56], [0.07, 0.38], [0.08, 0.27], [-0.04, 0.34], [-0.24, 0.36]])
            return d
        default:
            var d = PopupDrawing(0.60, 1.0, pixels: 184)
            d.curve(.cut, [[-0.13, 0.96], [0.13, 0.96], [0.25, 0.68], [0.20, 0.40], [0.13, 0.50], [0.08, 0.16], [0.0, 0.03], [-0.08, 0.20], [-0.13, 0.50], [-0.21, 0.36], [-0.25, 0.68]])
            d.curve(.first, [[-0.10, 0.99], [0.10, 0.99], [0.16, 0.72], [0.09, 0.56], [0.0, 0.26], [-0.09, 0.58], [-0.16, 0.72]])
            d.curve(.second, [[-0.06, 0.99], [0.06, 0.99], [0.085, 0.78], [0.0, 0.54], [-0.085, 0.78]])
            return d
        }
    }
}
