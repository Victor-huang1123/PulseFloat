import Foundation
import simd

/// 煤水車、車廂、輪軸與橋；車輛的 x = 0 是自己的前端。
enum TrainStock {
    typealias P = SIMD3<Float>
    static let tenderLength: Float = 4.4, carLength: Float = 8.15
    static let tenderAxles: [Float] = [-0.85, -2.2, -3.55], carAxles: [Float] = [-1.15, -2.35, -5.8, -7.0]
    /// 車窗的大小（公尺）與第一扇的位置（右端是車頭側，編號由左到右）。
    static let window = SIMD2<Float>(0.53, 0.98), windowBase: Float = 2.02, windowPitch: Float = 0.745

    /// 第 k 扇窗中心的 x（相對於車廂前端）。
    static func windowX(_ k: Int) -> Float { -carLength / 2 + (Float(k) - 4.5) * windowPitch }

    static func tender() -> TrainMesh {
        var m = TrainMesh()
        let l = tenderLength
        m.box(P(-l, 1.15, -1.32), P(0, 2.75, 1.32), .lacquer)
        m.box(P(-l - 0.05, 2.75, -1.40), P(0.05, 2.83, 1.40), .brass)
        m.box(P(-l + 0.1, 0.72, -1.05), P(-0.1, 1.15, 1.05), .iron)
        for z in [Float(1.325), -1.325] {
            let n = P(0, 0, z > 0 ? 1 : -1)
            func line(_ x0: Float, _ x1: Float, _ y0: Float, _ y1: Float) { m.quad(P(x0, y0, z), P(x1, y0, z), P(x1, y1, z), P(x0, y1, z), n, .line) }
            line(-l + 0.18, -0.18, 1.30, 1.345); line(-l + 0.18, -0.18, 2.55, 2.595)
            line(-l + 0.18, -l + 0.225, 1.30, 2.595); line(-0.225, -0.18, 1.30, 2.595)
            for x in tenderAxles { m.box(P(x - 0.18, 0.40, z > 0 ? 0.86 : -1.0), P(x + 0.18, 0.78, z > 0 ? 1.0 : -0.86), .iron) }
        }
        // 煤堆：高低不一的稜塊
        for i in 0..<9 {
            for j in 0..<5 {
                let u = Float(i) / 8, v = Float(j) / 4 * 2 - 1, r = Float((i * 37 + j * 71) % 17) / 17
                let c = P(-0.35 - u * (l - 0.7), 2.80 + (1 - v * v) * 0.42 * (0.45 + 0.55 * sin(.pi * min(1, u * 1.15 + 0.1))) + r * 0.08, v * 1.02)
                m.bar(c, half: P(0.24 + 0.08 * r, 0.20, 0.22), angle: r * 3, .coal)
            }
        }
        return m
    }

