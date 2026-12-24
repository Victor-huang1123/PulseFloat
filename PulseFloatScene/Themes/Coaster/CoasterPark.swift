import Foundation
import simd

/// 樂園裡的靜態東西：鋼管與木桿（`Beam`）、燈泡（`Bulb`）。整座樂園只建一次，會動的部分由 shader 依 `group` 轉。
struct CoasterPark: Sendable {
    /// 一根圓管：兩端的位置與半徑（w）；info 是材質、會動的群組、兩個參數。
    struct Beam: BitwiseCopyable { var a, b, info: SIMD4<Float> }
    /// 一顆燈泡：位置與半徑；info 是種類與三個參數（意義由種類決定，見 `CoasterBulbShaders`）。
    struct Bulb: BitwiseCopyable { var place, info: SIMD4<Float> }

    enum Material: Float { case tie, lattice, wheel, wood, post, horse, gold, visitor }
    enum Lamp: Float { case string, spoke, rim, column, roof, gallery, rail, lift, coast, canopy, fence, arch, sea }

    static let shared = CoasterPark()
    static let carouselCenter = SIMD3<Float>(9.1, 0.72, -0.9)
    static let galleryCenter = SIMD3<Float>(3.6, 0.6, -0.5)
    static let columnSpan: Float = 11.95
    static let columnHeight: Float = 2.95
    static let spokes = 24

    private(set) var beams: [Beam] = []
    private(set) var bulbs: [Bulb] = []

    static func columnX(_ i: Int) -> Float { -columnSpan + 2 * columnSpan * Float(i) / Float(CoasterMotion.columns - 1) }

    private init() {
        let track = CoasterTrack.shared
        addTies(track)
        addSupports(track)
        addColumns()
        addWheel()
        addArches(track)
        addPier()
        addVisitors()
        addCarousel()
        addGallery()
        addCoast()
        addSea(track)
    }

    private mutating func beam(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ radius: Float, _ material: Material, group: Float = 0, end: Float? = nil,
                               _ x: Float = 0, _ y: Float = 0) {
        beams.append(Beam(a: SIMD4(a, radius), b: SIMD4(b, end ?? radius), info: SIMD4(material.rawValue, group, x, y)))
    }

    private mutating func bulb(_ p: SIMD3<Float>, _ radius: Float, _ lamp: Lamp, _ x: Float = 0, _ y: Float = 0, _ z: Float = 0) {
        bulbs.append(Bulb(place: SIMD4(p, radius), info: SIMD4(lamp.rawValue, x, y, z)))
    }

    // MARK: 軌道

    private mutating func addTies(_ track: CoasterTrack) {
        let count = 340
        for i in 0..<count {
            let s = track.length * Float(i) / Float(count), f = track.at(s)
            let spine = f.position - f.up * 0.17
            beam(f.position - f.right * 0.17, spine, 0.016, .tie)
            beam(f.position + f.right * 0.17, spine, 0.016, .tie)
            // 軌道兩側的燈串：夜裡勾出整條路線的輪廓，大坡與迴圈加倍。
            if s > track.marks.foot, s < track.marks.loopEnd {
                let half = track.at(s + track.length / Float(count) / 2)
                bulb(half.position + half.right * (i % 2 == 0 ? 0.23 : -0.23) - half.up * 0.02, 0.040, .rail, s / track.length)
            }
            bulb(f.position + f.right * (i % 2 == 0 ? 0.23 : -0.23) - f.up * 0.02, abs(f.position.z - CoasterTrack.trestleDepth) < 0.4 ? 0.026 : 0.040, .rail, s / track.length)
        }
        // 鏈條坡兩側一對一對的燈。
        let m = track.marks, pairs = 12
        for i in 0..<pairs {
            let u = (Float(i) + 0.6) / Float(pairs), f = track.at(m.foot + (m.crest - m.foot) * u)
            for side in [Float(-1), 1] {
                let base = f.position + f.right * side * 0.46 - f.up * 0.12, top = base + SIMD3(0, 0.62, 0)
                beam(base, top, 0.014, .lattice)
                beam(base, f.position + f.right * side * 0.17, 0.012, .lattice)
                bulb(top, 0.062, .lift, u)
            }
        }
    }

