import Foundation
import simd

/// 與 MSL 的 `KoiMark` 逐位元相同：水滴、龍頭、龍爪、光。
struct KoiMark: BitwiseCopyable {
    enum Kind: Float { case droplet = 0, head, leftClaw, rightClaw, light }
    var place, shape, tone: SIMD4<Float>

    init(at position: SIMD2<Float>, facing direction: SIMD2<Float>, size: SIMD2<Float>, kind: Kind, alpha: Float, tone: SIMD3<Float>) {
        place = SIMD4(position.x, position.y, direction.x, direction.y)
        shape = SIMD4(size.x, size.y, kind.rawValue, alpha)
        self.tone = SIMD4(tone, 0)
    }
}

/// 鯉躍龍門：爆點時黃金由水面躍出，化成光的龍，沿著橫貫全池的 8 字游一圈，再從龍門潛回水裡。
/// 整條龍只由「頭在路徑上走了多遠」決定；路徑起點之前與終點之後都在水面下，所以是從水裡抽出來、再收回去的。
struct KoiDragon {
    static let bodyPoints = 74, strandPoints = 26, strands = 12
    /// 魚身躍起、龍頭出水、龍尾入水的時刻（秒）。
    static let emerge: Float = 0.13, end: Float = 2.18
    static let headLength: Float = 36

    private(set) var isFlying = false
    private(set) var body = [SIMD4<Float>](repeating: .zero, count: bodyPoints)
    private(set) var strandsBuffer = [SIMD4<Float>](repeating: .zero, count: strands * strandPoints)
    /// 目前的頭：位置、方向，以及離開水面的程度 0...1。
    private(set) var head = SIMD2<Float>.zero
    private(set) var facing = SIMD2<Float>(1, 0)
    private(set) var presence: Float = 0
    /// 龍頭重新入水的進度：黃金從這裡游出來。
    private(set) var returned: Float = 1
    private(set) var origin = SIMD2<Float>.zero
    private var goal = SIMD2<Float>.zero
    /// 路徑的取樣點：xy 與累計長度。
    private var path = [SIMD3<Float>](repeating: .zero, count: 193)
    private var total: Float = 1
    private var length: Float = 200

    var speed: Float { isFlying ? 95 : 0 }

    mutating func launch(from start: SIMD2<Float>, heading: SIMD2<Float>, gate: SIMD2<Float>, world: SIMD2<Float>) {
        isFlying = true
        origin = start
        goal = gate
        let middle = world * SIMD2(0.5, 0.505), reach = SIMD2(min(world.x * 0.375, 230), Float(41))
        let flip = SIMD2<Float>(heading.x < 0 ? -1 : 1, heading.y < 0 ? -1 : 1)
        var index = 0, walked: Float = 0
        while index < path.count {
            let u = Float(index) / Float(path.count - 1), a = u * 2 * .pi
            let leaving = 1 - KoiFishState.smooth(0, 0.34, u), arriving = KoiFishState.smooth(0.66, 1, u)
            var p = middle + SIMD2(sin(a), sin(2 * a)) * reach * flip + (start - middle) * leaving + (gate - middle) * arriving
            // 貼著岸邊時柔和地壓回來，鬚鬃才不會碰到視窗邊緣。
            p.y = middle.y + 47 * tanh((p.y - middle.y) / 47)
            if index > 0 { walked += simd_length(p - SIMD2(path[index - 1].x, path[index - 1].y)) }
            path[index] = SIMD3(p, walked)
            index += 1
        }
        total = max(1, walked)
        length = min(236, total * 0.42)
    }

    mutating func cancel() {
        isFlying = false
        presence = 0
        returned = 1
    }

    /// 視窗比例改變時跟著池子等比例移動。
    mutating func resize(ratio: Float) {
        guard isFlying else { return }
        var index = 0
        while index < path.count {
            path[index].x *= ratio
            index += 1
        }
        origin.x *= ratio
        goal.x *= ratio
    }

    /// 路徑上某個距離的位置與方向；離開兩端時停在端點。
    private static func sample(_ path: [SIMD3<Float>], _ distance: Float) -> (SIMD2<Float>, SIMD2<Float>) {
        var low = 0, high = path.count - 1
        while high - low > 1 {
            let mid = (low + high) / 2
            if path[mid].z <= distance { low = mid } else { high = mid }
        }
        let a = path[low], b = path[high], span = max(1e-3, b.z - a.z), t = min(1, max(0, (distance - a.z) / span))
        let delta = SIMD2(b.x - a.x, b.y - a.y), size = simd_length(delta)
        return (SIMD2(a.x, a.y) + delta * t, size > 1e-4 ? delta / size : SIMD2(1, 0))
    }

