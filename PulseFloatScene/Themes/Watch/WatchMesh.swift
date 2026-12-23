import Foundation
import simd

/// 網格頂點；`code` = 材質 × 4 + 面（0 頂面、1 倒角、2 側面），`t` 是游絲、音梳等帶狀零件沿長度的位置。
struct WatchVertex: BitwiseCopyable {
    var px, py, pz, nx, ny, nz, code, t: Float
}

/// 材質編號，與 MSL 的 `MAT_…` 相同。
enum WatchMaterial: Float {
    case bridge = 0, plate, gilt, steel, blued, ruby, gold, spring, comb, drum
}

/// 產生零件的網格：擠出的齒輪、旋轉體、帶倒角的條狀零件。z 朝觀看者；背面看不到，不產生。
struct WatchMesh {
    private(set) var vertices: [WatchVertex] = []
    private(set) var indices: [UInt32] = []

    typealias Point = SIMD2<Float>

    @discardableResult
    mutating func vertex(_ p: SIMD3<Float>, _ n: SIMD3<Float>, _ material: WatchMaterial, _ facet: Float, t: Float = 0) -> UInt32 {
        let l = simd_length(n), u = l > 1e-6 ? n / l : SIMD3(0, 0, 1)
        vertices.append(WatchVertex(px: p.x, py: p.y, pz: p.z, nx: u.x, ny: u.y, nz: u.z, code: material.rawValue * 4 + facet, t: t))
        return UInt32(vertices.count - 1)
    }

    mutating func triangle(_ a: UInt32, _ b: UInt32, _ c: UInt32) { indices.append(a); indices.append(b); indices.append(c) }

    mutating func quad(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32) { triangle(a, b, c); triangle(a, c, d) }

    // MARK: 擠出

    /// 沿外形 outline 的倒角與側面；normals 朝外。倒角由 top 往外往下 bevel。
    mutating func rim(_ outline: [Point], _ normals: [Point], top: Float, bottom: Float, bevel: Float, closed: Bool, _ material: WatchMaterial) {
        let count = outline.count, base = UInt32(vertices.count)
        guard count > 1 else { return }
        var i = 0
        while i < count {
            let p = outline[i], n = normals[i], q = p - n * bevel
            vertex(SIMD3(q, top), SIMD3(n, 0.75), material, 1)
            vertex(SIMD3(p, top - bevel), SIMD3(n, 1.0), material, 1)
            vertex(SIMD3(p, top - bevel), SIMD3(n, 0), material, 2)
            vertex(SIMD3(p, bottom), SIMD3(n, 0), material, 2)
            i += 1
        }
        i = 0
        while i < (closed ? count : count - 1) {
            let a = base + UInt32(i) * 4, b = base + UInt32((i + 1) % count) * 4
            quad(a, a + 1, b + 1, b)
            quad(a + 2, a + 3, b + 3, b + 2)
            i += 1
        }
    }

    /// 兩條點數相同的折線之間的頂面。
    mutating func cap(_ a: [Point], _ b: [Point], z: Float, closed: Bool, _ material: WatchMaterial) {
        let count = min(a.count, b.count), base = UInt32(vertices.count)
        var i = 0
        while i < count {
            vertex(SIMD3(a[i], z), SIMD3(0, 0, 1), material, 0)
            vertex(SIMD3(b[i], z), SIMD3(0, 0, 1), material, 0)
            i += 1
        }
        i = 0
        while i < (closed ? count : count - 1) {
            let p = base + UInt32(i) * 2, q = base + UInt32((i + 1) % count) * 2
            quad(p, p + 1, q + 1, q)
            i += 1
        }
    }

    /// 外形是 outer、內孔是半徑 inner 的圓（inner 為 0 時收到中心）的環形板。outer 要依角度遞增繞一圈。
    mutating func ring(outer: [Point], inner: Float, top: Float, bottom: Float, bevel: Float, _ material: WatchMaterial) {
        let normals = Self.normals(outer, closed: true)
        rim(outer, normals, top: top, bottom: bottom, bevel: bevel, closed: true, material)
        let shrunk = zip(outer, normals).map { $0 - $1 * bevel }
        guard inner > 0 else {
            cap(shrunk, [Point](repeating: .zero, count: outer.count), z: top, closed: true, material)
            return
        }
        let hole = outer.map { simd_normalize($0) * inner }
        cap(shrunk, hole.map { $0 * ((inner + bevel) / inner) }, z: top, closed: true, material)
        rim(hole, hole.map { -simd_normalize($0) }, top: top, bottom: bottom, bevel: bevel, closed: true, material)
    }

