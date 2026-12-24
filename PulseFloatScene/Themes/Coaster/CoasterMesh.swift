import Foundation
import simd

/// 有面的東西：甲板、旋轉木馬、帳篷、攤位（靜態一份），車廂與摩天輪車廂（各畫很多次）。
struct CoasterMesh: Sendable {
    /// w 分量：place 是材質，normal 是條紋參數。
    struct Vertex: BitwiseCopyable { var place, normal: SIMD4<Float> }
    enum Paint: Float { case deck, roof, canopy, drum, tent, booth, back, gondola, car, seat, rider, lamp }

    static let shared = CoasterMesh()
    private(set) var vertices: [Vertex] = []
    /// 三段的頂點範圍：靜態、摩天輪車廂、車。
    private(set) var ranges: [Range<Int>] = []

    private init() {
        addDeck()
        addCarousel()
        for (i, tent) in CoasterPark.tents.enumerated() { addTent(tent, shift: i % 2 == 0 ? 0 : 0.4) }
        addGallery()
        ranges.append(0..<vertices.count)
        let gondola = vertices.count
        addGondola()
        ranges.append(gondola..<vertices.count)
        let car = vertices.count
        addCar()
        ranges.append(car..<vertices.count)
    }

    private mutating func triangle(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ na: SIMD3<Float>, _ nb: SIMD3<Float>, _ nc: SIMD3<Float>,
                                   _ paint: Paint, _ ua: Float = 0, _ ub: Float = 0, _ uc: Float = 0) {
        vertices.append(Vertex(place: SIMD4(a, paint.rawValue), normal: SIMD4(na, ua)))
        vertices.append(Vertex(place: SIMD4(b, paint.rawValue), normal: SIMD4(nb, ub)))
        vertices.append(Vertex(place: SIMD4(c, paint.rawValue), normal: SIMD4(nc, uc)))
    }

