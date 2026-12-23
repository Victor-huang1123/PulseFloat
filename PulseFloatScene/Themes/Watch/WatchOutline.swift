import Foundation
import simd

/// 夾板的外形：以平滑聯集的 SDF 描述，再用 marching squares 取輪廓、擠出並倒角。
enum WatchOutline {
    typealias Point = SIMD2<Float>

    struct Shape: Sendable {
        let bounds: (min: Point, max: Point)
        /// 負值在內部。
        let distance: @Sendable (Point) -> Float
    }

    static func capsule(_ p: Point, _ a: Point, _ b: Point, _ ra: Float, _ rb: Float) -> Float {
        let ba = b - a, h = min(1, max(0, simd_dot(p - a, ba) / max(1e-6, simd_dot(ba, ba))))
        return simd_length(p - a - ba * h) - (ra + (rb - ra) * h)
    }

    /// 三次平滑聯集。
    static func blend(_ a: Float, _ b: Float, _ k: Float) -> Float {
        let h = max(k - abs(a - b), 0) / k
        return min(a, b) - h * h * h * k / 6
    }

    static func box(_ p: Point, _ center: Point, _ half: Point, _ radius: Float) -> Float {
        let q = simd_abs(p - center) - half + radius
        return simd_length(simd_max(q, .zero)) + min(max(q.x, q.y), 0) - radius
    }

    static func at(_ arbor: WatchKinematics.Arbor) -> Point { Point(WatchKinematics.center(arbor)) }

    // MARK: 零件

    /// 主夾板：左邊包住發條盒、右邊包住擺輪，中段收腰；擺輪底下與輪系下緣鏤空。
    static let mainPlate = Shape(bounds: (Point(-12.2, -5.7), Point(12.2, 4.4))) { p in
        let barrel = simd_length(p - at(.barrel)) - 3.70, balance = simd_length(p - at(.balance)) - 2.98
        let waist = 0.28 * cos((p.x - 0.5) * 0.52)
        var d = box(p, Point(0.2, 0.12), Point(9.6, 3.42 + waist), 1.5)
        d = blend(d, barrel, 0.9)
        d = blend(d, balance, 0.9)
        // 兩隻腳往下伸到音梳的底座。
        for x in [Float(-3.6), 3.7] { d = blend(d, capsule(p, Point(x, -3.2), Point(x, -4.75), 0.95, 0.75), 1.3) }
        // 擺輪底下的觀察窗，中間留一道橋托住下軸承。
        let window = max(simd_length(p - at(.balance)) - 1.95, -(simd_length(p - at(.balance)) - 1.08))
        let spoke = min(abs(p.x - at(.balance).x - (p.y - at(.balance).y) * 0.35), 9) - 0.34
        d = max(d, -max(window, -spoke))
        return d
    }

    /// 發條夾板：三隻彎臂托住棘輪，最長的一隻一路延伸到分輪上方。
    static let barrelBridge = Shape(bounds: (Point(-12.2, -3.9), Point(-1.2, 4.4))) { p in
        let c = at(.barrel), crown = at(.crown), minute = at(.minute)
        var d = simd_length(p - c) - 1.42
        d = blend(d, capsule(p, c, crown, 0.9, 0.62), 0.9)
        d = blend(d, capsule(p, crown, Point(-5.0, 3.38), 0.55, 0.44), 0.8)
        d = blend(d, capsule(p, Point(-5.0, 3.38), minute + Point(0.05, 0.42), 0.44, 0.42), 0.8)
        d = blend(d, capsule(p, c, Point(-10.75, -1.35), 0.62, 0.42), 0.9)
        d = blend(d, capsule(p, c + Point(0.5, -0.8), Point(-6.55, -2.85), 0.55, 0.42), 0.9)
        return d
    }

    /// 走時輪系的夾板：一條 S 形的帶子串起四個軸承，兩側伸出鎖點。
    static let trainBridge = Shape(bounds: (Point(-5.4, -3.8), Point(7.2, 4.2))) { p in
        let a = at(.center), b = at(.third), c = at(.fourth), e = at(.escape)
        var d = capsule(p, a, b, 0.52, 0.46)
        d = blend(d, capsule(p, b, c, 0.46, 0.44), 1.1)
        d = blend(d, capsule(p, c, e, 0.44, 0.26), 1.0)
        for (center, r) in [(a, Float(0.80)), (b, 0.76), (c, 0.70), (e, 0.46)] { d = blend(d, simd_length(p - center) - r, 0.5) }
        d = blend(d, capsule(p, b, Point(1.55, 3.30), 0.46, 0.44), 0.9)
        d = blend(d, capsule(p, a, Point(-3.95, -3.02), 0.46, 0.42), 0.9)
        d = blend(d, capsule(p, c, Point(2.55, -3.02), 0.42, 0.42), 0.9)
        d = blend(d, capsule(p, e, Point(5.05, 3.25), 0.26, 0.42), 0.6)
        return d
    }