    private mutating func addSupports(_ track: CoasterTrack) {
        let m = track.marks
        /// 門形塔架：兩支斜腿、橫桿與交叉斜撐。
        func tower(_ f: CoasterTrack.Frame) {
            let top = f.position - f.up * 0.17
            let flat = simd_normalize(simd_cross(SIMD3(f.forward.x, 0, f.forward.z), SIMD3(0, 1, 0)))
            let height = top.y - 0.6
            guard height > 0.4 else { return beam(top, SIMD3(top.x, 0.6, top.z), 0.030, .lattice) }
            func leg(_ side: Float, _ h: Float) -> SIMD3<Float> { SIMD3(top.x, 0.6 + h, top.z) + flat * side * (0.10 + 0.085 * (height - h)) }
            beam(leg(-1, 0), leg(-1, height), 0.030, .lattice)
            beam(leg(1, 0), leg(1, height), 0.030, .lattice)
            var h: Float = 0
            while h + 0.75 < height {
                beam(leg(-1, h + 0.75), leg(1, h + 0.75), 0.016, .lattice)
                beam(leg(-1, h), leg(1, h + 0.75), 0.011, .lattice)
                beam(leg(1, h), leg(-1, h + 0.75), 0.011, .lattice)
                h += 0.75
            }
        }
        var s = m.foot + 0.5
        while s < m.valley - 0.6 { tower(track.at(s)); s += 1.02 }
        // 迴圈由兩側的主柱撐住，柱腳落在碼頭上。
        for u in [Float(0.20), 0.34, 0.66, 0.80] {
            let f = track.at(m.valley + (m.loopEnd - m.valley) * u), out = f.position - f.up * 0.17
            let side: Float = u < 0.5 ? -1 : 1
            beam(out, SIMD3(out.x + side * 0.55, 0.6, out.z + side * 0.75), 0.036, .lattice)
        }
        s = m.loopEnd + 0.8
        while s < m.hub - 5 { tower(track.at(s)); s += 1.5 }
        // 水面上的那一段是一根根細樁。
        s = m.water - 3.2
        while s < track.length - 6 {
            let p = track.at(s).position
            if abs(p.z - CoasterTrack.trestleDepth) > 0.45 { beam(SIMD3(p.x, p.y - 0.17, p.z), SIMD3(p.x, 0, p.z), 0.026, .wood) }
            s += 1.15
        }
        beam(SIMD3(15.6, 1.4, -1.2), SIMD3(15.6, 0, -1.2), 0.04, .wood)
    }

    private mutating func addColumns() {
        let z = CoasterTrack.trestleDepth, rows = 21
        for i in 0..<CoasterMotion.columns {
            let x = Self.columnX(i), top = CoasterTrack.trestleHeight(x) - 0.2
            beam(SIMD3(x, 0, z), SIMD3(x, top, z), 0.040, .post, Float(i))
            if i + 1 < CoasterMotion.columns {
                let next = Self.columnX(i + 1)
                beam(SIMD3(x, top, z), SIMD3(next, CoasterTrack.trestleHeight(next) - 0.2, z), 0.022, .post, Float(i))
                if i % 2 == 0 { beam(SIMD3(x, top - 0.02, z), SIMD3(next, top - 0.44, z), 0.012, .post, Float(i)) } else {
                    beam(SIMD3(x, top - 0.44, z), SIMD3(next, top - 0.02, z), 0.012, .post, Float(i))
                }
            }
            for k in 0..<rows {
                let u = (Float(k) + 0.5) / Float(rows)
                bulb(SIMD3(x, 0.10 + u * Self.columnHeight, z + 0.05), 0.062, .column, Float(i), u, 1 / Float(rows))
            }
        }
    }

    // MARK: 摩天輪（座標在輪面上：x 右、y 上、z 法線）

