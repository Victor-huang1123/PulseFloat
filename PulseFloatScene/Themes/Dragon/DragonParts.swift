import simd

/// 與 MSL 的 `DragonTube` 逐位元相同：三次曲線的錐管。
struct DragonTube: BitwiseCopyable {
    var a, b, c, d, look: SIMD4<Float>
}

/// 與 MSL 的 `DragonLock` 逐位元相同：一束毛。
struct DragonLock: BitwiseCopyable {
    var root, dir, bend, look: SIMD4<Float>
}

/// 固定不變的零件：鹿角、牙、龍鬚、四條腿與五爪、鬃毛。座標在頭、下顎或身體某一點的坐標系裡。
struct DragonParts {
    private enum Part: Float { case body = 0, head, jaw }
    private enum Kind: Float { case leg = 0, horn, tooth, claw, whisker }

    private(set) var tubes: [DragonTube] = []
    private(set) var locks: [DragonLock] = []

    init() {
        for side: Float in [1, -1] {
            buildAntler(side)
            buildTeeth(side)
            buildWhisker(side)
            buildMane(side)
        }
        buildLeg(0, at: 0.775, side: 1, reach: 1)
        buildLeg(1, at: 0.735, side: -1, reach: 1.25)
        buildLeg(2, at: 0.395, side: 1, reach: 0.72)
        buildLeg(3, at: 0.350, side: -1, reach: 0.95)
        buildNeck()
        buildTail()
    }

    private mutating func tube(_ points: [SIMD3<Float>], _ radii: [Float], _ part: Part, at: Float = 0, _ kind: Kind, _ seed: Float) {
        guard points.count == 4, radii.count == 4 else { return }
        tubes.append(DragonTube(a: SIMD4(points[0], radii[0]), b: SIMD4(points[1], radii[1]), c: SIMD4(points[2], radii[2]), d: SIMD4(points[3], radii[3]),
                                look: SIMD4(part.rawValue, at, kind.rawValue, seed)))
    }

    private mutating func lock(_ root: SIMD3<Float>, _ dir: SIMD3<Float>, _ bend: SIMD3<Float>, length: Float, width: Float, _ part: Part, at: Float = 0,
                               soft: Float = 1) {
        let i = Float(locks.count), seed = i * 0.754_877 - (i * 0.754_877).rounded(.down), d = simd_normalize(dir)
        let b = simd_normalize(bend - d * simd_dot(bend, d) + SIMD3(1e-4, 0, 0))
        locks.append(DragonLock(root: SIMD4(root, length * (0.85 + 0.3 * seed)), dir: SIMD4(d, width), bend: SIMD4(b, seed),
                                look: SIMD4(part.rawValue, at, soft, 0.72 + 0.40 * (seed * 7).truncatingRemainder(dividingBy: 1))))
    }

    // MARK: 頭

    private mutating func buildAntler(_ side: Float) {
        func p(_ x: Float, _ y: Float, _ z: Float) -> SIMD3<Float> { SIMD3(x, y, z * side) }
        tube([p(-0.16, 0.33, 0.135), p(-0.26, 0.62, 0.17), p(-0.66, 0.74, 0.36), p(-0.86, 1.02, 0.30)], [0.062, 0.054, 0.042, 0.008], .head, .horn, side)
        tube([p(-0.225, 0.50, 0.165), p(-0.14, 0.58, 0.19), p(-0.08, 0.70, 0.22), p(-0.09, 0.82, 0.21)], [0.036, 0.028, 0.018, 0.005], .head, .horn, side + 3)
        tube([p(-0.40, 0.66, 0.235), p(-0.38, 0.80, 0.27), p(-0.36, 0.92, 0.29), p(-0.42, 1.06, 0.26)], [0.034, 0.027, 0.018, 0.005], .head, .horn, side + 5)
        tube([p(-0.62, 0.77, 0.305), p(-0.78, 0.78, 0.36), p(-0.92, 0.80, 0.40), p(-1.06, 0.88, 0.38)], [0.030, 0.023, 0.015, 0.004], .head, .horn, side + 7)
    }

