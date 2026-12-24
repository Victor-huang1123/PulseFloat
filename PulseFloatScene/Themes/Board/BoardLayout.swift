import Foundation
import simd

/// 脈動晶片的佈局：晶片四邊的接腳、蓋板上的蝕刻線、64 條頻段走線、裝飾走線與小零件。固定種子，每次都一樣。
struct BoardLayout {
    /// 平面上的一段線，與 MSL 的 Wire 相同。ends：兩端；info：起點與終點離核心的弧長、半寬、頻段（負的是裝飾線的種子）。
    struct Wire: BitwiseCopyable {
        var ends, info: SIMD4<Float>
        init(_ a: SIMD2<Float>, _ b: SIMD2<Float>, arc: (Float, Float), half: Float, code: Float) {
            ends = SIMD4(a.x, a.y, b.x, b.y)
            info = SIMD4(arc.0, arc.1, half, code)
        }
    }
    /// 平貼在平面上的焊墊、導通孔與圓點，與 MSL 的 Decal 相同。
    /// place：中心與半長半寬；look：角度、圓角、孔的半徑；light：弧長、頻段（沒有是 -1）、種子。
    struct Decal: BitwiseCopyable {
        var place, look, light: SIMD4<Float>
        init(_ p: SIMD2<Float>, half: SIMD2<Float>, turn: Float = 0, round: Float, hole: Float = 0, arc: Float, code: Float = -1, seed: Float = 0) {
            place = SIMD4(p.x, p.y, half.x, half.y)
            look = SIMD4(turn, round, hole, 0)
            light = SIMD4(arc, code, seed, 0)
        }
    }
    /// 有倒角的方塊，與 MSL 的 Solid 相同。place：中心、角度、跟著哪一層動；shape：半長、半寬、底高、頂高；look：圓角、倒角、種類、種子（區塊是頻段）。
    struct Solid: BitwiseCopyable {
        var place, shape, look: SIMD4<Float>
        init(_ p: SIMD2<Float>, turn: Float, layer: Layer = .board, half: SIMD2<Float>, low: Float, high: Float, round: Float, bevel: Float, part: Part, seed: Float = 0) {
            place = SIMD4(p.x, p.y, turn, layer.rawValue)
            shape = SIMD4(half.x, half.y, low, high)
            look = SIMD4(round, bevel, part.rawValue, seed)
        }
    }
    /// 一根接腳，與 MSL 的 Pin 相同。at：貼著晶片側面的位置與朝外的方向；info：頻段（沒有是 -1）、弧長。
    struct Pin: BitwiseCopyable {
        var at, info: SIMD4<Float>
        init(_ p: SIMD2<Float>, out: SIMD2<Float>, code: Float, arc: Float) {
            at = SIMD4(p.x, p.y, out.x, out.y)
            info = SIMD4(code, arc, 0, 0)
        }
    }

    enum Part: Float { case lid = 0, base = 1, die = 2, block = 3, resin = 4, ceramic = 5, metal = 6, seam = 7 }
    /// 方塊跟著哪一層動。
    enum Layer: Float { case board = 0, base = 1, die = 2, lid = 3 }

    static let bandCount = 64, pinsPerSide = 18
    /// 晶片的半邊長、接腳間距、接腳伸出多長。
    static let half: Float = 49, pitch: Float = 5, lead: Float = 12.6
    /// 蓋板內圈（核心外框）與外圈的半徑。
    static let inner: Float = 18.2, outer: Float = 46

    private(set) var traces: [Wire] = []
    private(set) var pads: [Decal] = []
    private(set) var parts: [Solid] = []
    private(set) var pins: [Pin] = []
    private(set) var etching: [Wire] = []
    private(set) var dots: [Decal] = []
    /// 每個頻段：光從哪個弧長開始、全滿時走到哪裡。
    private(set) var spans = [SIMD2<Float>](repeating: .zero, count: bandCount)
    /// 小鼓的星芒落腳的地方：導通孔與接腳尖端。
    private(set) var spots: [SIMD3<Float>] = []