    /// 擺輪夾板：由右上角彎進擺輪中心。
    static let balanceCock = Shape(bounds: (Point(7.6, -1.2), Point(12.2, 4.4))) { p in
        let c = at(.balance)
        var d = simd_length(p - c) - 0.72
        d = blend(d, capsule(p, c, c + Point(0.75, 1.35), 0.44, 0.40), 0.7)
        d = blend(d, capsule(p, c + Point(0.75, 1.35), Point(9.75, 3.12), 0.40, 0.62), 0.9)
        d = blend(d, capsule(p, Point(8.75, 3.28), Point(10.65, 2.98), 0.46, 0.46), 0.8)
        return d
    }

    /// 小秒輪的小夾板。
    static let secondsBridge = Shape(bounds: (Point(4.2, -4.1), Point(8.4, -1.2))) { p in
        blend(simd_length(p - at(.seconds)) - 0.52, capsule(p, at(.seconds), Point(7.15, -2.95), 0.32, 0.40), 0.7)
    }
}

extension WatchMesh {
    /// 把 SDF 外形擠出：頂面內縮 bevel，沿輪廓接上倒角與側面。cell 是網格大小。
    mutating func plate(_ shape: WatchOutline.Shape, cell: Float, top: Float, bottom: Float, bevel: Float, _ material: WatchMaterial) {
        let size = shape.bounds.max - shape.bounds.min
        let columns = Int((size.x / cell).rounded(.up)) + 1, rows = Int((size.y / cell).rounded(.up)) + 1
        func position(_ i: Int, _ j: Int) -> Point { shape.bounds.min + Point(Float(i), Float(j)) * cell }
        var field = [Float](repeating: 0, count: columns * rows)
        var j = 0
        while j < rows {
            var i = 0
            while i < columns { field[j * columns + i] = shape.distance(position(i, j)) + bevel; i += 1 }
            j += 1
        }
        var corners = [UInt32](repeating: .max, count: columns * rows)
        var rimOf: [Int: UInt32] = [:]
        let up = SIMD3<Float>(0, 0, 1), eps: Float = 0.01
        /// 網格邊上的輪廓點：頂面一個頂點，後面接著倒角與側面的四個頂點。
        func crossing(_ mesh: inout WatchMesh, _ a: Int, _ b: Int) -> UInt32 {
            let low = min(a, b), high = max(a, b), key = low * 2 + (high - low == 1 ? 0 : 1)
            if let hit = rimOf[key] { return hit }
            let fa = field[low], fb = field[high], h = fa / (fa - fb)
            let p = simd_mix(position(low % columns, low / columns), position(high % columns, high / columns), Point(h, h))
            let gx = shape.distance(p + Point(eps, 0)) - shape.distance(p - Point(eps, 0))
            let gy = shape.distance(p + Point(0, eps)) - shape.distance(p - Point(0, eps))
            let g = Point(gx, gy), n = simd_length(g) > 1e-6 ? simd_normalize(g) : Point(1, 0), q = p + n * bevel
            let made = mesh.vertex(SIMD3(p, top), up, material, 0)
            mesh.vertex(SIMD3(p, top), SIMD3(n, 0.75), material, 1)
            mesh.vertex(SIMD3(q, top - bevel), SIMD3(n, 1.0), material, 1)
            mesh.vertex(SIMD3(q, top - bevel), SIMD3(n, 0), material, 2)
            mesh.vertex(SIMD3(q, bottom), SIMD3(n, 0), material, 2)
            rimOf[key] = made
            return made
        }
        var polygon: [UInt32] = [], leaves: [Bool] = []
        j = 0
        while j + 1 < rows {
            var i = 0
            while i + 1 < columns {
                let base = j * columns + i, cells = (base, base + 1, base + columns + 1, base + columns)
                if field[cells.0] >= 0, field[cells.1] >= 0, field[cells.2] >= 0, field[cells.3] >= 0 { i += 1; continue }
                polygon.removeAll(keepingCapacity: true)
                leaves.removeAll(keepingCapacity: true)
                for (a, b) in [(cells.0, cells.1), (cells.1, cells.2), (cells.2, cells.3), (cells.3, cells.0)] {
                    if field[a] < 0 {
                        if corners[a] == .max { corners[a] = vertex(SIMD3(position(a % columns, a / columns), top), up, material, 0) }
                        polygon.append(corners[a])
                        leaves.append(false)
                    }
                    if (field[a] < 0) != (field[b] < 0) {
                        polygon.append(crossing(&self, a, b))
                        leaves.append(field[a] < 0)
                    }
                }
                var k = 2
                while k < polygon.count { triangle(polygon[0], polygon[k - 1], polygon[k]); k += 1 }
                k = 0
                while k < polygon.count {
                    if leaves[k] {
                        let a = polygon[k], b = polygon[(k + 1) % polygon.count]
                        quad(a + 1, a + 2, b + 2, b + 1)
                        quad(a + 3, a + 4, b + 4, b + 3)
                    }
                    k += 1
                }
                i += 1
            }
            j += 1
        }
    }
}
