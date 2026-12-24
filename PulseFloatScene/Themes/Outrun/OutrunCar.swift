import simd

/// 跑車的網格：原創的楔形車，尺寸是公尺，z 往車頭、y 往上，原點在四輪中央的地面。
/// 車身與座艙沿 z 軸放樣，車尾是一片有深淺的面板（唇翼、燈條的凹槽、保險桿、擴散器），輪胎與排氣管是迴轉體。
struct OutrunCar {
    struct Vertex: BitwiseCopyable {
        /// w 是材質編號，與 shader 的 `outrun_car_fragment` 相同。
        var position: SIMD4<Float>
        var normal: SIMD4<Float>
    }

    enum Part: Float { case shell = 0, cabin, tail, tyre, under, pipe, heat, rim }

    static let tailZ: Float = -2.12
    private(set) var vertices: [Vertex] = []
    private(set) var indices: [UInt16] = []

    init() {
        addShell()
        addCabin()
        addTail()
        for side: Float in [-1, 1] {
            addWheel(x: side * 0.80, z: -1.33, radius: 0.345, width: 0.36, side: side)
            addWheel(x: side * 0.79, z: 1.32, radius: 0.325, width: 0.28, side: side)
            for offset: Float in [0.30, 0.43] { addPipe(x: side * offset, y: 0.285) }
        }
        addUnderbody()
    }

    // MARK: - 車身

    private static let stations: [Float] = [-2.12, -1.80, -1.33, -0.75, -0.10, 0.60, 1.32, 1.85, 2.28]
    private static let halfWidth: [Float] = [0.965, 1.00, 1.025, 0.955, 0.895, 0.915, 0.965, 0.93, 0.80]
    private static let sill: [Float] = [0.37, 0.36, 0.30, 0.17, 0.15, 0.15, 0.20, 0.17, 0.20]
    private static let belt: [Float] = [0.62, 0.62, 0.62, 0.57, 0.54, 0.52, 0.50, 0.43, 0.32]
    private static let fender: [Float] = [0.855, 0.885, 0.905, 0.83, 0.745, 0.70, 0.69, 0.60, 0.43]
    private static let deck: [Float] = [0.875, 0.835, 0.82, 0.82, 0.79, 0.72, 0.64, 0.55, 0.43]

    private static func value(_ keys: [Float], _ z: Float) -> Float {
        var i = 0
        while i < stations.count - 2, z > stations[i + 1] { i += 1 }
        func slope(_ k: Int) -> Float {
            let a = max(0, k - 1), b = min(stations.count - 1, k + 1)
            return (keys[b] - keys[a]) / (stations[b] - stations[a])
        }
        let span = stations[i + 1] - stations[i], t = min(1, max(0, (z - stations[i]) / span)), t2 = t * t, t3 = t2 * t
        return (2 * t3 - 3 * t2 + 1) * keys[i] + (t3 - 2 * t2 + t) * span * slope(i) + (3 * t2 - 2 * t3) * keys[i + 1] + (t3 - t2) * span * slope(i + 1)
    }

    static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    private static let crest: Float = 0.76

    /// 右半邊的輪廓：t 由 0（門檻）經過腰線、葉子板頂到 1（車身中線）。
    private static func outline(_ z: Float, _ t: Float) -> SIMD2<Float> {
        let w = value(halfWidth, z), low = value(sill, z), mid = value(belt, z), high = value(fender, z), top = value(deck, z), inner = w * crest
        if t < 0.3 {
            let q = t / 0.3
            return SIMD2(w - 0.075 * (1 - q) * (1 - q), low + (mid - low) * q)
        }
        if t < 0.62 {
            let a = (t - 0.3) / 0.32 * .pi / 2
            return SIMD2(inner + (w - inner) * pow(max(0, cos(a)), 0.85), mid + (high - mid) * pow(max(0, sin(a)), 0.95))
        }
        let q = (t - 0.62) / 0.38
        return SIMD2(inner * (1 - q), high + (top - high) * smooth(0, 0.42, q))
    }

    private mutating func addShell() {
        let rows = 60, half = 22, columns = half * 2 + 1
        var points: [SIMD3<Float>] = []
        for row in 0..<rows {
            let z = Self.tailZ + (2.28 - Self.tailZ) * Float(row) / Float(rows - 1)
            for column in 0..<columns {
                let t = Float(min(column, columns - 1 - column)) / Float(half), p = Self.outline(z, t)
                points.append(SIMD3(column < half ? p.x : -p.x, p.y, z))
            }
        }
        addGrid(points, columns: columns, part: .shell, center: SIMD3(0, 0.45, 0))
    }