    private var random = BoardRandom(seed: 0x51_7E_C0_DE)
    private var map = BoardMap()

    init() {
        placeParts()
        routeBands()
        etch()
        decorate()
    }

    // MARK: 頻段走線

    /// 四個邊：0 左後、1 右後、2 左前、3 右前。朝外的方向與由左右角往上下角的方向。
    static func side(_ index: Int) -> (normal: SIMD2<Float>, tangent: SIMD2<Float>) {
        let x: Float = index % 2 == 0 ? -1 : 1, y: Float = index < 2 ? 1 : -1, r = Float(0.5).squareRoot()
        return (SIMD2(x, y) * r, SIMD2(-x, y) * r)
    }

    /// 第 side 邊、由左右角算起第 index 根接腳的頻段：由左到右剛好是低到高，後排是偶數、前排是奇數。頭尾兩根是接地，沒有頻段。
    static func band(side: Int, pin index: Int) -> Int? {
        guard index >= 1, index <= 16 else { return nil }
        let front = side < 2 ? 0 : 1
        return side % 2 == 0 ? 2 * (index - 1) + front : 62 - 2 * (index - 1) + front
    }

    /// 每一邊的 16 條線分成幾束，束與束之間留空；四邊的分法、轉彎的地方都不同，才不會左右對稱。
    private static let bundles: [(breaks: Set<Int>, turn: Float, step: Float)] = [
        ([4, 9, 13], 146, 5.6), ([3, 8, 12], 138, 5.2), ([5, 9], 146, 5.8), ([4, 9], 150, 5.9)
    ]

    private mutating func routeBands() {
        let camera = BoardCamera()
        for side in 0..<4 {
            let (n, t) = Self.side(side), x: Float = n.x < 0 ? -1 : 1, isBack = side < 2, bundle = Self.bundles[side]
            var gap: Float = 0
            for index in 0..<Self.pinsPerSide {
                let offset = (Float(index) - 8.5) * Self.pitch, foot = n * Self.half + t * offset
                let start = Self.etchLength(index) + 3, m = Float(index - 1)
                let band = Self.band(side: side, pin: index)
                pins.append(Pin(foot, out: n, code: Float(band ?? -1), arc: start))
                let tip = foot + n * (Self.lead - 2.2)
                pads.append(Decal(tip, half: SIMD2(3.4, 1.95), turn: atan2(n.y, n.x), round: 0.5, arc: start + Self.lead, code: Float(band ?? -1)))
                spots.append(Self.raised(foot + n * (Self.lead - 0.6), 1.2))
                guard let band else { continue }
                if bundle.breaks.contains(index - 1) { gap += 1 }
                // 直直離開接腳，轉 45 度成一束往左右走，再轉 45 度散開到板子邊緣。
                let p0 = foot + n * (Self.lead - 2), p1 = foot + n * (isBack ? 15 + 0.5 * m + 4 * gap : 14.5 + 0.15 * m + 3 * gap)
                let p2 = SIMD2(x * (bundle.turn - bundle.step * m - 5.5 * gap), p1.y)
                var path = [p0, p1, p2], arc = start + Self.lead - 2, length: Float = 0
                // 往外走到畫面快要淡完的地方；一長一短，終點是一個個導通孔。
                let step = n * 2, limit: Float = 0.80
                var end = p2
                while BoardCamera.reach(camera.ndc(Self.raised(end, 0))) < limit, length < 260 { end += step; length += 2 }
                end -= n * min(length * 0.5, index % 2 == 0 ? random.next(8, 15) : random.next(0, 5))
                path.append(end)
                let full = zip(path, path.dropFirst()).reduce(arc) { $0 + simd_distance($1.0, $1.1) }
                spans[band] = SIMD2(start + Self.lead - 2, full)
                for (a, b) in zip(path, path.dropFirst()) where simd_distance(a, b) > 0.01 {
                    let next = arc + simd_distance(a, b)
                    traces.append(Wire(a, b, arc: (arc, next), half: 0.68, code: Float(band)))
                    map.mark(a, b, radius: 2.6)
                    arc = next
                }
                via(end, arc: arc, band: band, size: 2.0)
            }
        }
    }