    private mutating func addWheel() {
        let outer = CoasterTrack.wheelRadius, inner = CoasterTrack.hubRadius + 0.14, depth: Float = 0.24
        func at(_ r: Float, _ turn: Float, _ z: Float) -> SIMD3<Float> { SIMD3(r * cos(turn * 2 * .pi), r * sin(turn * 2 * .pi), z) }
        let segments = 72
        for z in [-depth, depth] {
            for (r, size) in [(outer, Float(0.040)), (outer - 0.26, 0.020), (inner, 0.052)] {
                for i in 0..<segments {
                    beam(at(r, Float(i) / Float(segments), z), at(r, Float(i + 1) / Float(segments), z), size, .wheel, group: 1)
                }
            }
            for i in 0..<Self.spokes {
                let u = Float(i) / Float(Self.spokes), half = 0.5 / Float(Self.spokes)
                beam(at(inner, u, z), at(outer, u, z), 0.020, .wheel, group: 1)
                beam(at(outer - 0.26, u + half, z), at(outer, u, z), 0.012, .wheel, group: 1)
                beam(at(outer - 0.26, u + half, z), at(outer, u + 2 * half, z), 0.012, .wheel, group: 1)
            }
        }
        for i in 0..<Self.spokes {
            let u = Float(i) / Float(Self.spokes)
            beam(at(outer, u, -depth), at(outer, u, depth), 0.018, .wheel, group: 1)
            beam(at(inner, u, -depth), at(inner, u, depth), 0.018, .wheel, group: 1)
        }
        let rows = 14
        for i in 0..<Self.spokes {
            for k in 0..<rows {
                let v = (Float(k) + 0.7) / Float(rows), r = inner + (outer - 0.10 - inner) * v
                bulb(at(r, Float(i) / Float(Self.spokes), depth + 0.03), 0.036, .spoke, r / outer, Float(i) / Float(Self.spokes))
            }
        }
        for i in 0..<144 { bulb(at(outer, Float(i) / 144, depth + 0.04), 0.036, .rim, 1, Float(i) / 144) }
        for i in 0..<48 { bulb(at(inner, Float(i) / 48, depth + 0.05), 0.040, .rim, inner / outer, Float(i) / 48) }
        // 固定不轉的軸承環與四支大斜腿。
        let c = CoasterTrack.wheelCenter, n = CoasterTrack.wheelNormal, side = CoasterTrack.wheelRight, ring = CoasterTrack.hubRadius + 0.02
        for z in [Float(-0.42), 0.42] {
            for i in 0..<40 {
                func on(_ k: Int) -> SIMD3<Float> {
                    let p = at(ring, Float(k) / 40, z)
                    return c + side * p.x + SIMD3(0, p.y, 0) + n * p.z
                }
                beam(on(i), on(i + 1), 0.040, .lattice)
            }
            for direction in [Float(-1), 1] {
                let top = c + side * direction * ring * 0.86 + SIMD3(0, -ring * 0.5, 0) + n * z
                let foot = c + side * direction * 2.35 + n * z * 2.6
                beam(top, SIMD3(foot.x, 0.6, foot.z), 0.060, .lattice, end: 0.075)
            }
        }
    }

    // MARK: 碼頭

    /// 軌道外圍一圈圈的燈環：坐在車上一個接一個從身邊掠過，速度全靠它們。
    private mutating func addArches(_ track: CoasterTrack) {
        let m = track.marks
        func arches(from: Float, to: Float, step: Float) {
            var s = from, index: Float = 0
            while s < to {
                let f = track.at(s), center = f.position + f.up * 0.34
                for k in 0..<22 {
                    let a = 2 * Float.pi * (Float(k) + 0.5) / 22
                    bulb(center + (f.right * cos(a) + f.up * sin(a)) * 0.80, 0.032, .arch, index, Float(k) / 22, s / track.length)
                }
                s += step
                index += 1
            }
        }
        arches(from: m.valley - 2.6, to: m.valley + 0.5, step: 0.76)
        arches(from: m.loopEnd + 0.4, to: m.hub - 5.2, step: 1.05)
    }

