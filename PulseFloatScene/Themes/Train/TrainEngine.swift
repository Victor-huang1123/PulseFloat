import Foundation
import simd

/// 機車：自己設計的 4-6-0 造型。x = 0 是緩衝器前端，往後是負值；軌面 y = 0。
enum TrainEngine {
    static let drivers: [Float] = [-4.75, -6.75, -8.75], bogies: [Float] = [-1.55, -3.15]
    /// 曲柄半徑、連桿長、十字頭與活塞桿的高度（等於動輪軸高）、連桿平面的 z。
    static let crank: Float = 0.33, rod: Float = 2.75, rodPlane: Float = 1.12
    static let cylinder = (rear: Float(-2.95), front: Float(-1.75))
    static let funnel = SIMD3<Float>(-1.75, 4.12, 0), whistle = SIMD3<Float>(-6.95, 3.75, 0.1), headlamp = SIMD3<Float>(-0.42, 3.42, 0)
    static let boilerHeight: Float = 2.42

    /// 曲柄角 angle 時十字頭的 x：曲柄滑塊機構的精確解。
    static func crosshead(_ angle: Float) -> Float {
        let s = crank * sin(angle)
        return drivers[1] + crank * cos(angle) + (rod * rod - s * s).squareRoot()
    }

    static func body() -> TrainMesh {
        var m = TrainMesh()
        typealias P = SIMD3<Float>
        let y = boilerHeight
        // 煙箱、鍋爐、火箱
        m.lathe([SIMD2(0, -0.70), SIMD2(0.30, -0.72), SIMD2(0.60, -0.80), SIMD2(0.74, -0.90)], axis: .x, at: P(0, y, 0), segments: 40, smooth: true, .iron)
        m.lathe([SIMD2(0.74, -0.86), SIMD2(0.80, -0.84), SIMD2(0.84, -0.90)], axis: .x, at: P(0, y, 0), segments: 40, smooth: true, .brass)
        m.lathe([SIMD2(0.84, -0.90), SIMD2(0.90, -0.96), SIMD2(0.90, -2.65), SIMD2(0.84, -2.67)], axis: .x, at: P(0, y, 0), segments: 40, .lacquer)
        m.lathe([SIMD2(0.84, -2.66), SIMD2(0.84, -7.6)], axis: .x, at: P(0, y, 0), segments: 40, .lacquer)
        for x in [Float(-2.68), -3.75, -4.9, -6.05, -7.15] {
            m.lathe([SIMD2(0.84, x + 0.05), SIMD2(0.868, x + 0.04), SIMD2(0.868, x - 0.04), SIMD2(0.84, x - 0.05)], axis: .x, at: P(0, y, 0), segments: 40, smooth: true, .brass)
        }
        // 煙箱門的黃銅把手與星芒
        m.lathe([SIMD2(0, -0.62), SIMD2(0.10, -0.64), SIMD2(0.13, -0.72)], axis: .x, at: P(0, y, 0), segments: 16, smooth: true, .brass)
        for k in 0..<3 { let a = Float(k) * .pi / 3; m.tube([P(-0.70, y + cos(a) * 0.36, sin(a) * 0.36), P(-0.70, y - cos(a) * 0.36, -sin(a) * 0.36)], radius: 0.022, sides: 5, .brass) }
        // 煙囪、汽包、砂箱、安全閥、汽笛
        let top = y + 0.80
        m.lathe([SIMD2(0.46, top - 0.06), SIMD2(0.34, top + 0.06), SIMD2(0.27, top + 0.22), SIMD2(0.29, top + 0.66), SIMD2(0.37, top + 0.76)], axis: .y, at: P(funnel.x, 0, 0), segments: 28, smooth: true, .lacquer)
        m.lathe([SIMD2(0.37, top + 0.74), SIMD2(0.43, top + 0.80), SIMD2(0.42, top + 0.89), SIMD2(0.34, top + 0.90), SIMD2(0.25, top + 0.80)], axis: .y, at: P(funnel.x, 0, 0), segments: 28, smooth: true, .copper)
        func dome(_ x: Float, _ r: Float, _ h: Float, _ material: TrainMaterial) {
            m.lathe([SIMD2(r * 1.25, top - 0.04), SIMD2(r * 1.04, top + 0.05), SIMD2(r, top + 0.14), SIMD2(r, top + h * 0.55), SIMD2(r * 0.86, top + h * 0.80), SIMD2(r * 0.5, top + h * 0.96), SIMD2(0.001, top + h)],
                    axis: .y, at: P(x, 0, 0), segments: 28, smooth: true, material)
        }
        dome(-3.2, 0.29, 0.52, .lacquer)
        m.lathe([SIMD2(0.30, top + 0.13), SIMD2(0.315, top + 0.17), SIMD2(0.30, top + 0.21)], axis: .y, at: P(-3.2, 0, 0), segments: 28, smooth: true, .brass)
        dome(-4.45, 0.36, 0.70, .brass)
        dome(-6.6, 0.17, 0.42, .brass)
        m.tube([P(-6.95, top - 0.05, 0.1), P(-6.95, top + 0.32, 0.1)], radius: 0.035, sides: 6, .brass)
        m.lathe([SIMD2(0.07, top + 0.30), SIMD2(0.07, top + 0.52), SIMD2(0.001, top + 0.58)], axis: .y, at: P(-6.95, 0, 0.1), segments: 12, .brass)
        // 頭燈：煙箱前上方一盞大提燈
        let h = headlamp
        m.box(P(-0.98, h.y - 0.26, -0.10), P(-0.66, h.y - 0.20, 0.10), .iron)
        m.lathe([SIMD2(0, h.x - 0.42), SIMD2(0.17, h.x - 0.38), SIMD2(0.20, h.x - 0.10), SIMD2(0.24, h.x), SIMD2(0.21, h.x + 0.02)], axis: .x, at: P(0, h.y, 0), segments: 24, smooth: true, .brass)
        m.lathe([SIMD2(0, h.x + 0.05), SIMD2(0.12, h.x + 0.03), SIMD2(0.21, h.x)], axis: .x, at: P(0, h.y, 0), segments: 24, smooth: true, .lens)
        // 走台、緩衝樑、車架
        m.box(P(-7.7, 1.70, -1.36), P(-1.0, 1.77, 1.36), .lacquer)
        for z in [Float(1.36), -1.40] { m.box(P(-7.7, 1.665, z), P(-1.0, 1.775, z + 0.04), .brass) }
        m.box(P(-0.52, 0.72, -1.30), P(-0.36, 1.32, 1.30), .red)
        m.box(P(-0.37, 1.27, -1.30), P(-0.33, 1.33, 1.30), .brass)
        for z in [Float(0.88), -0.88] {
            m.lathe([SIMD2(0, 0), SIMD2(0.17, -0.01), SIMD2(0.21, -0.05), SIMD2(0.21, -0.09), SIMD2(0.09, -0.10), SIMD2(0.09, -0.36)], axis: .x, at: P(0, 1.02, z), segments: 18, .steel)
            m.lathe([SIMD2(0, -0.24), SIMD2(0.10, -0.25), SIMD2(0.12, -0.27)], axis: .x, at: P(0, 1.48, z * 1.05), segments: 16, .lens)
            m.lathe([SIMD2(0.12, -0.25), SIMD2(0.145, -0.24), SIMD2(0.14, -0.46), SIMD2(0, -0.46)], axis: .x, at: P(0, 1.48, z * 1.05), segments: 16, .brass)
            m.box(P(-0.55, 1.32, z - 0.05), P(-0.40, 1.40, z + 0.05), .iron)
        }
        m.box(P(-9.9, 0.86, -0.52), P(-0.5, 1.62, 0.52), .iron)
        m.box(P(-1.0, 1.32, -1.2), P(-0.5, 1.74, 1.2), .lacquer)
        for z in [Float(1), -1] {
            // 汽缸、滑軌、輪罩、管線
            let c: Float = 1.10 * z, axle = TrainWorld.driver
            m.drum(cylinder.rear, cylinder.front, radius: 0.40, y: axle + 0.02, z: c, .lacquer)
            for x in [cylinder.rear - 0.03, cylinder.front - 0.03] { m.drum(x, x + 0.06, radius: 0.43, y: axle + 0.02, z: c, .brass) }
            m.drum(cylinder.rear + 0.08, cylinder.front - 0.08, radius: 0.22, y: axle + 0.56, z: c, segments: 16, .lacquer)
            m.box(P(-4.75, axle + 0.13, c - 0.06), P(cylinder.rear, axle + 0.17, c + 0.06), .steel)
            m.box(P(-4.75, axle - 0.17, c - 0.06), P(cylinder.rear, axle - 0.13, c + 0.06), .steel)
            m.box(P(-4.80, axle - 0.2, c - 0.08), P(-4.72, 1.7, c + 0.08), .iron)
            for x in drivers {
                let at = P(x, axle, 0), a: Float = 0.92
                m.arch(at, inner: axle + 0.10, outer: axle + 0.13, from: .pi / 2 - a, to: .pi / 2 + a, z0: z > 0 ? 0.55 : -1.0, z1: z > 0 ? 1.0 : -0.55, steps: 16, .lacquer)
                m.arch(at, inner: axle + 0.06, outer: axle + 0.15, from: .pi / 2 - a, to: .pi / 2 + a, z0: z > 0 ? 1.0 : -1.03, z1: z > 0 ? 1.03 : -1.0, steps: 16, .brass)
            }
            m.tube([P(-7.5, 2.80, 0.86 * z), P(-5.0, 2.80, 0.86 * z), P(-2.6, 2.80, 0.86 * z), P(-1.05, 2.80, 0.90 * z)], radius: 0.022, sides: 6, .brass)
            m.tube([P(-2.0, 2.95, 0.74 * z), P(-2.05, 2.75, 0.98 * z), P(-2.25, 2.2, 1.06 * z), P(-2.35, 1.4, 1.1 * z)], radius: 0.10, sides: 10, .copper)
            m.tube([P(-7.4, 2.2, 0.90 * z), P(-5.4, 2.15, 0.92 * z), P(-4.2, 2.0, 0.95 * z), P(-4.1, 1.75, 1.0 * z)], radius: 0.035, sides: 6, .copper)
            // 駕駛室：牆板由窗洞分成上下左右四片
            let w: Float = 1.42 * z, n = P(0, 0, z)
            func wall(_ x0: Float, _ x1: Float, _ y0: Float, _ y1: Float, _ material: TrainMaterial, _ lift: Float = 0) {
                m.quad(P(x0, y0, w + lift * z), P(x1, y0, w + lift * z), P(x1, y1, w + lift * z), P(x0, y1, w + lift * z), n, material)
            }
            wall(-9.95, -7.55, 1.30, 2.52, .lacquer); wall(-9.95, -7.55, 3.28, 3.62, .lacquer)
            wall(-9.95, -9.62, 2.52, 3.28, .lacquer); wall(-8.86, -8.68, 2.52, 3.28, .lacquer); wall(-7.92, -7.55, 2.52, 3.28, .lacquer)
            wall(-9.62, -8.86, 2.52, 3.28, .cabin, -0.05); wall(-8.68, -7.92, 2.52, 3.28, .cabin, -0.05)
            for y in [Float(1.42), 2.30] { wall(-9.8, -7.7, y, y + 0.045, .line, 0.006) }
            for x in [Float(-9.8), -7.745] { wall(x, x + 0.045, 1.42, 2.345, .line, 0.006) }
            wall(-9.15, -8.35, 1.70, 2.02, .brass, 0.02)
        }
        m.quad(P(-7.55, 1.30, -1.42), P(-7.55, 1.30, 1.42), P(-7.55, 3.62, 1.42), P(-7.55, 3.62, -1.42), P(1, 0, 0), .lacquer)
        for z in [Float(1.06), -1.06] { m.quad(P(-7.54, 2.7, z - 0.24), P(-7.54, 2.7, z + 0.24), P(-7.54, 3.35, z + 0.2), P(-7.54, 3.35, z - 0.2), P(1, 0, 0), .cabin) }
        m.quad(P(-9.95, 1.30, 1.42), P(-9.95, 1.30, -1.42), P(-9.95, 3.62, -1.42), P(-9.95, 3.62, 1.42), P(-1, 0, 0), .iron)
        m.shell(roof(half: 1.60, base: 3.58, rise: 0.42), x0: -10.35, x1: -7.30, ends: true, .roof)
        m.box(P(-10.2, 1.22, -1.38), P(-7.6, 1.32, 1.38), .iron)
        return m
    }

