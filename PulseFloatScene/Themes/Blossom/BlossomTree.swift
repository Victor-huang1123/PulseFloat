import PulseFloatCore
import simd

/// 決定性的亂數：同一棵樹每次都長得一樣。
struct BlossomRandom {
    private var state: UInt32
    init(_ seed: UInt32) { state = seed &* 747_796_405 &+ 2_891_336_453 }

    mutating func next() -> Float {
        state = state &* 1_664_525 &+ 1_013_904_223
        var v = state
        v ^= v >> 16
        v = v &* 0x45d9_f3b5
        v ^= v >> 15
        return Float(v >> 8) / 16_777_216
    }

    mutating func next(_ low: Float, _ high: Float) -> Float { low + (high - low) * next() }
}

/// 樹的樣子（版面單位：畫面高 1、寬 2.6，y 向下）。只在第一次用到時長一次。
struct BlossomTree: Sendable {
    static let width: Float = 2.6
    static let waterline: Float = 0.80
    /// 風由這裡出發。
    static let trunk = SIMD2<Float>(1.56, 0.56)
    /// 一條垂枝的節數；節點數多 1，GPU 的每條資料再多一格狀態。
    static let segments = 16
    static let stride = segments + 2

    struct Strand: Sendable {
        var root: SIMD2<Float>
        var length: Float
        /// 每一節靜止時與鉛直線的夾角。
        var angles: [Float]
        /// 0 遠、1 中、2 近。
        var layer: Int
        /// 0...1：離樹幹多遠（風與重新開花的順序）。
        var order: Float
        /// 對應頻段 0（左）...1（右）。
        var band: Float
        var seed: Float
    }

    /// 與 MSL 的 `Blossom` 逐位元相同。
    struct Blossom: BitwiseCopyable, Sendable {
        /// 垂枝編號、沿枝的位置 0...1、離枝的偏移 x、y。
        var seat: SIMD4<Float>
        /// 直徑、角度、圖集格、亂數。
        var look: SIMD4<Float>
        /// 前後 −1...1、第二個亂數、0、0。
        var more: SIMD4<Float>
        /// 在巨大櫻花裡的位置 x、y、z 與角度。
        var form = SIMD4<Float>.zero
        /// 在巨大櫻花裡的明暗、花心色、花蕊、大小。
        var tone = SIMD4<Float>.zero
    }

    /// 樹幹與粗枝的頂點：xy 位置、z 橫向 −1...1、w 沿長度；第二組是法線方向、半徑、明暗種子。
    struct Bark: BitwiseCopyable, Sendable {
        var place, shape: SIMD4<Float>
    }

    private(set) var strands: [Strand] = []
    private(set) var blossoms: [Blossom] = []
    /// 遠層垂枝與花的數量（畫在樹幹後面）。
    private(set) var farStrands = 0
    private(set) var farBlossoms = 0
    private(set) var bark: [Bark] = []

    static let shared = BlossomTree()

    private init() {
        var random = BlossomRandom(20)
        let boughs = Self.boughs
        growBark(boughs, &random)
        growStrands(boughs, &random)
        bloom(&random)
        BlossomGiant.assign(to: &blossoms)
    }

    // MARK: - 枝幹

    /// 主幹排在最後，蓋住粗枝的接頭。最後一欄是起點與終點的半徑。
    private static let boughs: [(points: [SIMD2<Float>], from: Float, to: Float)] = [
        ([[1.50, 0.33], [1.40, 0.215], [1.18, 0.165], [0.94, 0.115], [0.70, 0.135], [0.52, 0.12]], 0.026, 0.004),
        ([[1.50, 0.33], [1.56, 0.20], [1.72, 0.135], [1.93, 0.125], [2.12, 0.15], [2.27, 0.14]], 0.024, 0.004),
        ([[1.505, 0.36], [1.485, 0.235], [1.43, 0.150], [1.34, 0.105], [1.24, 0.095]], 0.022, 0.004),
        ([[1.55, 0.53], [1.68, 0.40], [1.86, 0.335], [2.05, 0.255], [2.24, 0.25], [2.42, 0.215]], 0.034, 0.005),
        ([[1.53, 0.54], [1.40, 0.425], [1.18, 0.365], [0.96, 0.275], [0.72, 0.265], [0.46, 0.195], [0.20, 0.215]], 0.040, 0.005),
        ([[1.735, 0.835], [1.665, 0.74], [1.615, 0.655], [1.545, 0.565], [1.515, 0.46], [1.525, 0.38], [1.49, 0.29]], 0.078, 0.022),
    ]

    static func curve(_ points: [SIMD2<Float>], _ t: Float) -> SIMD2<Float> {
        let x = min(0.9999, max(0, t)) * Float(points.count - 1), i = Int(x), f = x - Float(i)
        let b = points[i], c = points[i + 1]
        let a = i > 0 ? points[i - 1] : b * 2 - c
        let d = i + 2 < points.count ? points[i + 2] : c * 2 - b
        let linear = (c - a) * f
        let square = (a * 2 - b * 5 + c * 4 - d) * (f * f)
        let cube = (b * 3 - a - c * 3 + d) * (f * f * f)
        return b + (linear + square + cube) * 0.5
    }

