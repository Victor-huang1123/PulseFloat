import simd

/// 與 MSL 的 `DragonStation` 逐位元相同。
struct DragonStation: BitwiseCopyable {
    var place, up, along: SIMD4<Float>
    init() { (place, up, along) = (.zero, .zero, .zero) }
}

/// 龍的中心線：一條經過控制點的軌道，身體是上面的一段；背的方向沿著軌道平行移動，不會自己扭轉。
struct DragonSpine {
    static let count = 97
    private static let steps = 12

    private(set) var stations = [DragonStation](repeating: DragonStation(), count: DragonSpine.count)
    /// 每個控制點在軌道上的長度。
    private(set) var marks: [Float] = []
    private var points: [SIMD3<Float>] = []
    private var lengths: [Float] = []
    private let radii: [Float]
    private let scales: [Float]

    init() {
        var radii: [Float] = [], scales: [Float] = [], sum: Float = 0
        for i in 0..<Self.count {
            let s = Float(i) / Float(Self.count - 1), r = Self.radius(s)
            radii.append(r)
            scales.append(sum)
            sum += 6.4 / Float(Self.count - 1) / max(r, 0.04)
        }
        self.radii = radii
        self.scales = scales
        points.reserveCapacity(640)
        lengths.reserveCapacity(640)
        marks.reserveCapacity(48)
    }

    static func radius(_ s: Float) -> Float {
        let grown = simd_smoothstep(0, 0.52, s), neck = simd_smoothstep(0.62, 0.95, s)
        return 0.012 + 0.146 * grown - 0.036 * neck
    }

    var length: Float { lengths.last ?? 0 }

    /// 重新取樣整條軌道（Catmull-Rom）。lead 是第一點之前的假想點，決定尾端的彎度。
    mutating func lay(_ controls: [SIMD3<Float>], lead: SIMD3<Float>) {
        points.removeAll(keepingCapacity: true)
        lengths.removeAll(keepingCapacity: true)
        marks.removeAll(keepingCapacity: true)
        guard controls.count > 1 else { return }
        var i = 0, sum: Float = 0
        while i < controls.count - 1 {
            let b = controls[i], c = controls[i + 1]
            let a = i > 0 ? controls[i - 1] : lead, d = i + 2 < controls.count ? controls[i + 2] : c * 2 - b
            var k = 0
            while k < Self.steps {
                append(Self.catmull(a, b, c, d, Float(k) / Float(Self.steps)), &sum)
                if k == 0 { marks.append(sum) }
                k += 1
            }
            i += 1
        }
        append(controls[controls.count - 1], &sum)
        marks.append(sum)
    }

    private mutating func append(_ p: SIMD3<Float>, _ sum: inout Float) {
        if let last = points.last { sum += simd_distance(last, p) }
        points.append(p)
        lengths.append(sum)
    }

    private static func catmull(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, _ t: Float) -> SIMD3<Float> {
        let t2 = t * t, t3 = t2 * t
        let p0 = b * 2, p1 = (c - a) * t, p2 = (a * 2 - b * 5 + c * 4 - d) * t2, p3 = (b * 3 - a - c * 3 + d) * t3
        return (p0 + p1 + p2 + p3) * 0.5
    }

    /// 軌道上某個長度的位置；超出兩端時沿著切線延伸。cursor 讓連續查詢不必重頭找。
    func position(_ at: Float, _ cursor: inout Int) -> SIMD3<Float> {
        guard points.count > 1 else { return .zero }
        while cursor < points.count - 2 && lengths[cursor + 1] < at { cursor += 1 }
        while cursor > 0 && lengths[cursor] > at { cursor -= 1 }
        let a = lengths[cursor], span = max(1e-5, lengths[cursor + 1] - a)
        return points[cursor] + (points[cursor + 1] - points[cursor]) * ((at - a) / span)
    }

    /// 身體佔軌道上 from...to 的一段。
    mutating func settle(from: Float, to: Float) {
        var cursor = 0, i = 0
        let step = (to - from) / Float(Self.count - 1)
        while i < Self.count {
            let at = from + step * Float(i), s = Float(i) / Float(Self.count - 1)
            let p = position(at, &cursor)
            var ahead = cursor
            let t = simd_normalize(position(at + 0.05, &ahead) - position(at - 0.05, &ahead) + SIMD3(1e-6, 0, 0))
            stations[i].place = SIMD4(p, radii[i])
            stations[i].along = SIMD4(t, s)
            i += 1
        }
    }

    /// 換掉中心線上的一點：龍追著滑鼠時，身體離開軌道。
    mutating func move(_ i: Int, to place: SIMD3<Float>, along: SIMD3<Float>) {
        stations[i].place = SIMD4(place, radii[i])
        stations[i].along = SIMD4(along, stations[i].along.w)
    }

    /// 決定背的方向，再加上翻滾與起伏。upright 是軌道某個長度上，背鰭改為朝天的程度（往左飛時才不會肚子朝上），第二個參數是那裡的切線往右多少。
    mutating func turn(from: Float, to: Float, roll: (Float) -> Float, shift: (Float) -> Float, upright: (Float, Float) -> Float) {
        // 背朝畫面平面裡切線的左側；切線正對鏡頭時沒有定義，就沿用前一段的方向。
        var up = SIMD3<Float>(0, 1, 0), i = 0
        let step = (to - from) / Float(Self.count - 1)
        while i < Self.count {
            let t = SIMD3(stations[i].along.x, stations[i].along.y, stations[i].along.z)
            let rule = simd_mix(SIMD3(-t.y, t.x, 0), SIMD3(0, 1, 0) - t * t.y, SIMD3(repeating: upright(from + step * Float(i), t.x))), weight = simd_length_squared(rule)
            up -= t * simd_dot(up, t)
            up = simd_normalize(i == 0 ? rule + SIMD3(0, 1e-4, 0) : simd_normalize(up + SIMD3(0, 1e-5, 0)) + rule * weight * 0.5)
            let angle = roll(stations[i].along.w), side = simd_cross(t, up)
            let turned = up * cos(angle) + side * sin(angle)
            let moved = up * shift(stations[i].along.w)
            stations[i].place += SIMD4(moved, 0)
            stations[i].up = SIMD4(turned, scales[i])
            i += 1
        }
    }
}