    static func carriage() -> TrainMesh {
        var m = TrainMesh()
        let l = carLength, w: Float = 1.38, w2 = window.x / 2, low = windowBase, high = windowBase + window.y
        m.box(P(-l + 0.05, 0.80, -1.18), P(-0.05, 1.16, 1.18), .iron)
        m.box(P(-l * 0.62, 0.50, -0.9), P(-l * 0.38, 0.80, 0.9), .iron)
        for z in [Float(1), -1] {
            let n = P(0, 0, z), f = w * z
            func wall(_ x0: Float, _ x1: Float, _ y0: Float, _ y1: Float, _ material: TrainMaterial, _ lift: Float = 0, w id: Float = 0) {
                m.quad(P(x0, y0, f + lift * z), P(x1, y0, f + lift * z), P(x1, y1, f + lift * z), P(x0, y1, f + lift * z), n, material, w: id)
            }
            wall(-l, 0, 1.12, low, .wood); wall(-l, 0, high, 3.42, .wood)
            var x = -l, k = 0
            while k <= TrainWorld.windowsPerCar {
                let next = k < TrainWorld.windowsPerCar ? windowX(k) - w2 : 0
                wall(x, next, low, high, .wood)
                if k < TrainWorld.windowsPerCar {
                    let c = windowX(k)
                    wall(c - w2, c + w2, low, high, .window, -0.06, w: Float(k))
                    // 窗框：四邊細細的黃銅
                    wall(c - w2 - 0.035, c + w2 + 0.035, low - 0.045, low, .line, 0.02); wall(c - w2 - 0.035, c + w2 + 0.035, high, high + 0.035, .line, 0.02)
                    wall(c - w2 - 0.035, c - w2, low, high, .line, 0.02); wall(c + w2, c + w2 + 0.035, low, high, .line, 0.02)
                    x = c + w2
                }
                k += 1
            }
            wall(-l + 0.05, -0.05, 1.18, 1.23, .line, 0.012); wall(-l + 0.05, -0.05, 1.86, 1.905, .line, 0.012); wall(-l + 0.05, -0.05, 3.20, 3.245, .line, 0.012)
            for x in carAxles {
                m.box(P(x - 0.16, 0.36, z > 0 ? 0.84 : -0.98), P(x + 0.16, 0.66, z > 0 ? 0.98 : -0.84), .iron)
            }
            for x in [(carAxles[0] + carAxles[1]) / 2, (carAxles[2] + carAxles[3]) / 2] {
                m.box(P(x - 1.05, 0.56, z > 0 ? 0.88 : -0.95), P(x + 1.05, 0.74, z > 0 ? 0.95 : -0.88), .iron)
            }
        }
        for (x, s) in [(-l, Float(-1)), (0, Float(1))] {
            m.quad(P(x, 1.12, -w * s), P(x, 1.12, w * s), P(x, 3.42, w * s), P(x, 3.42, -w * s), P(s, 0, 0), .wood)
            m.box(P(min(x, x + 0.18 * s), 1.2, -0.52), P(max(x, x + 0.18 * s), 3.2, 0.52), .iron)
        }
        m.shell(TrainEngine.roof(half: 1.50, base: 3.40, rise: 0.30), x0: -l - 0.06, x1: 0.06, ends: true, .roof)
        // 氣窗層
        m.box(P(-l + 0.55, 3.62, -0.62), P(-0.55, 3.84, 0.62), .wood)
        m.shell(TrainEngine.roof(half: 0.74, base: 3.82, rise: 0.16), x0: -l + 0.45, x1: -0.45, ends: true, .roof)
        for z in [Float(0.627), -0.627] {
            for k in 0..<9 { let x = -l * 0.5 + (Float(k) - 4) * 0.74; m.quad(P(x - 0.22, 3.68, z), P(x + 0.22, 3.68, z), P(x + 0.22, 3.79, z), P(x - 0.22, 3.79, z), P(0, 0, z > 0 ? 1 : -1), .lamp) }
        }
        return m
    }

    /// 車廂之間的風擋：沿著 u 由前一節車的後端走到後一節車的前端，一摺一摺像手風琴，轉彎時跟著張開。
    static func bellows() -> TrainMesh {
        var m = TrainMesh()
        let steps = 12, low: Float = 1.10, high: Float = 3.46, half: Float = 1.16, round: Float = 0.30
        var outline: [SIMD2<Float>] = [], corner = 0
        while corner < 4 {
            let sx: Float = corner == 0 || corner == 3 ? 1 : -1, sy: Float = corner < 2 ? 1 : -1
            for k in 0...3 {
                let a = (Float(corner) + Float(k) / 3) * .pi / 2
                outline.append(SIMD2(sx * (half - round) + cos(a) * round, (low + high) / 2 + sy * ((high - low) / 2 - round) + sin(a) * round))
            }
            corner += 1
        }
        for i in 0...steps {
            let fold: Float = i % 2 == 0 ? 0.90 : 1
            for p in outline {
                let c = SIMD2(p.x, p.y - (low + high) / 2) * fold
                m.vertex(P(-carLength, c.y + (low + high) / 2, c.x), P(fold < 1 ? 0.5 : -0.5, c.y, c.x), .bellows, u: Float(i) / Float(steps))
            }
        }
        let n = UInt32(outline.count)
        for i in 0..<UInt32(steps) {
            for k in 0..<n {
                let a = i * n + k, b = i * n + (k + 1) % n
                m.triangles([a, b, b + n, a, b + n, a + n])
            }
        }
        return m
    }

    /// 左右兩個輪子一根軸。
    static func axle(radius: Float, paint: TrainMaterial) -> TrainMesh {
        var m = TrainEngine.wheel(radius: radius, spokes: 9, weighted: false, paint: paint)
        m.shift(P(0, 0, 0.76))
        var other = TrainEngine.wheel(radius: radius, spokes: 9, weighted: false, paint: paint)
        other.shift(P(0, 0, 0.76))
        other.turnAround()
        m.append(other)
        return m
    }