    private mutating func via(_ p: SIMD2<Float>, arc: Float, band: Int?, size: Float = 1.75) {
        pads.append(Decal(p, half: SIMD2(size, size), round: size, hole: size * 0.48, arc: arc, code: Float(band ?? -1)))
        spots.append(Self.raised(p, 0.2))
    }

    private static func raised(_ p: SIMD2<Float>, _ z: Float) -> SIMD3<Float> { SIMD3(p.x, p.y, z) }

    // MARK: 蓋板上的蝕刻線

    /// 核心外框到蓋板邊緣的一條線有多長（由核心中央算起的弧長）。
    static func etchLength(_ index: Int) -> Float {
        let shift = abs(Float(index) - 8.5) * (pitch - innerPitch)
        return outer + shift * (Float(2).squareRoot() - 1)
    }
    private static let innerPitch: Float = 2.1

    /// 導線架：由核心外框一根根扇形展開到每一根接腳；四個邊完全相同，轉 90 度看起來一樣。
    private mutating func etch() {
        // 每個間隙裡的短線與圓點先決定好，四邊共用。
        var gaps: [(at: Float, from: Float, to: Float, dotted: Bool)] = []
        for index in 0..<Self.pinsPerSide - 1 {
            let q = Float(index) - 8, d = abs(q) + 0.5, first = Self.bend(d) + d * (Self.pitch - Self.innerPitch) + 1.5
            guard first < 39 else { continue }
            let from = random.next(first, min(first + 5, 40)), to = random.next(from + 2, 44)
            gaps.append((q * Self.pitch, from, to, random.next() < 0.45))
        }
        for side in 0..<4 {
            let (n, t) = Self.side(side)
            for index in 0..<Self.pinsPerSide {
                let c = Float(index) - 8.5, near = c * Self.innerPitch, far = c * Self.pitch, bend = Self.bend(abs(c))
                let path = [n * Self.inner + t * near, n * bend + t * near, n * (bend + abs(far - near)) + t * far, n * Self.outer + t * far]
                var arc = Self.inner
                let band = Float(Self.band(side: side, pin: index) ?? -1)
                for (a, b) in zip(path, path.dropFirst()) {
                    let next = arc + simd_distance(a, b)
                    etching.append(Wire(a, b, arc: (arc, next), half: 0.30, code: band))
                    arc = next
                }
                dot(n * Self.outer + t * far, 0.85, arc: arc, code: band)
            }
            // 四邊都往同一個方向繞，轉 90 度才對得上。
            let around = SIMD2(-n.y, n.x)
            for (index, gap) in gaps.enumerated() {
                let a = n * gap.from + around * gap.at, b = n * gap.to + around * gap.at, seed = Float(index) / 17
                if gap.dotted {
                    dot(a, 0.62, arc: gap.from, seed: seed)
                } else if gap.to - gap.from > 3 {
                    etching.append(Wire(a, b, arc: (gap.from, gap.to), half: 0.24, code: -1 - seed))
                    dot(a, 0.6, arc: gap.from, seed: seed)
                }
                dot(b, 0.72, arc: gap.to, seed: seed + 0.5)
            }
        }
    }

    private mutating func dot(_ p: SIMD2<Float>, _ radius: Float, arc: Float, code: Float = -1, seed: Float = 0) {
        dots.append(Decal(p, half: SIMD2(radius, radius), round: radius, arc: arc, code: code, seed: seed))
    }

    /// 離中央 d 格的線在哪裡開始斜著展開：外側的先轉。
    private static func bend(_ d: Float) -> Float { inner + 0.8 + (8.5 - d) * 1.15 }

    // MARK: 小零件