    /// 散步的人：矮矮的剪影，讓樂園有大小。
    private mutating func addVisitors() {
        for i in 0..<130 {
            func random(_ salt: Float) -> Float {
                let v = sin(Float(i) * 12.9898 + salt * 78.233) * 43_758.547
                return v - v.rounded(.down)
            }
            let front = i % 5 < 3, x = -12.2 + 24.4 * random(1), z = front ? 0.25 + 0.75 * random(2) : -9.6 + 7.5 * random(2), tall = 0.25 + 0.09 * random(3)
            let foot = SIMD3<Float>(x, 0.6, z)
            beam(foot, foot + SIMD3(0, tall * 0.72, 0), 0.036, .visitor, end: 0.046, random(4))
            beam(foot + SIMD3(0, tall * 0.84, 0), foot + SIMD3(0, tall, 0), 0.030, .visitor, end: 0.026, random(4), 1)
        }
    }

    private mutating func addPier() {
        var x: Float = -12.6
        while x <= 12.7 {
            beam(SIMD3(x, 0, 1.18), SIMD3(x, 0.5, 1.18), 0.055, .wood)
            beam(SIMD3(x, 0.6, 1.22), SIMD3(x, 0.95, 1.22), 0.014, .wood)
            x += 0.84
        }
        beam(SIMD3(-12.8, 0.95, 1.22), SIMD3(12.8, 0.95, 1.22), 0.014, .wood)
        beam(SIMD3(-12.8, 0.78, 1.22), SIMD3(12.8, 0.78, 1.22), 0.009, .wood)
        for i in 0..<100 { bulb(SIMD3(-12.6 + 25.2 * Float(i) / 99, 0.56, 1.27), 0.026, .fence, Float(i) / 99) }
        // 碼頭另外三邊的邊燈：從空中看得出碼頭的形狀。
        for i in 0..<90 { bulb(SIMD3(-12.6 + 27.6 * Float(i) / 89, 0.70, -10.3), 0.030, .fence, Float(i) / 89) }
        for i in 0..<36 { bulb(SIMD3(-12.8, 0.70, -10.2 + 11.4 * Float(i) / 35), 0.030, .fence, Float(i) / 35) }
        addStrings([SIMD3(-5.2, 2.95, 0.2), SIMD3(-2.9, 2.75, -1.6), SIMD3(-0.6, 3.05, 0.1), SIMD3(1.7, 2.75, -1.7), SIMD3(5.6, 3.05, 0.1),
                    SIMD3(7.0, 2.8, -2.2), SIMD3(11.6, 3.0, 0.0)])
        addStrings([SIMD3(11.5, 2.5, -5.4), SIMD3(9.0, 2.4, -9.6), SIMD3(6.6, 2.5, -5.2), SIMD3(4.0, 2.4, -9.7), SIMD3(1.6, 2.5, -6.0), SIMD3(-1.0, 2.4, -9.8)])
        for tent in Self.tents {
            for k in 0..<14 {
                let a = 2 * Float.pi * Float(k) / 14
                bulb(tent.center + SIMD3(cos(a) * (tent.radius + 0.07), tent.eave - 0.02, sin(a) * (tent.radius + 0.07)), 0.026, .canopy, Float(k) / 14)
            }
        }
    }

    /// 燈桿之間垂著的燈串。
    private mutating func addStrings(_ poles: [SIMD3<Float>]) {
        for (i, p) in poles.enumerated() {
            beam(SIMD3(p.x, 0.6, p.z), p, 0.026, .wood)
            bulb(p + SIMD3(0, 0.08, 0), 0.06, .string, 0.5)
            guard i + 1 < poles.count else { continue }
            let q = poles[i + 1], count = Int(simd_distance(p, q) / 0.22)
            for k in 1..<count {
                let u = Float(k) / Float(count)
                bulb(p + (q - p) * u - SIMD3(0, 2.2 * u * (1 - u) * 0.8, 0), 0.030, .string, u)
            }
        }
    }