    /// 依爆點經過的秒數擺好整條龍。
    mutating func pose(age: Float) {
        guard isFlying else { return }
        guard age < Self.end else {
            cancel()
            return
        }
        // 出水時最快，掠過全池時稍微舒展，再加速潛下去。
        let x = min(1, max(0, (age - Self.emerge) / (Self.end - Self.emerge)))
        let travel = (total + length) * (x + 0.055 * sin(2 * .pi * x))
        presence = KoiFishState.smooth(0, 0.10, age - Self.emerge)
        returned = KoiFishState.smooth(total - 4, total + 70, travel)
        let sway = age * 7.5, path = path, total = total
        func spot(_ back: Float) -> (SIMD2<Float>, SIMD2<Float>, Float) {
            let d = travel - back, (p, along) = Self.sample(path, d)
            let above = KoiFishState.smooth(0, 16, d) * (1 - KoiFishState.smooth(total - 16, total, d))
            let side = SIMD2(-along.y, along.x), wave = sin(back * 0.050 - sway)
            return (p + side * wave * (1.5 + min(1, back / 90) * 5.5) * above, along, above)
        }
        let front = spot(0)
        head = front.0
        facing = simd_normalize(front.0 - spot(7).0 + front.1 * 0.5)
        var index = 0
        while index < Self.bodyPoints {
            let u = Float(index) / Float(Self.bodyPoints - 1), back = -5 + u * (length + 5)
            let (p, _, above) = spot(back)
            let girth = (5.4 + 3.4 * KoiFishState.smooth(0, 0.30, u)) * (1 - 0.94 * KoiFishState.smooth(0.34, 1, u))
            body[index] = SIMD4(p.x, p.y, girth * (0.4 + 0.6 * above), above)
            index += 1
        }
        index = 0
        while index < Self.strands {
            strand(index, travel: travel, age: age, spot: spot)
            index += 1
        }
    }

    /// 前兩條是長鬚，接著六條鬃毛，最後四條是尾巴的焰。
    private mutating func strand(_ index: Int, travel: Float, age: Float, spot: (Float) -> (SIMD2<Float>, SIMD2<Float>, Float)) {
        let side: Float = index % 2 == 0 ? -1 : 1, row = Float(index / 2)
        let isWhisker = index < 2, isTail = index >= 8
        let reach: Float = isWhisker ? 92 : isTail ? 40 - 9 * (row - 4) : 48 - 9 * (row - 1)
        let across = SIMD2(-facing.y, facing.x)
        let root: SIMD2<Float> = isWhisker ? head + facing * Self.headLength * 0.80 + across * side * 5.6
            : head - facing * (2 + 3 * (row - 1)) + across * side * (3.5 + 1.6 * (row - 1))
        var i = 0
        while i < Self.strandPoints {
            let u = Float(i) / Float(Self.strandPoints - 1)
            let back = isTail ? length - 8 + u * reach : u * reach - (isWhisker ? 18 : 0)
            let (p, along, above) = spot(max(0, back))
            let n = SIMD2(-along.y, along.x)
            let flow = sin(u * (isWhisker ? 6.5 : 5.2) - age * (isWhisker ? 9 : 11) + Float(index) * 1.7)
            let spread: Float = isWhisker ? 9 + 20 * KoiFishState.smooth(0, 0.75, u) : isTail ? (3 + 10 * row - 40) * u + 4 * u : 6 + (9 + 3 * row) * u
            var q = p + n * side * spread + n * flow * (isWhisker ? 7 : 3.5) * u
            if !isTail {
                // 由頭上長出來，再慢慢順到身體兩側。
                let hold = 1 - KoiFishState.smooth(0, 0.42, u)
                q = q * (1 - hold) + (root + across * side * u * 22 - facing * u * reach * 0.8) * hold
            }
            let width: Float = isWhisker ? 1.15 * (1 - 0.95 * u) : (isTail ? 2.4 : 2.0) * (1 - 0.97 * u)
            strandsBuffer[index * Self.strandPoints + i] = SIMD4(q.x, q.y, width, above * (1 - 0.55 * u))
            i += 1
        }
    }

    /// 頭與四隻爪；爪先畫（在身體下面）。
    func claws(tone: SIMD3<Float>, alpha: Float, into marks: inout [KoiMark]) {
        var pair = 0
        while pair < 2 {
            let at = pair == 0 ? Self.bodyPoints * 24 / 100 : Self.bodyPoints * 56 / 100
            let p = body[at], q = body[at + 1], along = SIMD2(p.x - q.x, p.y - q.y), size = simd_length(along)
            // 還在水裡時也佔位，呼叫端才能用固定的順序畫。
            let d = size > 1e-3 ? along / size : SIMD2(1, 0), n = SIMD2(-d.y, d.x), reach: Float = pair == 0 ? 11.5 : 10
            marks.append(KoiMark(at: SIMD2(p.x, p.y) - n * (p.z + reach * 0.52), facing: d, size: SIMD2(repeating: reach), kind: .leftClaw, alpha: p.w * alpha, tone: tone))
            marks.append(KoiMark(at: SIMD2(p.x, p.y) + n * (p.z + reach * 0.52), facing: d, size: SIMD2(repeating: reach), kind: .rightClaw, alpha: p.w * alpha, tone: tone))
            pair += 1
        }
    }

    func headMark(tone: SIMD3<Float>, alpha: Float) -> KoiMark {
        KoiMark(at: head + facing * Self.headLength * 0.30, facing: facing, size: SIMD2(Self.headLength, Self.headLength * 0.72), kind: .head,
                alpha: alpha * presence * (1 - returned), tone: tone)
    }
}