    private mutating func placeParts() {
        // 兩側走廊、前後的楔形空地：都順著晶片的 45 度擺。
        capacitor(at: SIMD2(-97, 5.5), angle: 1); capacitor(at: SIMD2(-104, -1.5), angle: 1)
        chip(at: SIMD2(-128, 0), half: SIMD2(8.5, 8.5), height: 3.4, legs: 4)
        resistor(at: SIMD2(-148, 6), angle: 3); resistor(at: SIMD2(-155, -1), angle: 3); resistor(at: SIMD2(-162, -8), angle: 3)
        capacitor(at: SIMD2(98, -5), angle: 3); capacitor(at: SIMD2(105, 2), angle: 3)
        coil(at: SIMD2(131, 0), half: 10, height: 8.5)
        can(at: SIMD2(163, 1), half: SIMD2(11, 4.6), height: 5)
        coil(at: SIMD2(4, 116), half: 11, height: 10)
        capacitor(at: SIMD2(-22, 122), angle: 1); capacitor(at: SIMD2(-29, 129), angle: 1)
        chip(at: SIMD2(34, 132), half: SIMD2(9, 9), height: 3.4, legs: 4)
        capacitor(at: SIMD2(-8, -88), angle: 1); capacitor(at: SIMD2(8, -88), angle: 3)
    }

    /// angle 是 45 度的幾倍。
    private mutating func terminals(at p: SIMD2<Float>, angle: Int, length: Float, width: Float, height: Float, body: Part) {
        let turn = Float(angle) * .pi / 4, axis = SIMD2(cos(turn), sin(turn)), cap = length * 0.27
        for end: Float in [-1, 1] {
            let q = p + axis * end * (length - cap)
            parts.append(Solid(q, turn: turn, half: SIMD2(cap, width), low: 0.2, high: height, round: 0.7, bevel: 0.5, part: .metal))
            pads.append(Decal(q + axis * end * 0.9, half: SIMD2(cap + 1.1, width + 0.7), turn: turn, round: 0.6, arc: 200))
        }
        parts.append(Solid(p, turn: turn, half: SIMD2(length - 2 * cap + 0.2, width * 0.94), low: 0.2, high: height * 0.95, round: 0.3, bevel: 0.3, part: body))
        map.mark(p - axis * length, p + axis * length, radius: width + 3.4)
    }
    private mutating func capacitor(at p: SIMD2<Float>, angle: Int) { terminals(at: p, angle: angle, length: 4.4, width: 2.3, height: 3.6, body: .ceramic) }
    private mutating func resistor(at p: SIMD2<Float>, angle: Int) { terminals(at: p, angle: angle, length: 4.8, width: 2.5, height: 1.9, body: .resin) }

    private mutating func coil(at p: SIMD2<Float>, half: Float, height: Float) {
        let turn = Float.pi / 4
        parts.append(Solid(p, turn: turn, half: SIMD2(half, half), low: 0.4, high: height, round: 2.6, bevel: 1.2, part: .resin))
        for side in [0, 3] {
            let n = Self.side(side).normal
            pads.append(Decal(p + n * half, half: SIMD2(2.4, half * 0.62), turn: atan2(n.y, n.x), round: 0.6, arc: 200))
        }
        map.mark(p, p, radius: half * 1.45 + 2)
    }

    /// 石英振盪器：圓角的金屬外殼。
    private mutating func can(at p: SIMD2<Float>, half: SIMD2<Float>, height: Float) {
        parts.append(Solid(p, turn: .pi / 4, half: half, low: 0.4, high: height, round: 4.5, bevel: 0.9, part: .metal))
        parts.append(Solid(p, turn: .pi / 4, half: half + 0.9, low: 0.2, high: 0.9, round: 5.2, bevel: 0.3, part: .metal))
        map.mark(p, p, radius: half.x + 4)
    }

    private mutating func chip(at p: SIMD2<Float>, half: SIMD2<Float>, height: Float, legs: Int) {
        let turn = Float.pi / 4
        parts.append(Solid(p, turn: turn, half: half, low: 0.7, high: height, round: 0.8, bevel: 0.6, part: .resin))
        for side in 0..<4 {
            let (n, t) = Self.side(side)
            for leg in 0..<legs {
                let q = p + n * (half.x + 1.2) + t * (Float(leg) - Float(legs - 1) / 2) * 3.7
                parts.append(Solid(q, turn: atan2(n.y, n.x), half: SIMD2(1.5, 0.85), low: 0.2, high: 0.95, round: 0.3, bevel: 0.25, part: .metal))
            }
        }
        map.mark(p, p, radius: half.x * 1.42 + 3)
    }