    private mutating func addCabin() {
        let rows = 44, half = 16, columns = half * 2 + 1
        let keys: [(z: Float, roof: Float, width: Float)] = [(-1.88, 0.79, 0.60), (-1.45, 0.880, 0.68), (-0.95, 0.965, 0.71), (-0.45, 1.028, 0.72),
                                                             (-0.05, 1.050, 0.72), (0.30, 1.015, 0.72), (0.75, 0.865, 0.70), (1.22, 0.65, 0.62)]
        var points: [SIMD3<Float>] = []
        for row in 0..<rows {
            let z = keys[0].z + (keys[7].z - keys[0].z) * Float(row) / Float(rows - 1)
            var i = 0
            while i < keys.count - 2, z > keys[i + 1].z { i += 1 }
            let t = (z - keys[i].z) / (keys[i + 1].z - keys[i].z)
            let a = keys[max(0, i - 1)], b = keys[i], c = keys[i + 1], d = keys[min(7, i + 2)]
            func spline(_ a: Float, _ b: Float, _ c: Float, _ d: Float) -> Float {
                0.5 * (2 * b + (c - a) * t + (2 * a - 5 * b + 4 * c - d) * t * t + (3 * b - a - 3 * c + d) * t * t * t)
            }
            let roof = spline(a.roof, b.roof, c.roof, d.roof), width = spline(a.width, b.width, c.width, d.width), base: Float = 0.62
            for column in 0..<columns {
                let angle = Float(column) / Float(columns - 1) * .pi, side = cos(angle)
                let x = width * (side < 0 ? -1 : 1) * pow(abs(side), 0.52), y = base + (roof - base) * pow(max(0, sin(angle)), 0.60)
                // 側窗往內傾。
                points.append(SIMD3(x * (1 - 0.27 * max(0, y - 0.70) / 0.35), y, z))
            }
        }
        addGrid(points, columns: columns, part: .cabin, center: SIMD3(0, 0.5, 0))
    }

    /// 車尾面板往後凸出多少（公尺，負值是凹進去）。
    private static func relief(_ x: Float, _ y: Float) -> Float {
        func band(_ low: Float, _ high: Float, _ soft: Float) -> Float { smooth(low - soft, low + soft, y) * (1 - smooth(high - soft, high + soft, y)) }
        let inside = 1 - smooth(0.86, 0.93, abs(x)), middle = 1 - smooth(0.57, 0.70, abs(x))
        return 0.085 * smooth(0.79, 0.835, y) - 0.055 * band(0.685, 0.785, 0.012) * inside - 0.03 * band(0.52, 0.685, 0.012) * inside
            + 0.10 * band(0.375, 0.505, 0.025) - 0.34 * (1 - smooth(0.17, 0.385, y)) * middle
    }

    private mutating func addTail() {
        let rows = 96, columns = 61, z = Self.tailZ
        let w = Self.value(Self.halfWidth, z), low = Self.value(Self.sill, z), mid = Self.value(Self.belt, z), high = Self.value(Self.fender, z)
        let inner = w * Self.crest
        func reach(_ y: Float) -> Float {
            if y <= mid {
                let q = min(1, max(0, (y - low) / (mid - low)))
                return w - 0.075 * (1 - q) * (1 - q)
            }
            let a = asin(min(1, pow(max(0, (y - mid) / (high - mid)), 1 / 0.95)))
            return inner + (w - inner) * pow(max(0, cos(a)), 0.85)
        }
        func surface(_ x: Float, _ y: Float, _ top: Float) -> Float {
            let edge = min(reach(min(y, high)) - abs(x), (top - y) * 1.6)
            return z - (Self.relief(x, y) + 0.05 * (1 - x * x)) * Self.smooth(0, 0.07, edge)
        }
        var points: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = []
        for row in 0..<rows {
            let v = Float(row) / Float(rows - 1)
            for column in 0..<columns {
                let u = Float(column) / Float(columns - 1) * 2 - 1
                let bottom = 0.17 + (low - 0.17) * Self.smooth(0.60, 0.72, abs(u * w)), top = Self.outline(z, 1 - abs(u) * 0.38).y
                // 保險桿以上每一排都是水平的，凹凸的邊緣才不會斜著切過網格。
                let ledge: Float = 0.385, split: Float = 0.24
                let y = v < split ? bottom + v / split * (ledge - bottom) : ledge + (v - split) / (1 - split) * (top - ledge), x = u * reach(min(y, high))
                points.append(SIMD3(x, y, surface(x, y, top)))
                let e: Float = 0.006
                normals.append(simd_normalize(SIMD3((surface(x + e, y, top) - surface(x - e, y, top)) / (2 * e),
                                                    (surface(x, y + e, top) - surface(x, y - e, top)) / (2 * e), -1)))
            }
        }
        addGrid(points, columns: columns, part: .tail, center: SIMD3(0, 0.55, 0), normals: normals)
    }