    /// 沿中心線、寬度會變的條狀零件（輪輻、叉、指針）。
    mutating func bar(_ center: [Point], halfWidth: [Float], top: Float, bottom: Float, bevel: Float, _ material: WatchMaterial) {
        let along = Self.normals(center, closed: false)
        var left: [Point] = [], right: [Point] = [], i = 0
        while i < center.count {
            left.append(center[i] + along[i] * halfWidth[i])
            right.append(center[i] - along[i] * halfWidth[i])
            i += 1
        }
        let nl = Self.normals(left, closed: false), nr = Self.normals(right, closed: false).map { -$0 }
        rim(left, nl, top: top, bottom: bottom, bevel: bevel, closed: false, material)
        rim(right, nr, top: top, bottom: bottom, bevel: bevel, closed: false, material)
        cap(zip(left, nl).map { $0 - $1 * bevel }, zip(right, nr).map { $0 - $1 * bevel }, z: top, closed: false, material)
    }

    /// 旋轉體：profile 由內而外（內壁往上、外壁往下）排列，`facet` 屬於由該點開始的那一段；
    /// 相鄰兩段的面相同時法線平滑相接，否則是稜線。
    mutating func lathe(_ profile: [(r: Float, z: Float, facet: Float)], segments: Int, _ material: WatchMaterial) {
        var i = 0
        while i + 1 < profile.count {
            let a = profile[i], b = profile[i + 1]
            func slope(_ j: Int) -> Point {
                let p = profile[j], q = profile[j + 1]
                return simd_normalize(Point(p.z - q.z, q.r - p.r) + Point(0, 1e-5))
            }
            let flat = slope(i)
            let na = i > 0 && profile[i - 1].facet == a.facet && a.facet != 0 ? simd_normalize(flat + slope(i - 1)) : flat
            let nb = i + 2 < profile.count && b.facet == a.facet && a.facet != 0 ? simd_normalize(flat + slope(i + 1)) : flat
            let base = UInt32(vertices.count)
            var s = 0
            while s <= segments {
                let angle = Float(s) / Float(segments) * 2 * .pi, d = Point(cos(angle), sin(angle))
                vertex(SIMD3(d * a.r, a.z), SIMD3(d * na.x, na.y), material, a.facet)
                vertex(SIMD3(d * b.r, b.z), SIMD3(d * nb.x, nb.y), material, a.facet)
                if s > 0 {
                    let k = base + UInt32(s) * 2
                    quad(k - 2, k - 1, k + 1, k)
                }
                s += 1
            }
            i += 1
        }
    }

    // MARK: 齒輪

    /// 齒輪：漸開線齒圈、弧形輪輻與輪轂。spokes 為 0 時是實心的小齒輪；bend 是輪輻的彎曲量。
    mutating func gear(_ gear: WatchKinematics.Gear, top: Float, thickness: Float, rimWidth: Float, spokes: Int, bend: Float, hub: Float,
                       bevel: Float, _ material: WatchMaterial) {
        let bottom = top - thickness, outline = Self.toothOutline(gear)
        guard spokes > 0 else {
            ring(outer: outline, inner: hub, top: top, bottom: bottom, bevel: bevel, material)
            return
        }
        let inner = Float(gear.rootRadius) - rimWidth
        ring(outer: outline, inner: inner, top: top, bottom: bottom, bevel: bevel, material)
        ring(outer: Self.circle(hub, 40), inner: hub * 0.42, top: top, bottom: bottom, bevel: bevel, material)
        var s = 0
        while s < spokes {
            let start = Float(s) / Float(spokes) * 2 * .pi
            var line: [Point] = [], widths: [Float] = [], k = 0
            while k <= 12 {
                let u = Float(k) / 12, r = simd_mix(hub * 0.86, inner + rimWidth * 0.35, u)
                let angle = start + bend * sin(u * .pi * 0.5) * (0.4 + 0.6 * u)
                line.append(Point(cos(angle), sin(angle)) * r)
                widths.append(rimWidth * (0.36 + 0.42 * pow(abs(2 * u - 1.05), 2.2)))
                k += 1
            }
            bar(line, halfWidth: widths, top: top - 0.012, bottom: bottom + 0.01, bevel: bevel, material)
            s += 1
        }
    }

    /// 一整圈齒的外形，角度遞增；第 0 齒的中心在角度 0。
    static func toothOutline(_ gear: WatchKinematics.Gear) -> [Point] {
        let pitch = gear.pitchRadius, pressure = 20.0 * Double.pi / 180, base = pitch * cos(pressure)
        let tip = gear.tipRadius, root = gear.rootRadius, step = 2 * Double.pi / Double(gear.teeth)
        func involute(_ r: Double) -> Double {
            let a = acos(min(1, base / max(r, base)))
            return tan(a) - a
        }
        /// 半徑 r 處的半齒角；5% 的背隙。
        func half(_ r: Double) -> Double { step / 4 * 0.95 + (tan(pressure) - pressure) - involute(r) }
        let flank = [max(root + gear.module * 0.35, base * 0.995), pitch - gear.module * 0.2, pitch + gear.module * 0.42, tip - gear.module * 0.14]
        var side: [(r: Double, a: Double)] = [(root, min(step * 0.46, half(flank[0]) * 1.12))]
        for r in flank { side.append((r, half(r))) }
        side.append((tip, half(tip) * 0.55))
        var points: [Point] = [], tooth = 0
        while tooth < gear.teeth {
            let center = Double(tooth) * step
            for p in side { points.append(Point(Float(cos(center - p.a) * p.r), Float(sin(center - p.a) * p.r))) }
            for p in side.reversed() { points.append(Point(Float(cos(center + p.a) * p.r), Float(sin(center + p.a) * p.r))) }
            tooth += 1
        }
        return points
    }