    private mutating func quad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, _ paint: Paint, _ ua: Float = 0, _ ub: Float = 0) {
        let cross = simd_cross(b - a, d - a), n = simd_length(cross) > 1e-9 ? simd_normalize(cross) : SIMD3(0, 1, 0)
        triangle(a, b, c, n, n, n, paint, ua, ub, ub)
        triangle(a, c, d, n, n, n, paint, ua, ub, ua)
    }

    private mutating func box(_ center: SIMD3<Float>, _ half: SIMD3<Float>, _ paint: Paint) {
        for axis in 0..<3 {
            for side in [Float(-1), 1] {
                var n = SIMD3<Float>.zero, u = SIMD3<Float>.zero, v = SIMD3<Float>.zero
                n[axis] = side * half[axis]
                u[(axis + 1) % 3] = half[(axis + 1) % 3]
                v[(axis + 2) % 3] = half[(axis + 2) % 3] * side
                quad(center + n - u - v, center + n + u - v, center + n + u + v, center + n - u + v, paint)
            }
        }
    }

    /// 旋轉體：剖面由下往上（半徑、高度），法線由剖面算。
    private mutating func lathe(_ center: SIMD3<Float>, _ profile: [SIMD2<Float>], _ segments: Int, _ paint: Paint) {
        for k in 0..<(profile.count - 1) {
            let a = profile[k], b = profile[k + 1], edge = b - a, slope = simd_normalize(SIMD2(edge.y, -edge.x))
            for i in 0..<segments {
                let u0 = Float(i) / Float(segments), u1 = Float(i + 1) / Float(segments)
                func at(_ p: SIMD2<Float>, _ u: Float) -> SIMD3<Float> { center + SIMD3(cos(u * 2 * .pi) * p.x, p.y, sin(u * 2 * .pi) * p.x) }
                func normal(_ u: Float) -> SIMD3<Float> { SIMD3(cos(u * 2 * .pi) * slope.x, slope.y, sin(u * 2 * .pi) * slope.x) }
                triangle(at(a, u0), at(a, u1), at(b, u1), normal(u0), normal(u1), normal(u1), paint, u0, u1, u1)
                triangle(at(a, u0), at(b, u1), at(b, u0), normal(u0), normal(u1), normal(u0), paint, u0, u1, u0)
            }
        }
    }

    private mutating func addDeck() {
        box(SIMD3(0, 0.52, -4.6), SIMD3(12.9, 0.08, 5.8), .deck)
        box(SIMD3(13.6, 0.52, -3.4), SIMD3(2.6, 0.08, 1.2), .deck)
    }

    private mutating func addCarousel() {
        let c = CoasterPark.carouselCenter
        lathe(c, [SIMD2(0, 0.10), SIMD2(1.62, 0.08), SIMD2(1.62, -0.10)].reversed(), 40, .drum)
        lathe(c, [SIMD2(0.40, 0.1), SIMD2(0.40, 1.80)], 20, .drum)
        lathe(c, [SIMD2(1.78, 1.70), SIMD2(1.78, 1.96)], 48, .canopy)
        var roof: [SIMD2<Float>] = []
        for k in 0...6 {
            let u = Float(k) / 6
            roof.append(SIMD2(1.78 * (1 - u) + 0.04 * u, 1.96 + 0.92 * pow(u, 1.5)))
        }
        lathe(c, roof, 48, .roof)
    }

    /// shift 是材質的小數部分：布的顏色交替。
    private mutating func addTent(_ tent: CoasterPark.Tent, shift: Float) {
        let first = vertices.count
        defer { for i in first..<vertices.count { vertices[i].place.w += shift } }
        lathe(tent.center, [SIMD2(tent.radius * 0.94, 0), SIMD2(tent.radius * 0.94, tent.eave)], 24, .tent)
        var roof: [SIMD2<Float>] = [SIMD2(tent.radius + 0.06, tent.eave - 0.12)]
        for k in 0...5 {
            let u = Float(k) / 5
            roof.append(SIMD2((tent.radius + 0.06) * (1 - u) + 0.015, tent.eave + (tent.peak - tent.eave) * pow(u, 1.45)))
        }
        lathe(tent.center, roof, 24, .tent)
    }

    private mutating func addGallery() {
        let c = CoasterPark.galleryCenter
        box(c + SIMD3(0, 0.92, 0.30), SIMD3(1.05, 0.72, 0.03), .back)
        box(c + SIMD3(0, 0.20, 0.52), SIMD3(1.05, 0.20, 0.08), .booth)
        for side in [Float(-1), 1] { box(c + SIMD3(side * 1.05, 0.82, 0.42), SIMD3(0.05, 0.82, 0.20), .booth) }
        // 斜屋簷。
        let l = c + SIMD3(-1.18, 1.92, 0.05), r = c + SIMD3(1.18, 1.92, 0.05), dl = c + SIMD3(-1.18, 1.66, 0.74), dr = c + SIMD3(1.18, 1.66, 0.74)
        for k in 0..<12 {
            let a = Float(k) / 12, b = Float(k + 1) / 12
            quad(dl + (dr - dl) * a, dl + (dr - dl) * b, l + (r - l) * b, l + (r - l) * a, .canopy, a * 0.5, b * 0.5)
        }
    }

    /// 原點在輪緣的吊點，車廂垂在下面。
    private mutating func addGondola() {
        lathe(SIMD3(0, 0, 0), [SIMD2(0.02, -0.50), SIMD2(0.16, -0.47), SIMD2(0.19, -0.30)], 12, .gondola)
        lathe(SIMD3(0, 0, 0), [SIMD2(0.23, -0.13), SIMD2(0.12, -0.05), SIMD2(0.01, -0.02)], 12, .gondola)
        for i in 0..<4 {
            let a = Float(i) * .pi / 2 + 0.6, p = SIMD3(cos(a) * 0.17, Float(0), sin(a) * 0.17)
            box(p + SIMD3(0, -0.21, 0), SIMD3(0.010, 0.10, 0.010), .gondola)
        }
        lathe(SIMD3(0, 0, 0), [SIMD2(0.07, -0.28), SIMD2(0.07, -0.16), SIMD2(0.01, -0.13)], 8, .lamp)
    }

    /// 座標：x 右、y 上、z 前（車身中心，原點在軌道面）。車頭有弧度、兩側往內收的船形車身。
    private mutating func addCar() {
        // 每個斷面：前後位置、半寬、底、側板高。
        let ribs: [SIMD4<Float>] = [SIMD4(-0.33, 0.13, 0.08, 0.30), SIMD4(-0.27, 0.165, 0.055, 0.36), SIMD4(-0.05, 0.175, 0.05, 0.27),
                                    SIMD4(0.12, 0.170, 0.05, 0.29), SIMD4(0.27, 0.135, 0.06, 0.24), SIMD4(0.36, 0.055, 0.10, 0.17)]
        func ring(_ r: SIMD4<Float>) -> [SIMD3<Float>] {
            [SIMD3(-r.y * 0.6, r.z, r.x), SIMD3(-r.y, r.z + 0.07, r.x), SIMD3(-r.y * 0.92, r.w, r.x),
             SIMD3(r.y * 0.92, r.w, r.x), SIMD3(r.y, r.z + 0.07, r.x), SIMD3(r.y * 0.6, r.z, r.x)]
        }
        // 斷面之間用 Catmull-Rom 補密，車頭才是一道連續的弧。
        let fine = 4
        var hull: [SIMD4<Float>] = []
        for i in 0..<(ribs.count - 1) {
            let a = ribs[max(0, i - 1)], b = ribs[i], c = ribs[i + 1], d = ribs[min(ribs.count - 1, i + 2)]
            for k in 0..<fine {
                let t = Float(k) / Float(fine), t2 = t * t, t3 = t2 * t
                let bend = (2 * b) + (c - a) * t
                hull.append(0.5 * (bend + (2 * a - 5 * b + 4 * c - d) * t2 + (3 * b - a - 3 * c + d) * t3))
            }
        }
        hull.append(ribs[ribs.count - 1])
        for i in 0..<(hull.count - 1) {
            let a = ring(hull[i]), b = ring(hull[i + 1])
            for k in 0..<a.count {
                let next = (k + 1) % a.count
                if k == 2 {
                    // 車頭上蓋中間隆起；乘客坐的那一段是開口。
                    let open = hull[i].x < 0.10, high: Float = open ? -0.03 : 0.035
                    let ma = (a[k] + a[next]) / 2 + SIMD3(0, high, 0), mb = (b[k] + b[next]) / 2 + SIMD3(0, high, 0)
                    quad(a[k], ma, mb, b[k], open ? .seat : .car)
                    quad(ma, a[next], b[next], mb, open ? .seat : .car)
                } else {
                    quad(a[k], a[next], b[next], b[k], .car)
                }
            }
        }
        let tail = ring(ribs[0])
        quad(tail[0], tail[5], tail[4], tail[1], .car)
        quad(tail[1], tail[4], tail[3], tail[2], .car)
        for side in [Float(-1), 1] {
            box(SIMD3(side * 0.075, 0.33, -0.10), SIMD3(0.048, 0.07, 0.035), .rider)
            lathe(SIMD3(side * 0.075, 0.0, -0.09), [SIMD2(0.002, 0.40), SIMD2(0.040, 0.425), SIMD2(0.042, 0.465), SIMD2(0.002, 0.50)], 8, .rider)
            box(SIMD3(side * 0.13, 0.05, 0.16), SIMD3(0.03, 0.04, 0.05), .seat)
            box(SIMD3(side * 0.13, 0.05, -0.18), SIMD3(0.03, 0.04, 0.05), .seat)
            box(SIMD3(side * 0.070, 0.165, 0.345), SIMD3(0.022, 0.018, 0.012), .lamp)
        }
        box(SIMD3(0, 0.345, 0.10), SIMD3(0.115, 0.006, 0.006), .seat)
    }
}