    private mutating func growBark(_ boughs: [(points: [SIMD2<Float>], from: Float, to: Float)], _ random: inout BlossomRandom) {
        for (index, bough) in boughs.enumerated() {
            let isTrunk = index == boughs.count - 1
            // 粗枝上的短枝先畫，接頭才會被粗枝蓋住。
            if !isTrunk && index != 2 {
                for _ in 0..<9 {
                    let t = random.next(0.22, 0.98), from = Self.curve(bough.points, t)
                    let side: Float = from.x < Self.trunk.x ? -1 : 1
                    let reach = random.next(0.05, 0.13), rise = random.next(-0.055, 0.02)
                    let elbow = from + SIMD2(side * reach * 0.45, rise * 0.9)
                    let tip = from + SIMD2(side * reach, rise * 1.5 + random.next(0, 0.02))
                    tube([from, elbow, tip], from: 0.006 * (1.3 - t * 0.6), to: 0.0014, steps: 9, wobble: 0.004, &random)
                }
            }
            tube(bough.points, from: bough.from, to: bough.to, steps: isTrunk ? 54 : 46, wobble: isTrunk ? 0.007 : 0.009, &random, flare: isTrunk)
        }
        // 露出地面的老根。
        tube([SIMD2(1.70, 0.79), SIMD2(1.62, 0.805), SIMD2(1.53, 0.822)], from: 0.026, to: 0.004, steps: 14, wobble: 0.004, &random)
        tube([SIMD2(1.74, 0.79), SIMD2(1.84, 0.80), SIMD2(1.93, 0.822)], from: 0.028, to: 0.004, steps: 14, wobble: 0.004, &random)
    }

    private mutating func tube(_ points: [SIMD2<Float>], from: Float, to: Float, steps: Int, wobble: Float,
                               _ random: inout BlossomRandom, flare: Bool = false) {
        let seed = random.next(0, 40)
        var length: Float = 0
        var previous: (left: Bark, right: Bark)?
        var last = Self.curve(points, 0)
        for step in 0...steps {
            let t = Float(step) / Float(steps)
            // 老樹的枝幹會扭：中線與粗細都帶不規則的起伏。
            let knot = sin(t * 23 + seed) * 0.6 + sin(t * 41 + seed * 2.3) * 0.4
            let ahead = Self.curve(points, min(1, t + 0.02)), behind = Self.curve(points, max(0, t - 0.02))
            let tangent = simd_normalize(ahead - behind + SIMD2(1e-6, 0)), normal = SIMD2(-tangent.y, tangent.x)
            let centre = Self.curve(points, t) + normal * (knot * wobble * min(1, t * 6))
            var radius = from + (to - from) * pow(t, flare ? 0.55 : 0.8)
            radius *= 1 + 0.13 * sin(t * 31 + seed * 1.7) + 0.08 * sin(t * 57 + seed)
            if flare { radius += 0.030 * exp(-t * 14) }
            length += simd_length(centre - last)
            last = centre
            let left = Bark(place: SIMD4(lowHalf: centre - normal * radius, highHalf: SIMD2(-1, length)), shape: SIMD4(lowHalf: normal, highHalf: SIMD2(radius, seed)))
            let right = Bark(place: SIMD4(lowHalf: centre + normal * radius, highHalf: SIMD2(1, length)), shape: SIMD4(lowHalf: normal, highHalf: SIMD2(radius, seed)))
            if let previous { bark += [previous.left, previous.right, left, previous.right, right, left] }
            previous = (left, right)
        }
    }

    // MARK: - 垂枝

    private mutating func growStrands(_ boughs: [(points: [SIMD2<Float>], from: Float, to: Float)], _ random: inout BlossomRandom) {
        for (layer, count) in [62, 58, 34].enumerated() {
            for index in 0..<count {
                var x = 0.17 + 2.27 * (Float(index) + random.next(0.1, 0.9)) / Float(count)
                // 聚成一束一束，中間留出看得到夜色的縫。
                x += 0.050 * sin(x * 15.5 + Float(layer) * 1.3)
                let aside = abs(x - 1.60)
                if layer == 2 && aside < 0.20 { continue }
                let candidates = boughs.dropLast().filter { bough in
                    let first = min(bough.points[0].x, bough.points[bough.points.count - 1].x)
                    let end = max(bough.points[0].x, bough.points[bough.points.count - 1].x)
                    return x > first - 0.12 && x < end + 0.12
                }
                guard !candidates.isEmpty else { continue }
                let bough = candidates[min(candidates.count - 1, Int(random.next() * Float(candidates.count)))]
                let reach = Self.nearest(bough.points, x)
                var tip = 0.585 + 0.10 * sin(x * 5.3 + Float(layer) * 1.9) + 0.07 * sin(x * 12.7 + Float(layer)) + random.next(-0.14, 0.10)
                tip += layer == 2 ? 0.06 : 0
                // 樹幹前面的枝條短，老幹才看得見。
                if layer > 0 { tip = min(tip, 0.36 + max(0, aside - 0.05) * 1.6) }
                let length = max(0.13, min(layer == 2 ? 0.86 : 0.745, tip) - reach.y + 0.05)
                addStrand(root: reach, length: length, layer: layer, lift: random.next(1.3, 2.4), &random)
            }
        }
        // 樹冠頂端：先往上、再垂下來的短枝，把輪廓長成一頂圓冠。
        for index in 0..<46 {
            let bough = boughs[[0, 1, 2, 0, 1, 4, 3, 2][index % 8]]
            let root = Self.curve(bough.points, random.next(0.25, 1))
            addStrand(root: root, length: random.next(0.10, 0.20), layer: index % 3 == 0 ? 0 : 1, lift: random.next(2.1, 2.9), &random)
        }
        strands.sort { ($0.layer, $0.seed) < ($1.layer, $1.seed) }
        farStrands = strands.count { $0.layer == 0 }
    }