    /// 擒縱輪的杵形齒：齒尖朝轉動方向（順時針）勾。
    static func escapeOutline() -> [Point] {
        let step = 2 * Float.pi / Float(WatchKinematics.escapeTeeth), tip = Float(WatchKinematics.escapeRadius)
        let side: [(r: Float, a: Float)] = [(0.70, -0.30), (0.76, -0.16), (0.90, -0.035), (0.985, 0.0), (1.0, 0.03), (0.965, 0.19), (0.93, 0.20),
                                            (0.84, 0.17), (0.76, 0.24), (0.71, 0.38), (0.695, 0.55)]
        var points: [Point] = [], tooth = 0
        while tooth < WatchKinematics.escapeTeeth {
            for p in side {
                let angle = (Float(tooth) + p.a) * step
                points.append(Point(cos(angle), sin(angle)) * (p.r * tip))
            }
            tooth += 1
        }
        return points
    }

    /// 逆時針的圓。
    static func circle(_ radius: Float, _ segments: Int) -> [Point] {
        (0..<segments).map { i in
            let angle = Float(i) / Float(segments) * 2 * .pi
            return Point(cos(angle), sin(angle)) * radius
        }
    }

    /// 折線在每一點的法線（前進方向的右側；逆時針外形時朝外）。
    static func normals(_ line: [Point], closed: Bool) -> [Point] {
        let n = line.count
        return (0..<n).map { i in
            let a = closed ? line[(i + n - 1) % n] : line[max(0, i - 1)], b = closed ? line[(i + 1) % n] : line[min(n - 1, i + 1)]
            let d = b - a, l = simd_length(d)
            return l > 1e-7 ? Point(d.y, -d.x) / l : Point(1, 0)
        }
    }

    // MARK: 帶狀彈簧與音梳

    /// 螺旋彈簧的一條帶子：px 是沿長度 0...1，py 是 −1 內側／+1 外側，形狀在頂點著色器決定。
    mutating func spiral(segments: Int) {
        let base = UInt32(vertices.count)
        var i = 0
        while i <= segments {
            let t = Float(i) / Float(segments)
            for (side, z, n) in [(Float(-1), Float(0), Float(-1)), (-1, 1, -1), (-1, 1, 0), (1, 1, 0), (1, 1, 1), (1, 0, 1)] {
                vertex(SIMD3(t, side, z), SIMD3(n, 0, n == 0 ? 1 : 0), .spring, n == 0 ? 0 : 2, t: t)
            }
            if i > 0 {
                let a = base + UInt32(i - 1) * 6
                for k in [UInt32(0), 2, 4] { quad(a + k, a + k + 1, a + k + 7, a + k + 6) }
            }
            i += 1
        }
    }

    /// 音梳的一根齒：px 橫向 −0.5...0.5、py 沿長度 0...1、pz 厚度 −1（背）...1（面向觀看者）。
    mutating func combTooth(segments: Int) {
        let section: [(x: Float, z: Float, nx: Float, nz: Float, facet: Float)] = [
            (-0.5, -1, -1, 0, 2), (-0.5, 0.55, -1, 0, 2), (-0.5, 0.55, -0.8, 0.8, 1), (-0.30, 1, -0.8, 0.8, 1),
            (-0.30, 1, 0, 1, 0), (0.30, 1, 0, 1, 0), (0.30, 1, 0.8, 0.8, 1), (0.5, 0.55, 0.8, 0.8, 1), (0.5, 0.55, 1, 0, 2), (0.5, -1, 1, 0, 2)]
        let base = UInt32(vertices.count), stride = UInt32(section.count)
        var i = 0
        while i <= segments {
            let t = Float(i) / Float(segments)
            for p in section { vertex(SIMD3(p.x, t, p.z), SIMD3(p.nx, 0, p.nz), .comb, p.facet, t: t) }
            if i > 0 {
                let a = base + UInt32(i - 1) * stride
                var k: UInt32 = 0
                while k < stride { quad(a + k, a + k + 1, a + k + stride + 1, a + k + stride); k += 2 }
            }
            i += 1
        }
        // 齒尖的端面（法線沿長度方向）。
        let tip = UInt32(vertices.count)
        for (x, z) in [(Float(-0.5), Float(-1)), (0.5, -1), (0.5, 0.55), (0.30, 1), (-0.30, 1), (-0.5, 0.55)] {
            vertex(SIMD3(x, 1, z), SIMD3(0, 1, 0), .comb, 3, t: 1)
        }
        for k in [UInt32(1), 2, 3, 4] { triangle(tip, tip + k, tip + k + 1) }
    }
}