    static func roof(half: Float, base: Float, rise: Float) -> [SIMD2<Float>] {
        (0...14).map { k in
            let a = Float(k) / 14 * .pi, c = cos(a)
            return SIMD2(half * c, base + rise * pow(max(0, sin(a)), 0.75))
        }
    }

    /// 車輪：鋼輪箍、紅色輪緣與輪輻；軸在原點，正面朝 +z。
    static func wheel(radius r: Float, spokes: Int, weighted: Bool, width: Float = 0.13, paint: TrainMaterial = .red) -> TrainMesh {
        var m = TrainMesh()
        let z = width / 2, rim = r * (weighted ? 0.90 : 0.86), inner = rim - r * (weighted ? 0.085 : 0.11)
        m.lathe([SIMD2(rim, z), SIMD2(r * 0.985, z), SIMD2(r, z - 0.015), SIMD2(r, -z)], axis: .z, at: .zero, segments: weighted ? 48 : 28, .steel)
        m.lathe([SIMD2(inner, -z * 0.6), SIMD2(inner, z * 0.8), SIMD2(rim, z * 0.8)], axis: .z, at: .zero, segments: weighted ? 48 : 28, paint)
        for k in 0..<spokes {
            let a = Float(k) / Float(spokes) * 2 * .pi, mid = (inner + r * 0.14) / 2
            m.bar(SIMD3(cos(a) * mid, sin(a) * mid, 0), half: SIMD3((inner - r * 0.10) / 2, r * (weighted ? 0.030 : 0.045), z * 0.55), angle: a, paint)
        }
        m.lathe([SIMD2(0, z * 1.35), SIMD2(r * 0.10, z * 1.35), SIMD2(r * 0.19, z), SIMD2(r * 0.20, -z)], axis: .z, at: .zero, segments: 20, paint)
        m.lathe([SIMD2(0, z * 1.6), SIMD2(r * 0.075, z * 1.55), SIMD2(r * 0.085, z * 1.3)], axis: .z, at: .zero, segments: 14, .steel)
        if weighted {
            // 曲柄在 +x，配重在對面。
            m.arch(.zero, inner: rim * 0.66, outer: inner * 1.02, from: .pi - 0.62, to: .pi + 0.62, z0: -z * 0.3, z1: z * 0.95, steps: 14, .red)
            m.lathe([SIMD2(0, 0.40), SIMD2(0.055, 0.39), SIMD2(0.07, 0.36), SIMD2(0.07, 0)], axis: .z, at: SIMD3(crank, 0, 0), segments: 12, .steel)
            m.bar(SIMD3(crank * 0.5, 0, z * 1.0), half: SIMD3(crank * 0.62, 0.10, z * 0.35), angle: 0, .red)
        }
        return m
    }

