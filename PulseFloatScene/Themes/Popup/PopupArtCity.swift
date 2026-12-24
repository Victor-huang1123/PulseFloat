import Foundation
import simd

/// 四章共用的圖稿與「城市」一章。
extension PopupArt {
    var common: PopupDrawing {
        switch self {
        case .cloud:
            var d = PopupDrawing(1.3, 0.56, pixels: 132)
            for (x, y, r) in [(-0.40, 0.20, 0.15), (-0.18, 0.31, 0.19), (0.10, 0.27, 0.17), (0.32, 0.21, 0.14), (0.48, 0.16, 0.10)] as [(Float, Float, Float)] {
                d.disc(.cut, x, y, r)
                d.disc(.first, x + 0.02, y - 0.06, r - 0.035)
            }
            d.box(.cut, -0.50, 0.05, 0.54, 0.20, round: 0.07)
            d.box(.first, -0.60, 0, 0.60, 0.15)
            return d
        case .longCloud:
            var d = PopupDrawing(1.9, 0.44, pixels: 108)
            d.box(.cut, -0.90, 0.05, 0.55, 0.17, round: 0.06)
            d.box(.cut, -0.50, 0.13, 0.90, 0.25, round: 0.06)
            d.disc(.cut, -0.18, 0.26, 0.14)
            d.disc(.cut, 0.12, 0.27, 0.11)
            d.box(.first, -0.95, 0.0, 0.62, 0.095)
            d.box(.first, 0.55, 0.1, 0.95, 0.165)
            return d
        case .rosette:
            // 摺扇：外緣是 40 個褶的鋸齒，靠近外圈有一環貼上去的紙。
            var d = PopupDrawing(2.0, 2.0, pixels: 320)
            var edge: [SIMD2<Float>] = []
            for i in 0..<80 {
                let a = Float(i) / 80 * 2 * .pi, r: Float = i % 2 == 0 ? 0.985 : 0.925
                edge.append(SIMD2(cos(a) * r, 1 + sin(a) * r))
            }
            d.poly(.cut, edge)
            d.disc(.first, 0, 1, 0.78)
            d.disc(.first, 0, 1, 0.66, cut: true)
            d.disc(.second, 0, 1, 0.30)
            return d
        case .bird:
            var d = PopupDrawing(0.70, 0.50, pixels: 132)
            d.curve(.cut, [[-0.33, 0.24], [-0.22, 0.31], [-0.10, 0.27], [0.10, 0.25], [0.32, 0.33], [0.24, 0.20], [0.06, 0.10], [-0.12, 0.10], [-0.22, 0.19]])
            d.poly(.cut, [[-0.10, 0.20], [0.10, 0.20], [0.20, 0.48], [0.02, 0.40]])
            d.poly(.first, [[-0.06, 0.20], [0.08, 0.20], [0.17, 0.45], [0.03, 0.38]])
            d.poly(.second, [[-0.34, 0.24], [-0.25, 0.285], [-0.25, 0.225]])
            d.disc(.line, -0.21, 0.265, 0.012)
            for k in 0..<3 { d.line(.line, 0.0 + Float(k) * 0.035, 0.24, 0.06 + Float(k) * 0.04, 0.38, 0.003) }
            return d
        default:
            var d = PopupDrawing(1, 1, pixels: 32)
            d.box(.cut, -1, -1, 1, 2)
            return d
        }
    }