    /// 橋的一跨：x 由 0 到 `TrainWorld.bay`，中間一個半圓拱。
    static func bay() -> TrainMesh {
        var m = TrainMesh()
        let b = TrainWorld.bay, half: Float = 2.05, r: Float = 1.98, c = b / 2, spring: Float = -2.72, foot = TrainWorld.water, deck: Float = -0.42
        for z in [Float(1), -1] {
            let n = P(0, 0, z), f = half * z
            m.quad(P(0, foot, f), P(c - r, foot, f), P(c - r, spring, f), P(0, spring, f), n, .stone)
            m.quad(P(c + r, foot, f), P(b, foot, f), P(b, spring, f), P(c + r, spring, f), n, .stone)
            // 拱上的石牆：沿半圓一片一片接到橋面。
            m.quad(P(0, spring, f), P(c - r, spring, f), P(c - r, deck, f), P(0, deck, f), n, .stone)
            m.quad(P(c + r, spring, f), P(b, spring, f), P(b, deck, f), P(c + r, deck, f), n, .stone)
            var k = 0
            while k < 24 {
                let a0 = Float.pi * (1 - Float(k) / 24), a1 = Float.pi * (1 - Float(k + 1) / 24)
                let p = P(c + r * cos(a0), spring + r * sin(a0), f), q = P(c + r * cos(a1), spring + r * sin(a1), f)
                m.quad(p, q, P(q.x, deck, f), P(p.x, deck, f), n, .stone)
                k += 1
            }
            // 橋墩腳的分水石與橋面的簷口
            m.box(P(-0.72, foot, min(f, f + 0.22 * z)), P(0.72, foot + 0.42, max(f, f + 0.22 * z)), .stone)
            m.box(P(0, -0.52, min(f, f + 0.20 * z)), P(b, -0.20, max(f, f + 0.20 * z)), .stone)
            m.box(P(0, -0.60, min(f, f + 0.10 * z)), P(b, -0.52, max(f, f + 0.10 * z)), .stone)
        }
        var k = 0
        while k < 24 {
            let a0 = Float.pi * (1 - Float(k) / 24), a1 = Float.pi * (1 - Float(k + 1) / 24)
            let p = P(c + r * cos(a0), spring + r * sin(a0), 0), q = P(c + r * cos(a1), spring + r * sin(a1), 0), z = P(0, 0, half)
            m.quad(p - z, q - z, q + z, p + z, P(c, spring, 0) - (p + q) / 2, .stone)
            k += 1
        }
        for (x, s) in [(c - r, Float(1)), (c + r, Float(-1))] {
            m.quad(P(x, foot, -half), P(x, foot, half), P(x, spring, half), P(x, spring, -half), P(s, 0, 0), .stone)
        }
        m.quad(P(0, -0.20, half + 0.2), P(b, -0.20, half + 0.2), P(b, -0.20, -half - 0.2), P(0, -0.20, -half - 0.2), P(0, 1, 0), .stone)
        for z in [Float(0.76), -0.76] { m.box(P(0, -0.12, z - 0.04), P(b, 0, z + 0.04), .steel) }
        for k in 0..<8 { let x = (Float(k) + 0.5) * b / 8; m.box(P(x - 0.11, -0.20, -1.25), P(x + 0.11, -0.10, 1.25), .iron) }
        return m
    }

    /// 號誌桿：立在橋的外側，燈在頂端。
    static func signal() -> TrainMesh {
        var m = TrainMesh()
        m.tube([P(0, -0.4, 0), P(0, 1.55, 0)], radius: 0.045, sides: 6, .iron)
        m.lathe([SIMD2(0.001, 2.02), SIMD2(0.20, 1.92), SIMD2(0.13, 1.90)], axis: .y, at: .zero, segments: 12, .iron)
        m.lathe([SIMD2(0.13, 1.90), SIMD2(0.15, 1.75), SIMD2(0.11, 1.60)], axis: .y, at: .zero, segments: 12, smooth: true, .lamp)
        m.lathe([SIMD2(0.13, 1.60), SIMD2(0.13, 1.54), SIMD2(0.001, 1.52)], axis: .y, at: .zero, segments: 12, .brass)
        return m
    }
}

extension TrainMesh {
    mutating func shift(_ d: SIMD3<Float>) { map { v in v.px += d.x; v.py += d.y; v.pz += d.z } }
    /// 繞 y 轉半圈。
    mutating func turnAround() { map { v in v.px = -v.px; v.pz = -v.pz; v.nx = -v.nx; v.nz = -v.nz } }
}