    // MARK: - 迴轉體

    private mutating func addWheel(x: Float, z: Float, radius: Float, width: Float, side: Float) {
        let h = width / 2, r = radius, middle = SIMD3(x, radius, z)
        let profile: [SIMD2<Float>] = [[-h, r * 0.70], [-h, r * 0.90], [-h + 0.035, r * 0.985], [-h + 0.08, r], [h - 0.08, r], [h - 0.035, r * 0.985], [h, r * 0.90], [h, r * 0.70]]
        addLathe(profile, segments: 36, part: .tyre, center: middle) { SIMD3(x + $0.x, r + $0.y, z + $0.z) }
        let face: [SIMD2<Float>] = [[side * h, r * 0.72], [side * (h - 0.03), r * 0.64], [side * (h - 0.06), r * 0.2], [side * (h - 0.03), 0.001]]
        addLathe(face, segments: 36, part: .rim, center: middle) { SIMD3(x + $0.x, r + $0.y, z + $0.z) }
    }

    private mutating func addPipe(x: Float, y: Float) {
        let r: Float = 0.052, back = Self.tailZ - 0.13
        let turn: (SIMD3<Float>) -> SIMD3<Float> = { SIMD3(x + $0.y, y + $0.z, $0.x) }
        addLathe([[back + 0.34, r], [back + 0.01, r], [back, r * 0.95], [back + 0.01, r * 0.84], [back + 0.05, r * 0.80]], segments: 20, part: .pipe, center: SIMD3(x, y, 0), place: turn)
        addLathe([[back + 0.05, r * 0.82], [back + 0.05, 0.001]], segments: 20, part: .heat, center: SIMD3(x, y, 0), place: turn)
    }

    /// 剖面（軸向、半徑）繞 x 軸轉一圈。
    private mutating func addLathe(_ profile: [SIMD2<Float>], segments: Int, part: Part, center: SIMD3<Float>, place: (SIMD3<Float>) -> SIMD3<Float>) {
        var points: [SIMD3<Float>] = []
        for p in profile {
            for segment in 0...segments {
                let a = Float(segment) / Float(segments) * 2 * .pi
                points.append(place(SIMD3(p.x, p.y * cos(a), p.y * sin(a))))
            }
        }
        addGrid(points, columns: segments + 1, part: part, center: center)
    }

    /// 車底的暗箱與輪拱的內壁：從輪拱與保險桿下方看不到對面。
    private mutating func addUnderbody() {
        for (z, x): (Float, Float) in [(-1.25, 0.94), (1.1, 0.88)] {
            addGrid([SIMD3(-x, 0.13, z), SIMD3(x, 0.13, z), SIMD3(-x, 0.55, z), SIMD3(x, 0.55, z)], columns: 2, part: .under, center: SIMD3(0, 0.3, 0))
        }
        for x: Float in [-0.61, 0.61] {
            addGrid([SIMD3(x, 0.14, -1.80), SIMD3(x, 0.14, 1.72), SIMD3(x, 0.60, -1.80), SIMD3(x, 0.60, 1.72)], columns: 2, part: .under, center: SIMD3(0, 0.3, 0))
        }
    }

    /// 一張格狀曲面；沒有給法線時由相鄰的面平均，朝向 center 的外側。
    private mutating func addGrid(_ points: [SIMD3<Float>], columns: Int, part: Part, center: SIMD3<Float>, normals given: [SIMD3<Float>]? = nil) {
        let base = vertices.count, rows = points.count / columns
        var normals = [SIMD3<Float>](repeating: .zero, count: points.count)
        for row in 0..<(rows - 1) {
            for column in 0..<(columns - 1) {
                let a = row * columns + column, b = a + 1, c = a + columns, d = c + 1
                let n = cross(points[d] - points[a], points[c] - points[b])
                for i in [a, b, c, d] { normals[i] += n }
                indices.append(contentsOf: [a, b, c, b, d, c].map { UInt16(base + $0) })
            }
        }
        if let given { normals = given }
        var outward: Float = 0
        for i in points.indices { outward += dot(normals[i], points[i] - center) }
        for i in points.indices {
            let length = simd_length(normals[i]) * (outward < 0 ? -1 : 1)
            vertices.append(Vertex(position: SIMD4(points[i], part.rawValue), normal: SIMD4(abs(length) > 1e-9 ? normals[i] / length : SIMD3(0, 1, 0), 0)))
        }
    }
}