    struct Tent: Sendable { var center: SIMD3<Float>, radius: Float, eave: Float, peak: Float }
    static let tents: [Tent] = [
        Tent(center: SIMD3(-4.0, 0.6, -0.6), radius: 0.66, eave: 0.72, peak: 1.65), Tent(center: SIMD3(-1.8, 0.6, -0.9), radius: 0.80, eave: 0.80, peak: 1.95),
        Tent(center: SIMD3(1.2, 0.6, -0.7), radius: 0.62, eave: 0.70, peak: 1.6), Tent(center: SIMD3(6.4, 0.6, -0.9), radius: 0.74, eave: 0.80, peak: 1.9),
        Tent(center: SIMD3(11.7, 0.6, -1.4), radius: 0.7, eave: 0.75, peak: 1.75),
        // 後排：從全景只露出一點尖頂，俯衝時整片都在腳下。
        Tent(center: SIMD3(9.8, 0.6, -6.6), radius: 0.9, eave: 0.85, peak: 2.1), Tent(center: SIMD3(7.6, 0.6, -8.0), radius: 0.7, eave: 0.7, peak: 1.6),
        Tent(center: SIMD3(5.2, 0.6, -6.9), radius: 1.0, eave: 0.9, peak: 2.3), Tent(center: SIMD3(2.9, 0.6, -8.2), radius: 0.75, eave: 0.75, peak: 1.7),
        Tent(center: SIMD3(0.7, 0.6, -7.0), radius: 0.9, eave: 0.85, peak: 2.0), Tent(center: SIMD3(-1.9, 0.6, -8.4), radius: 0.85, eave: 0.8, peak: 1.9)]

    // MARK: 旋轉木馬與射擊攤

    private mutating func addCarousel() {
        let c = Self.carouselCenter
        for i in 0..<12 {
            let a = 2 * Float.pi * Float(i) / 12, r: Float = i % 2 == 0 ? 1.28 : 0.95
            let lift: Float = i % 3 == 0 ? 0.22 : (i % 3 == 1 ? 0.08 : 0.0)
            let out = SIMD3(cos(a), 0, sin(a)), along = SIMD3(-sin(a), 0, cos(a)), up = SIMD3<Float>(0, 1, 0), p = c + out * r + up * (0.52 + lift)
            beam(c + out * r + up * 0.1, c + out * r + up * 1.72, 0.015, .gold, group: 2)
            beam(p - along * 0.15, p + along * 0.15, 0.080, .horse, group: 2, Float(i))
            beam(p + along * 0.15, p + along * 0.27 + up * 0.20, 0.050, .horse, group: 2, end: 0.034, Float(i))
            beam(p + along * 0.26 + up * 0.20, p + along * 0.37 + up * 0.13, 0.036, .horse, group: 2, end: 0.022, Float(i))
            beam(p + along * 0.11, p + along * 0.24 - up * 0.17, 0.020, .horse, group: 2, Float(i))
            beam(p - along * 0.12, p - along * 0.23 - up * 0.18, 0.022, .horse, group: 2, Float(i))
            beam(p - along * 0.16 + up * 0.03, p - along * 0.27 - up * 0.08, 0.026, .horse, group: 2, end: 0.008, Float(i))
        }
        let ribs = 16
        for i in 0..<ribs {
            let a = 2 * Float.pi * Float(i) / Float(ribs)
            for k in 0..<7 {
                let u = Float(k) / 6.5, r = 1.66 * (1 - u) + 0.12
                bulb(c + SIMD3(cos(a) * r, 1.96 + 0.86 * pow(u, 1.5) + 0.03, sin(a) * r), 0.026, .roof, Float(i) / Float(ribs), u)
            }
        }
        for i in 0..<56 {
            let a = 2 * Float.pi * Float(i) / 56
            bulb(c + SIMD3(cos(a) * 1.74, 1.94, sin(a) * 1.74), 0.032, .roof, Float(i) / 56, 0)
            if i % 2 == 0 { bulb(c + SIMD3(cos(a) * 1.60, 0.10, sin(a) * 1.60), 0.024, .roof, Float(i) / 56, 0.02) }
        }
        bulb(c + SIMD3(0, 3.02, 0), 0.075, .roof, 0, 1)
    }