    // MARK: 裝飾走線

    /// 沒有接到晶片的走線：順著附近的方向成束地走，不碰到任何東西；兩端是導通孔。
    private mutating func decorate() {
        for _ in 0..<900 where traces.count < 520 {
            let start = SIMD2(random.next(-205, 205), random.next(-104, 158))
            guard abs(start.x) + abs(start.y) > 92, map.isFree(start, start) else { continue }
            let trend = atan2(start.y < 0 ? Float(-1) : 1, start.x < 0 ? Float(-1) : 1)
            let flat: Float = start.x < 0 ? .pi : 0
            var heading = random.next() < 0.6 ? trend : flat, path = [start]
            for _ in 0..<3 {
                let step = SIMD2(cos(heading), sin(heading)), last = path[path.count - 1]
                var length = random.next(9, 38)
                while length > 5, !map.isFree(last + step * 2.5, last + step * length) { length -= 3 }
                guard length > 5 else { break }
                path.append(last + step * length)
                heading = abs(heading - trend) < 0.1 ? flat : trend
            }
            let total = zip(path, path.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) }
            guard path.count > 1, total > 16 else { continue }
            let seed = -1 - 0.98 * random.next()
            var arc = 80 + simd_length(start) * 0.4
            for (a, b) in zip(path, path.dropFirst()) {
                let next = arc + simd_distance(a, b)
                traces.append(Wire(a, b, arc: (arc, next), half: 0.55, code: seed))
                map.mark(a, b, radius: 2.3)
                arc = next
            }
            for end in [path[0], path[path.count - 1]] { via(end, arc: arc, band: nil, size: 1.45) }
        }
    }
}

/// 固定種子的亂數 0..<1。
struct BoardRandom {
    private var state: UInt64

    init(seed: UInt64) { state = seed | 1 }

    mutating func next() -> Float {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return Float(state >> 40) / Float(1 << 24)
    }

    mutating func next(_ a: Float, _ b: Float) -> Float { a + (b - a) * next() }
}

/// 板子上哪些地方已經有東西：1.5 單位一格。
struct BoardMap {
    private static let cell: Float = 1.5, origin = SIMD2<Float>(-240, -135), columns = 320, rows = 220
    private var taken = [Bool](repeating: false, count: columns * rows)

    private static func index(_ p: SIMD2<Float>) -> (Int, Int) {
        let q = (p - origin) / cell
        return (Int(q.x.rounded(.down)), Int(q.y.rounded(.down)))
    }

    /// 沿著 a 到 b、寬 radius 的範圍標成佔用。
    mutating func mark(_ a: SIMD2<Float>, _ b: SIMD2<Float>, radius: Float) {
        let steps = max(1, Int(simd_distance(a, b) / 1.2)), reach = Int((radius / Self.cell).rounded(.up))
        var i = 0
        while i <= steps {
            let p = a + (b - a) * (Float(i) / Float(steps)), (cx, cy) = Self.index(p)
            var y = max(0, cy - reach)
            while y <= min(Self.rows - 1, cy + reach) {
                var x = max(0, cx - reach)
                while x <= min(Self.columns - 1, cx + reach) {
                    let centre = Self.origin + SIMD2(Float(x) + 0.5, Float(y) + 0.5) * Self.cell
                    if simd_distance(centre, p) <= radius { taken[y * Self.columns + x] = true }
                    x += 1
                }
                y += 1
            }
            i += 1
        }
    }

    /// a 到 b 都在地圖裡而且沒有碰到東西。
    func isFree(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Bool {
        let steps = max(1, Int(simd_distance(a, b) / 1.2))
        var i = 0
        while i <= steps {
            let (x, y) = Self.index(a + (b - a) * (Float(i) / Float(steps)))
            guard x >= 0, x < Self.columns, y >= 0, y < Self.rows, !taken[y * Self.columns + x] else { return false }
            i += 1
        }
        return true
    }
}