    var city: PopupDrawing {
        switch self {
        case .gable:
            var d = PopupDrawing(0.42, 2.6, pixels: 432)
            d.poly(.cut, [[-0.165, -0.1], [-0.165, 2.27], [-0.20, 2.27], [0, 2.53], [0.075, 2.43], [0.075, 2.51], [0.125, 2.51], [0.125, 2.37], [0.20, 2.27], [0.165, 2.27], [0.165, -0.1]])
            d.poly(.first, [[-0.22, 2.25], [0, 2.54], [0.22, 2.25]])
            d.box(.first, 0.07, 2.3, 0.14, 2.6)
            d.windows(.second, columns: [-0.08, 0.08], from: 0.1, to: 2.10, step: 0.215, w: 0.085, h: 0.125, round: 0.012)
            d.disc(.second, 0, 2.34, 0.036)
            d.windows(.line, columns: [-0.08, 0.08], from: 0.1, to: 2.10, step: 0.215, w: 0.007, h: 0.125)
            return d
        case .stepped:
            var d = PopupDrawing(0.42, 2.6, pixels: 432)
            d.box(.cut, -0.18, -0.1, 0.18, 2.20)
            d.box(.cut, -0.135, 2.1, 0.135, 2.30)
            d.box(.cut, -0.09, 2.2, 0.09, 2.40)
            d.box(.cut, -0.045, 2.3, 0.045, 2.50)
            d.box(.first, -0.2, 2.155, 0.2, 2.18)
            d.windows(.first, columns: [0], from: 0.05, to: 1.99, step: 0.235, w: 0.40, h: 0.016)
            d.windows(.second, columns: [-0.115, 0, 0.115], from: 0.05, to: 2.075, step: 0.235, w: 0.062, h: 0.125, round: 0.031)
            d.box(.second, -0.03, 2.25, 0.03, 2.36, round: 0.03)
            return d
        case .waterTank:
            var d = PopupDrawing(0.42, 2.6, pixels: 432)
            d.box(.cut, -0.175, -0.1, 0.175, 2.10)
            d.box(.cut, -0.195, 2.08, 0.195, 2.13)
            d.line(.cut, -0.085, 2.1, -0.075, 2.26, 0.012)
            d.line(.cut, 0.085, 2.1, 0.075, 2.26, 0.012)
            d.line(.cut, 0, 2.1, 0, 2.26, 0.010)
            d.box(.cut, -0.105, 2.24, 0.105, 2.43)
            d.poly(.cut, [[-0.125, 2.42], [0, 2.54], [0.125, 2.42]])
            d.box(.first, -0.105, 2.24, 0.105, 2.42)
            d.poly(.second, [[-0.14, 2.42], [0, 2.56], [0.14, 2.42]])
            d.box(.first, -0.2, 2.075, 0.2, 2.14)
            d.windows(.second, columns: [0], from: 0.05, to: 1.96, step: 0.19, w: 0.26, h: 0.085, round: 0.01)
            d.windows(.line, columns: [-0.045, 0.045], from: 0.05, to: 1.96, step: 0.19, w: 0.007, h: 0.09)
            d.windows(.line, columns: [0], from: 2.28, to: 2.40, step: 0.06, w: 0.2, h: 0.006)
            return d
        case .mansard:
            var d = PopupDrawing(0.42, 2.6, pixels: 432)
            d.box(.cut, -0.17, -0.1, 0.17, 2.12)
            d.poly(.cut, [[-0.195, 2.11], [-0.15, 2.33], [0.15, 2.33], [0.195, 2.11]])
            d.poly(.first, [[-0.2, 2.115], [-0.155, 2.34], [0.155, 2.34], [0.2, 2.115]])
            d.oval(.cut, 0, 2.32, 0.085, 0.10)
            d.oval(.first, 0, 2.32, 0.085, 0.10)
            d.line(.cut, 0, 2.4, 0, 2.53, 0.008)
            d.windows(.second, columns: [-0.09, 0.09], from: 0.1, to: 1.98, step: 0.26, w: 0.075, h: 0.17, round: 0.0375)
            d.box(.second, -0.035, 2.15, 0.035, 2.27, round: 0.035)
            d.windows(.line, columns: [0], from: 0.1, to: 1.86, step: 0.26, w: 0.34, h: 0.007)
            return d
        case .clockTower:
            var d = PopupDrawing(0.92, 2.5, pixels: 384)
            d.box(.cut, -0.30, -0.1, 0.30, 1.72)
            d.box(.cut, -0.36, 1.26, 0.36, 1.34)
            d.box(.cut, -0.36, 1.68, 0.36, 1.77)
            d.poly(.cut, [[-0.33, 1.76], [0, 2.32], [0.33, 1.76]])
            d.line(.cut, 0, 2.2, 0, 2.46, 0.012)
            d.disc(.cut, 0, 2.40, 0.03)
            for side in [-1, 1] as [Float] { d.poly(.cut, [[side * 0.25, 1.7], [side * 0.31, 2.02], [side * 0.37, 1.7]]) }
            d.poly(.first, [[-0.38, 1.765], [0, 2.34], [0.38, 1.765]])
            d.box(.first, -0.4, 1.255, 0.4, 1.345)
            d.disc(.first, 0, 1.52, 0.165)
            d.disc(.second, 0, 1.52, 0.140)
            for k in 0..<12 {
                let a = Float(k) / 12 * 2 * .pi
                d.line(.line, cos(a) * 0.112, 1.52 + sin(a) * 0.112, cos(a) * 0.126, 1.52 + sin(a) * 0.126, 0.005)
            }
            d.line(.line, 0, 1.52, -0.055, 1.57, 0.009)
            d.line(.line, 0, 1.52, 0.03, 1.62, 0.006)
            d.windows(.second, columns: [-0.15, 0.15], from: 0.3, to: 1.08, step: 0.36, w: 0.10, h: 0.23, round: 0.05)
            d.box(.second, -0.06, 1.80, 0.06, 1.98, round: 0.06)
            return d
        case .skyline:
            var d = PopupDrawing(5.0, 1.5, pixels: 196)
            let blocks: [(Float, Float, Float)] = [(-2.45, -2.05, 0.62), (-2.1, -1.78, 0.90), (-1.8, -1.42, 0.70), (-1.45, -1.22, 1.12), (-1.25, -0.88, 0.78), (-0.9, -0.62, 1.02),
                                                   (-0.65, -0.28, 0.66), (-0.3, -0.02, 1.24), (-0.05, 0.34, 0.86), (0.32, 0.62, 1.06), (0.6, 1.0, 0.72), (0.98, 1.24, 0.98),
                                                   (1.22, 1.6, 0.80), (1.58, 1.86, 1.04), (1.84, 2.2, 0.68), (2.18, 2.45, 0.86)]
            for (i, b) in blocks.enumerated() {
                d.box(.cut, b.0, -0.1, b.1, b.2)
                let mid = (b.0 + b.1) / 2
                if i % 3 == 1 { d.poly(.cut, [[b.0 + 0.03, b.2], [mid, b.2 + 0.22], [b.1 - 0.03, b.2]]) }
                if i % 4 == 3 { d.line(.cut, mid, b.2, mid, b.2 + 0.2, 0.012) }
                d.windows(.first, columns: [mid - 0.07, mid + 0.07], from: 0.45, to: b.2 - 0.12, step: 0.14, w: 0.05, h: 0.06)
            }
            return d
        case .tram:
            var d = PopupDrawing(1.10, 0.56, pixels: 160)
            d.box(.cut, -0.50, 0.07, 0.50, 0.42, round: 0.07)
            d.box(.cut, -0.40, 0.36, 0.40, 0.46, round: 0.03)
            d.line(.cut, -0.05, 0.44, 0.10, 0.54, 0.010)
            for x in [-0.30, 0.30] as [Float] { d.disc(.cut, x, 0.07, 0.065); d.disc(.line, x, 0.07, 0.045) }
            d.box(.first, -0.6, 0.0, 0.6, 0.175)
            d.windows(.second, columns: [-0.40, -0.24, -0.08, 0.08, 0.24, 0.40], from: 0.28, to: 0.28, step: 1, w: 0.115, h: 0.13, round: 0.02)
            d.line(.line, -0.5, 0.19, 0.5, 0.19, 0.005)
            return d
        case .hedge:
            var d = PopupDrawing(2.6, 0.42, pixels: 108)
            for i in 0..<15 {
                let x = -1.18 + Float(i) * 0.168, r = 0.10 + 0.045 * sin(Float(i) * 2.4)
                d.disc(.cut, x, 0.14 + 0.05 * sin(Float(i) * 1.7), r)
                d.disc(.first, x + 0.02, 0.10 + 0.05 * sin(Float(i) * 1.7), r - 0.035)
            }
            d.box(.cut, -1.24, -0.1, 1.24, 0.12)
            d.box(.first, -1.24, -0.1, 1.24, 0.06)
            return d
        case .streetlamp:
            var d = PopupDrawing(0.34, 0.95, pixels: 160)
            d.line(.cut, 0, 0, 0, 0.72, 0.014)
            d.box(.cut, -0.045, -0.1, 0.045, 0.09, round: 0.01)
            d.poly(.cut, [[-0.05, 0.70], [-0.075, 0.86], [0.075, 0.86], [0.05, 0.70]])
            d.poly(.cut, [[-0.095, 0.85], [0, 0.93], [0.095, 0.85]])
            d.poly(.second, [[-0.036, 0.72], [-0.055, 0.845], [0.055, 0.845], [0.036, 0.72]])
            d.line(.cut, -0.08, 0.64, 0.08, 0.64, 0.009)
            return d
        case .envelope:
            // 熱氣球的一片：半邊一色，邊上一圈花邊。
            var d = PopupDrawing(1.10, 1.30, pixels: 384)
            d.curve(.cut, [[0, 1.27], [0.24, 1.225], [0.43, 1.08], [0.52, 0.86], [0.485, 0.62], [0.36, 0.39], [0.20, 0.17], [0.10, 0.045], [-0.10, 0.045], [-0.20, 0.17], [-0.36, 0.39], [-0.485, 0.62], [-0.52, 0.86], [-0.43, 1.08], [-0.24, 1.225]])
            d.box(.first, -0.6, 0.70, 0.6, 0.92)
            for k in -4...4 { d.poly(.first, [[Float(k) * 0.12 - 0.06, 0.71], [Float(k) * 0.12, 0.61], [Float(k) * 0.12 + 0.06, 0.71]]) }
            d.box(.second, -0.6, 0.955, 0.6, 0.985)
            d.box(.second, -0.6, 0.10, 0.6, 0.15)
            for k in -3...3 { d.disc(.second, Float(k) * 0.14, 0.81, 0.032) }
            return d
        default:
            var d = PopupDrawing(0.44, 0.58, pixels: 160)
            d.box(.cut, -0.115, 0.03, 0.115, 0.22, round: 0.03)
            d.box(.cut, -0.135, 0.19, 0.135, 0.235, round: 0.015)
            for side in [-1, 1] as [Float] {
                d.line(.cut, side * 0.11, 0.21, side * 0.09, 0.57, 0.006)
                d.line(.cut, side * 0.05, 0.21, side * 0.045, 0.57, 0.005)
            }
            d.box(.first, -0.2, 0.185, 0.2, 0.24)
            for k in 0..<4 { d.line(.line, -0.11, 0.065 + Float(k) * 0.032, 0.11, 0.065 + Float(k) * 0.032, 0.004) }
            return d
        }
    }
}