    private mutating func addGallery() {
        let c = Self.galleryCenter, w: Float = 1.05, h: Float = 1.42
        let count = 40
        for i in 0..<count {
            let u = Float(i) / Float(count) * (2 * w * 2 + 2 * h)
            let p: SIMD3<Float> = u < 2 * w ? SIMD3(-w + u, h, 0) : u < 2 * w + h ? SIMD3(w, h - (u - 2 * w), 0)
                : u < 4 * w + h ? SIMD3(w - (u - 2 * w - h), 0, 0) : SIMD3(-w, u - 4 * w - h, 0)
            bulb(c + p + SIMD3(0, 0.22, 0.62), 0.032, .gallery, Float(i) / Float(count))
        }
        // 三排會亮的靶。
        for row in 0..<3 {
            for k in 0..<7 {
                bulb(c + SIMD3(-0.78 + 0.26 * Float(k), 0.58 + 0.30 * Float(row), 0.50), 0.058, .gallery, Float(row * 7 + k) / 21, 1)
            }
        }
    }

    /// 甩尾那一段的海面：掛滿燈的帆船、水燈與跨過軌道的燈門，只在大場面點亮。
    private mutating func addSea(_ track: CoasterTrack) {
        func sail(_ x: Float, _ z: Float, _ size: Float, _ hue: Float) {
            let p = SIMD3(x, 0.25, z), bow = SIMD3<Float>(-1.3, 0, 0.5) * size, mast = SIMD3<Float>(0, 3.2, 0) * size
            for (a, b, isWarm) in [(bow, mast, false), (mast, -bow, false), (bow, -bow, true)] {
                let count = Int(simd_distance(a, b) / 0.42)
                for k in 0..<count { bulb(p + a + (b - a) * Float(k) / Float(count), 0.062, .sea, hue, isWarm ? 1 : 0, 4.2) }
            }
        }
        sail(9.5, 9.5, 0.9, 0.35)
        sail(13.5, 14.5, 1.2, 0.95)
        sail(8.0, 17.5, 1.0, 0.65)
        sail(19, 7.5, 1.1, 0.5)
        // 漂在水面上的小燈。
        for i in 0..<150 {
            let u = Float(i) * 0.618_034, v = Float(i) * 0.754_878, x = -11 + 25 * (u - u.rounded(.down)), z = 7.5 + 15 * (v - v.rounded(.down))
            bulb(SIMD3(x, 0.10, z), 0.060, .sea, 0.2 + 0.8 * (v * 3 - (v * 3).rounded(.down)), i % 3 == 0 ? 0 : 1, 3.2)
        }
        let m = track.marks
        var s = m.water - 0.9, index = 0
        while s < m.turnEnd + 1.2 {
            let f = track.at(s), side = simd_normalize(simd_cross(f.forward, SIMD3(0, 1, 0)))
            for k in 0..<17 {
                let a = Float.pi * (Float(k) + 0.5) / 17
                bulb(SIMD3(f.position.x, 0.06, f.position.z) + side * cos(a) * 1.25 + SIMD3(0, sin(a) * 1.75, 0), 0.032, .sea, Float(k) / 16, index % 2 == 0 ? 1 : 0, 3.4)
            }
            s += 1.35
            index += 1
        }
    }

    /// 四周海岸線上的遠燈：坐在車上時也看得到地平線在哪裡。
    private mutating func addCoast() {
        for i in 0..<620 {
            let u = Float(i) * 0.618_034, a = 2 * Float.pi * (u - u.rounded(.down)), noise = sin(Float(i) * 12.9898) * 43_758.547, r = noise - noise.rounded(.down)
            let far = 95 + 40 * r, high = 0.25 + 2.6 * r * r * (0.5 + 0.5 * sin(a * 5 + 1))
            bulb(SIMD3(cos(a) * far, high, sin(a) * far), 0.05, .coast, r, a)
        }
    }
}