    private mutating func buildTeeth(_ side: Float) {
        func tooth(_ x: Float, _ y: Float, _ z: Float, _ long: Float, _ thick: Float, _ part: Part) {
            let down: Float = part == .head ? -1 : 1, root = SIMD3(x, y - down * 0.02, z * side)
            tube([root, root + SIMD3(0.010, down * long * 0.40, 0.012 * side), root + SIMD3(0.004, down * long * 0.75, 0.012 * side),
                  root + SIMD3(-0.028, down * (long + 0.02), 0.004 * side)], [thick, thick * 0.85, thick * 0.5, 0.002], part, .tooth, x)
        }
        for (x, long, thick) in [(Float(0.835), Float(0.065), Float(0.014)), (0.765, 0.150, 0.024), (0.690, 0.060, 0.015), (0.62, 0.052, 0.014), (0.55, 0.060, 0.015),
                                 (0.47, 0.095, 0.019), (0.39, 0.055, 0.015), (0.31, 0.050, 0.014), (0.23, 0.045, 0.013)] {
            tooth(x, -0.060 - 0.10 * (0.85 - x), 0.098 + 0.085 * (0.85 - x), long, thick, .head)
        }
        for (x, long, thick) in [(Float(0.770), Float(0.050), Float(0.012)), (0.705, 0.125, 0.021), (0.62, 0.045, 0.013), (0.54, 0.050, 0.013), (0.45, 0.060, 0.015),
                                 (0.36, 0.045, 0.013), (0.27, 0.040, 0.012)] {
            tooth(x, -0.150 - 0.02 * (0.77 - x), 0.058 + 0.13 * (0.77 - x), long, thick, .jaw)
        }
    }

    private mutating func buildWhisker(_ side: Float) {
        let z = side
        tube([SIMD3(0.80, 0.030, 0.12 * z), SIMD3(1.22, 0.10, 0.34 * z), SIMD3(0.78, -0.62, 0.62 * z), SIMD3(-0.55, -0.42, 0.98 * z)],
             [0.026, 0.021, 0.013, 0.003], .head, .whisker, side)
    }

    private mutating func buildMane(_ side: Float) {
        // 後腦到頸側：由上到下一整圈，往後飄。
        for ring in 0..<4 {
            let back = Float(ring), count = 8 - ring
            for i in 0..<count {
                let turn = (Float(i) + 0.5 * Float(ring % 2) + 0.25) / Float(count) * 2.35, c = cos(turn), s = sin(turn)
                let root = SIMD3(-0.16 - 0.13 * back, 0.05 + c * 0.215, s * 0.215 * side)
                lock(root, SIMD3(-1, 0.36 * c + 0.12, s * 0.62 * side), SIMD3(-0.1, c > 0 ? 0.55 : -0.8, 0.35 * side),
                     length: 0.62 + 0.14 * back + 0.12 * c, width: 0.058, .head)
            }
        }
        // 眉尾與臉頰。
        for i in 0..<3 {
            let k = Float(i)
            lock(SIMD3(-0.03 - 0.05 * k, 0.33 - 0.03 * k, (0.25 + 0.01 * k) * side), SIMD3(-0.75, 0.62 - 0.20 * k, 0.35 * side), SIMD3(-0.2, 1, 0),
                 length: 0.36, width: 0.036, .head, soft: 0.6)
            lock(SIMD3(-0.02 - 0.08 * k, -0.08, 0.24 * side), SIMD3(-0.8, -0.35 - 0.12 * k, 0.45 * side), SIMD3(-0.3, -1, 0),
                 length: 0.42, width: 0.040, .head, soft: 0.8)
        }
        // 下顎的鬍。
        for i in 0..<6 {
            let k = Float(i) / 5
            lock(SIMD3(0.52 - 0.60 * k, -0.235 + 0.02 * k, (0.05 + 0.11 * k) * side), SIMD3(-0.62 - 0.2 * k, -0.78, 0.18 * side), SIMD3(-1, 0.25, 0),
                 length: 0.34 + 0.10 * k, width: 0.034, .jaw)
        }
        lock(SIMD3(0.72, -0.245, 0.02 * side), SIMD3(-0.15, -1, 0.10 * side), SIMD3(-1, 0, 0), length: 0.34, width: 0.036, .jaw)
        lock(SIMD3(0.66, -0.250, 0.035 * side), SIMD3(-0.35, -1, 0.16 * side), SIMD3(-1, 0, 0), length: 0.30, width: 0.032, .jaw)
    }

