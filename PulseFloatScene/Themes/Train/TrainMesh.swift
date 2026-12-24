import Foundation
import simd

/// 網格頂點；u、v 是車窗與木板的局部座標，w 是車窗在這節車裡的編號。
struct TrainVertex: BitwiseCopyable {
    var px, py, pz, nx, ny, nz, code, u, v, w: Float
}

/// 材質編號，與 MSL 的 `MAT_…` 相同。
enum TrainMaterial: Float {
    case lacquer = 0, brass, red, steel, iron, wood, roof, window, lens, coal, stone, copper, cabin, line, lamp, bellows
}

/// 建立列車與橋的網格：方塊、旋轉體、管線、弧形板。單位公尺。
struct TrainMesh {
    private(set) var vertices: [TrainVertex] = []
    private(set) var indices: [UInt32] = []

    typealias P3 = SIMD3<Float>
    enum Axis { case x, y, z }

    @discardableResult
    mutating func vertex(_ p: P3, _ n: P3, _ m: TrainMaterial, u: Float = 0, v: Float = 0, w: Float = 0) -> UInt32 {
        let l = simd_length(n), k = l > 1e-6 ? n / l : P3(0, 1, 0)
        vertices.append(TrainVertex(px: p.x, py: p.y, pz: p.z, nx: k.x, ny: k.y, nz: k.z, code: m.rawValue, u: u, v: v, w: w))
        return UInt32(vertices.count - 1)
    }

    /// 四個角依序（uv 為 (0,0)、(1,0)、(1,1)、(0,1)），法線朝 n。
    mutating func quad(_ a: P3, _ b: P3, _ c: P3, _ d: P3, _ n: P3, _ m: TrainMaterial, w: Float = 0) {
        let base = vertex(a, n, m, u: 0, v: 0, w: w)
        vertex(b, n, m, u: 1, v: 0, w: w)
        vertex(c, n, m, u: 1, v: 1, w: w)
        vertex(d, n, m, u: 0, v: 1, w: w)
        indices += [base, base + 1, base + 2, base, base + 2, base + 3]
    }

    mutating func triangles(_ list: [UInt32]) { indices += list }

    mutating func box(_ lo: P3, _ hi: P3, _ m: TrainMaterial) {
        quad(P3(lo.x, lo.y, hi.z), P3(hi.x, lo.y, hi.z), hi, P3(lo.x, hi.y, hi.z), P3(0, 0, 1), m)
        quad(P3(hi.x, lo.y, lo.z), lo, P3(lo.x, hi.y, lo.z), P3(hi.x, hi.y, lo.z), P3(0, 0, -1), m)
        quad(P3(hi.x, lo.y, hi.z), P3(hi.x, lo.y, lo.z), P3(hi.x, hi.y, lo.z), hi, P3(1, 0, 0), m)
        quad(lo, P3(lo.x, lo.y, hi.z), P3(lo.x, hi.y, hi.z), P3(lo.x, hi.y, lo.z), P3(-1, 0, 0), m)
        quad(P3(lo.x, hi.y, hi.z), hi, P3(hi.x, hi.y, lo.z), P3(lo.x, hi.y, lo.z), P3(0, 1, 0), m)
        quad(lo, P3(hi.x, lo.y, lo.z), P3(hi.x, lo.y, hi.z), P3(lo.x, lo.y, hi.z), P3(0, -1, 0), m)
    }

    /// 中心、半長、繞 z 轉 angle 的方塊（輪輻、斜撐）。
    mutating func bar(_ center: P3, half: P3, angle: Float, _ m: TrainMaterial) {
        let first = vertices.count, c = cos(angle), s = sin(angle)
        box(-half, half, m)
        var i = first
        while i < vertices.count {
            let v = vertices[i]
            vertices[i].px = center.x + v.px * c - v.py * s
            vertices[i].py = center.y + v.px * s + v.py * c
            vertices[i].pz = center.z + v.pz
            vertices[i].nx = v.nx * c - v.ny * s
            vertices[i].ny = v.nx * s + v.ny * c
            i += 1
        }
    }

    /// 旋轉體：profile 是（半徑、沿軸位置）；`smooth` 時相鄰兩段的法線平滑相接。
    mutating func lathe(_ profile: [SIMD2<Float>], axis: Axis, at center: P3, segments: Int, smooth: Bool = false, _ m: TrainMaterial) {
        func normal(_ i: Int) -> SIMD2<Float> {
            let d = profile[i + 1] - profile[i]
            return simd_normalize(SIMD2(d.y, -d.x) + SIMD2(1e-7, 0))
        }
        func place(_ r: Float, _ h: Float, _ a: Float) -> P3 {
            let c = cos(a) * r, s = sin(a) * r
            switch axis {
            case .x: return P3(h, c, s)
            case .y: return P3(s, h, c)
            case .z: return P3(c, s, h)
            }
        }
        var i = 0
        while i + 1 < profile.count {
            let flat = normal(i)
            let na = smooth && i > 0 ? simd_normalize(flat + normal(i - 1)) : flat
            let nb = smooth && i + 2 < profile.count ? simd_normalize(flat + normal(i + 1)) : flat
            let base = UInt32(vertices.count)
            var k = 0
            while k <= segments {
                let a = Float(k) / Float(segments) * 2 * .pi
                vertex(center + place(profile[i].x, profile[i].y, a), place(na.x, na.y, a), m, u: Float(k) / Float(segments), v: 0)
                vertex(center + place(profile[i + 1].x, profile[i + 1].y, a), place(nb.x, nb.y, a), m, u: Float(k) / Float(segments), v: 1)
                k += 1
            }
            k = 0
            while k < segments {
                let a = base + UInt32(k) * 2
                indices += [a, a + 2, a + 3, a, a + 3, a + 1]
                k += 1
            }
            i += 1
        }
    }