    private static func nearest(_ points: [SIMD2<Float>], _ x: Float) -> SIMD2<Float> {
        var best = points[0], step = 0
        while step <= 60 {
            let p = curve(points, Float(step) / 60)
            if abs(p.x - x) < abs(best.x - x) { best = p }
            step += 1
        }
        return best
    }

    private mutating func addStrand(root: SIMD2<Float>, length: Float, layer: Int, lift: Float, _ random: inout BlossomRandom) {
        let side: Float = root.x < 1.5 ? -1 : 1, phase = random.next(0, 6.28), bend = random.next(0.05, 0.16)
        var angles: [Float] = [], x = root.x
        let part = length / Float(Self.segments)
        for i in 0..<Self.segments {
            let s = (Float(i) + 0.5) / Float(Self.segments)
            // 先向外拱，重量再把它拉直；每一條留一點自己的彎。
            let angle = side * lift * exp(-s * length / 0.052) + bend * sin(phase + s * 5.2) + side * 0.05
            angles.append(angle)
            x += sin(angle) * part * (s < 0.5 ? 1 : 0.5)
        }
        let order = min(1, abs(root.x - Self.trunk.x) / 1.35)
        strands.append(Strand(root: root, length: length, angles: angles, layer: layer, order: order,
                              band: min(1, max(0, (x - 0.12) / 2.36)), seed: random.next()))
    }

    // MARK: - 花

    private mutating func bloom(_ random: inout BlossomRandom) {
        for (index, strand) in strands.enumerated() {
            if index == farStrands { farBlossoms = blossoms.count }
            var made: [Blossom] = []
            let scale: Float = [0.84, 1.0, 1.22][strand.layer]
            let count = Int(strand.length * [92, 104, 116][strand.layer]) + 6
            let clump = random.next(0, 6.28)
            for i in 0..<count {
                var t = pow((Float(i) + random.next()) / Float(count), 0.80)
                t += 0.011 / strand.length * sin(t * strand.length * 62 + clump)
                t = min(1, max(0.015, t))
                let across = random.next(-1, 1), depth = random.next(-1, 1)
                // 花束的粗細：往下漸粗，末端收尖。
                let girth = (0.007 + 0.013 * t) * scale * (1 - 0.8 * Self.smooth(0.72, 1, t))
                let kind = random.next()
                let sprite: Float, size: Float
                if kind < 0.34 && t < 0.86 { sprite = 8 + Float(Int(random.next() * 4.999)); size = random.next(0.034, 0.052) }
                else if kind < 0.90 || depth < 0 { sprite = Float(Int(random.next() * 5.999)); size = random.next(0.021, 0.032) }
                else if kind < 0.965 { sprite = 6 + Float(Int(random.next() * 1.999)); size = random.next(0.014, 0.020) }
                else { sprite = 13; size = random.next(0.022, 0.030) }
                let taper = 1 - 0.38 * Self.smooth(0.70, 1, t)
                made.append(Blossom(
                    seat: SIMD4(Float(index), t, across * girth, random.next(-0.010, 0.010)),
                    look: SIMD4(size * scale * taper, random.next(0, 6.28), sprite, random.next()),
                    more: SIMD4(depth, random.next(), across, 0)))
            }
            made.sort { $0.more.x < $1.more.x }
            blossoms += made
        }
    }

    /// 小鼓照亮的第 index 簇花：哪一條垂枝、沿枝的位置。
    func flash(_ seed: Float, _ index: Int) -> (strand: Int, along: Float) {
        let a = seed * 7.13 + Float(index) * 0.379, b = seed * 3.71 + Float(index) * 0.618
        let near = strands.count - farStrands
        return (farStrands + min(near - 1, Int((a - a.rounded(.down)) * Float(near))), 0.3 + 0.6 * (b - b.rounded(.down)))
    }

    static func smooth(_ low: Float, _ high: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - low) / (high - low)))
        return t * t * (3 - 2 * t)
    }
}