    // MARK: 身體

    /// 頸後的鬃毛接到背上，越往後越短。
    private mutating func buildNeck() {
        for i in 0..<30 {
            let k = Float(i) / 29, s = 0.985 - 0.20 * k, r = DragonSpine.radius(s), turn = (0.35 + 1.05 * Float((i * 5) % 7) / 6) * (i % 2 == 0 ? 1 : -1)
            lock(SIMD3(0, cos(turn) * r * 0.95, sin(turn) * r * 0.95), SIMD3(-1, 0.42 * cos(turn), 0.62 * sin(turn)), SIMD3(-0.2, 1, 0),
                 length: 0.34 - 0.16 * k, width: 0.034 - 0.010 * k, .body, at: s)
        }
    }

    private mutating func buildTail() {
        for i in 0..<9 {
            let k = Float(i) / 8 * 2 - 1
            lock(SIMD3(0.02 + 0.03 * abs(k), 0.012 * k, 0), SIMD3(-1, 0.75 * k, 0.12 * sin(k * 9)), SIMD3(0, k < 0 ? -1 : 1, 0.2),
                 length: 0.44 - 0.17 * abs(k), width: 0.038, .body, at: 0.006, soft: 0.7)
        }
    }

    /// 一條腿：大腿、小腿、掌、四趾向前一趾向後，每一趾都有爪；肘後一撮火焰毛。
    private mutating func buildLeg(_ index: Int, at s: Float, side: Float, reach: Float) {
        let r = DragonSpine.radius(s), seed = Float(index), scale: Float = index < 2 ? 1 : 0.92
        func p(_ x: Float, _ y: Float, _ z: Float) -> SIMD3<Float> { SIMD3(x * scale, y * scale, (z * scale + r * 0.55) * side) }
        let hip = SIMD3(0.05, -r * 0.10, r * 0.10 * side), knee = p(-0.15, -0.23, 0.10), wrist = p(-0.15 + 0.23 * reach, -0.345, 0.14)
        tube([hip, p(-0.07, -0.08, 0.05), p(-0.15, -0.15, 0.09), knee], [r * 0.66, r * 0.60, r * 0.44, 0.046], .body, at: s, .leg, seed)
        tube([knee, p(-0.15 + 0.03 * reach, -0.285, 0.11), p(-0.15 + 0.13 * reach, -0.325, 0.13), wrist], [0.050, 0.048, 0.036, 0.034], .body, at: s, .leg, seed)
        let onward = simd_normalize(SIMD3(0.80, -0.42 + 0.35 * (reach - 1), 0.12 * side))
        for toe in 0..<5 {
            let thumb = toe == 4, spread = thumb ? 0 : (Float(toe) - 1.5) * 0.46
            let fan = thumb ? simd_normalize(SIMD3(-0.75, -0.55, 0.25 * side)) : simd_normalize(onward + SIMD3(0.42 * abs(spread) * -0.4, spread * 0.62, spread * 0.85 * side))
            let long: Float = (thumb ? 0.055 : 0.098 - 0.010 * abs(spread)) * scale, arch = SIMD3<Float>(0.25, 0.6, 0) * long * 0.5
            let knuckle = wrist + fan * long * 0.55 + arch, tip = wrist + fan * long
            tube([wrist, wrist + fan * long * 0.3 + arch, knuckle, tip], [0.028, 0.024, 0.020, 0.018], .body, at: s, .leg, seed)
            let hook = simd_normalize(fan + SIMD3(-0.12, -0.75, 0)), claw: Float = 0.080 * scale
            tube([tip - fan * 0.008, tip + fan * claw * 0.42, tip + fan * claw * 0.62 + hook * claw * 0.30, tip + fan * claw * 0.55 + hook * claw * 0.82],
                 [0.017, 0.014, 0.009, 0.002], .body, at: s, .claw, seed)
        }
        for i in 0..<4 {
            let k = Float(i)
            lock(knee + SIMD3(0, 0.03 * k, 0.01 * side), SIMD3(-1, 0.10 + 0.22 * k, 0.25 * side), SIMD3(0, 1, 0), length: 0.24 - 0.02 * k, width: 0.026, .body, at: s, soft: 0.7)
        }
    }
}