    /// 沿 x 的實心圓柱。
    mutating func drum(_ x0: Float, _ x1: Float, radius r: Float, y: Float, z: Float, segments: Int = 24, _ m: TrainMaterial) {
        lathe([SIMD2(0, x1), SIMD2(r, x1), SIMD2(r, x0), SIMD2(0, x0)], axis: .x, at: P3(0, y, z), segments: segments, m)
    }

    /// 沿折線的圓管。
    mutating func tube(_ points: [P3], radius: Float, sides: Int = 8, _ m: TrainMaterial) {
        let base = UInt32(vertices.count)
        var i = 0
        while i < points.count {
            let d = simd_normalize(points[min(points.count - 1, i + 1)] - points[max(0, i - 1)])
            let a = simd_normalize(simd_cross(d, abs(d.y) < 0.8 ? P3(0, 1, 0) : P3(0, 0, 1))), b = simd_cross(d, a)
            var k = 0
            while k <= sides {
                let t = Float(k) / Float(sides) * 2 * .pi, n = a * cos(t) + b * sin(t)
                vertex(points[i] + n * radius, n, m)
                k += 1
            }
            i += 1
        }
        let ring = UInt32(sides + 1)
        i = 0
        while i + 1 < points.count {
            var k: UInt32 = 0
            while k < UInt32(sides) {
                let a = base + UInt32(i) * ring + k
                indices += [a, a + ring, a + ring + 1, a, a + ring + 1, a + 1]
                k += 1
            }
            i += 1
        }
    }

    /// 橫斷面（z、y）沿 x 拉長的殼，例如車頂；`ends` 時兩端以扇形封口。
    mutating func shell(_ section: [SIMD2<Float>], x0: Float, x1: Float, ends: Bool, _ m: TrainMaterial) {
        func normal(_ i: Int) -> SIMD2<Float> {
            let a = section[max(0, i - 1)], b = section[min(section.count - 1, i + 1)], d = b - a
            return simd_normalize(SIMD2(-d.y, d.x))
        }
        let base = UInt32(vertices.count)
        var i = 0
        while i < section.count {
            let p = section[i], n = normal(i)
            vertex(P3(x0, p.y, p.x), P3(0, n.y, n.x), m, u: 0, v: Float(i))
            vertex(P3(x1, p.y, p.x), P3(0, n.y, n.x), m, u: 1, v: Float(i))
            i += 1
        }
        i = 0
        while i + 1 < section.count {
            let a = base + UInt32(i) * 2
            indices += [a, a + 1, a + 3, a, a + 3, a + 2]
            i += 1
        }
        guard ends else { return }
        for (x, sign) in [(x0, Float(-1)), (x1, Float(1))] {
            let hub = vertex(P3(x, section[0].y, 0), P3(sign, 0, 0), m)
            i = 0
            while i < section.count { vertex(P3(x, section[i].y, section[i].x), P3(sign, 0, 0), m); i += 1 }
            i = 0
            while i + 1 < section.count { indices += [hub, hub + UInt32(i) + 1, hub + UInt32(i) + 2]; i += 1 }
        }
    }

    /// 繞 z 軸的弧形板（輪罩、配重）：內外半徑、角度範圍、z 範圍。
    mutating func arch(_ center: P3, inner: Float, outer: Float, from a0: Float, to a1: Float, z0: Float, z1: Float, steps: Int, _ m: TrainMaterial) {
        var k = 0
        while k < steps {
            let a = a0 + (a1 - a0) * Float(k) / Float(steps), b = a0 + (a1 - a0) * Float(k + 1) / Float(steps)
            let da = P3(cos(a), sin(a), 0), db = P3(cos(b), sin(b), 0), lo = P3(0, 0, z0), hi = P3(0, 0, z1), mid = da + db
            quad(center + da * inner + hi, center + da * outer + hi, center + db * outer + hi, center + db * inner + hi, P3(0, 0, 1), m)
            quad(center + da * inner + lo, center + da * outer + lo, center + db * outer + lo, center + db * inner + lo, P3(0, 0, -1), m)
            quad(center + da * outer + lo, center + da * outer + hi, center + db * outer + hi, center + db * outer + lo, mid, m)
            quad(center + da * inner + lo, center + da * inner + hi, center + db * inner + hi, center + db * inner + lo, -mid, m)
            k += 1
        }
    }

    mutating func append(_ other: TrainMesh) {
        let base = UInt32(vertices.count)
        vertices += other.vertices
        indices += other.indices.map { $0 + base }
    }

    mutating func map(_ change: (inout TrainVertex) -> Void) {
        var i = 0
        while i < vertices.count { change(&vertices[i]); i += 1 }
    }
}