    /// 兩端有軸承座的桿子，長度 length，左端在原點。
    static func link(_ stations: [Float], half: Float, depth: Float) -> TrainMesh {
        var m = TrainMesh()
        let first = stations.first ?? 0, last = stations.last ?? 0
        m.box(SIMD3(first, -half, -depth), SIMD3(last, half, depth), .steel)
        // 桿身中間的凹槽
        m.box(SIMD3(first + 0.16, -half * 0.45, depth), SIMD3(last - 0.16, half * 0.45, depth + 0.004), .iron)
        for x in stations {
            m.lathe([SIMD2(0, depth * 1.6), SIMD2(half * 1.2, depth * 1.6), SIMD2(half * 1.75, depth * 1.3), SIMD2(half * 1.75, -depth * 1.3)], axis: .z, at: SIMD3(x, 0, 0), segments: 18, .steel)
            m.lathe([SIMD2(0, depth * 2.0), SIMD2(half * 0.8, depth * 1.9), SIMD2(half * 0.85, depth * 1.5)], axis: .z, at: SIMD3(x, 0, 0), segments: 12, .brass)
        }
        return m
    }

    /// 十字頭與活塞桿；十字頭銷在原點。
    static func piston() -> TrainMesh {
        var m = TrainMesh()
        m.box(SIMD3(-0.17, -0.14, -0.07), SIMD3(0.17, 0.14, 0.03), .steel)
        m.drum(0.15, 1.60, radius: 0.045, y: 0, z: 0, segments: 10, .steel)
        return m
    }
}
