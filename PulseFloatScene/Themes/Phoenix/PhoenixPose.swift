import Foundation
import simd

/// 一側翅膀的骨架姿勢（以右翼為準，角度是弧度）；左翼鏡射。姿勢之間可以線性內插。
struct PhoenixPose {
    /// 上臂、前臂、手掌的方向。
    var arm: SIMD3<Float>
    /// 三段骨頭在畫面上的長度。
    var bone: SIMD3<Float>
    /// 羽毛在肩、肘、腕、掌端的方向。
    var fan: SIMD4<Float>
    var shoulder = SIMD2<Float>(0.062, 0.070)
    /// 飛羽長度的倍率。
    var reach: Float = 1

    /// 展翅：淺淺的 S 形，翼尖到視窗寬度的 92%。
    static let glide = PhoenixPose(arm: SIMD3(0.42, 0.24, 0.03), bone: SIMD3(0.27, 0.34, 0.165), fan: SIMD4(-1.88, -1.66, -1.10, 0.10))
    /// 棲息：腕部高高弓起，飛羽像披風一樣垂下。
    static let perch = PhoenixPose(arm: SIMD3(0.80, 0.34, -0.42), bone: SIMD3(0.23, 0.29, 0.15), fan: SIMD4(-1.86, -1.66, -1.26, -0.50), reach: 1.02)
    /// 收攏：雙翼抱住身體。
    static let shroud = PhoenixPose(arm: SIMD3(1.10, 0.10, -1.30), bone: SIMD3(0.13, 0.12, 0.10), fan: SIMD4(-1.75, -1.80, -1.90, -2.02), reach: 0.86)
    /// 巨翼：骨頭短、羽毛長，羽毛由中央往四面放射。
    static let blaze = PhoenixPose(arm: SIMD3(0.66, 0.16, -0.04), bone: SIMD3(0.20, 0.24, 0.13), fan: SIMD4(-1.95, -1.22, -0.36, 0.86), reach: 2.75)
    /// 巨翼張開前直直豎著，合成火柱的一部分。
    static let torch = PhoenixPose(arm: SIMD3(1.45, 1.50, 1.52), bone: SIMD3(0.16, 0.18, 0.10), fan: SIMD4(1.20, 1.36, 1.50, 1.62), reach: 2.0)
    /// 往前往下搧：整副翅膀壓下去。
    static let sweep = PhoenixPose(arm: SIMD3(-0.05, -0.50, -0.80), bone: SIMD3(0.30, 0.34, 0.18), fan: SIMD4(-1.95, -1.62, -1.15, -0.62), reach: 3.4)

    static func mix(_ a: PhoenixPose, _ b: PhoenixPose, _ t: Float) -> PhoenixPose {
        PhoenixPose(arm: a.arm + (b.arm - a.arm) * t, bone: a.bone + (b.bone - a.bone) * t, fan: a.fan + (b.fan - a.fan) * t,
                    shoulder: a.shoulder + (b.shoulder - a.shoulder) * t, reach: a.reach + (b.reach - a.reach) * t)
    }

    /// 骨架上的關節：肩、肘、腕、掌端。
    struct Joints {
        var shoulder, elbow, wrist, hand: SIMD2<Float>
        var arm: SIMD3<Float>
        var fan: SIMD4<Float>

        /// along 0...1 的骨頭位置、骨頭方向與羽毛方向。
        func sample(_ along: Float) -> (point: SIMD2<Float>, bone: Float, fan: Float) {
            if along < 0.30 {
                let t = max(0, along) / 0.30
                return (shoulder + (elbow - shoulder) * t, arm.x, fan.x + (fan.y - fan.x) * t)
            }
            if along < 0.72 {
                let t = (along - 0.30) / 0.42, turn = Self.ease(t)
                // 前臂略呈弓形，前緣才是一條連續的弧。
                let point = elbow + (wrist - elbow) * t + SIMD2(-sin(arm.y), cos(arm.y)) * (0.020 * 4 * t * (1 - t))
                return (point, arm.y, fan.y + (fan.z - fan.y) * (0.55 * t + 0.45 * turn * t))
            }
            let t = min(1, (along - 0.72) / 0.28)
            return (wrist + (hand - wrist) * t, arm.y + (arm.z - arm.y) * min(1, t * 2.5), fan.z + (fan.w - fan.z) * t)
        }

        private static func ease(_ t: Float) -> Float { t * t }
    }

    /// 由各關節的偏轉（往下拍為負）算出關節位置；後面的骨頭跟著前面一起轉。
    func joints(_ swing: SIMD3<Float>) -> Joints {
        let arms = SIMD3(arm.x + swing.x, arm.y + swing.x * 0.55 + swing.y, arm.z + swing.x * 0.45 + swing.y * 0.6 + swing.z)
        let elbow = shoulder + Self.direction(arms.x) * bone.x
        let wrist = elbow + Self.direction(arms.y) * bone.y
        return Joints(shoulder: shoulder, elbow: elbow, wrist: wrist, hand: wrist + Self.direction(arms.z) * bone.z, arm: arms, fan: fan)
    }

    static func direction(_ angle: Float) -> SIMD2<Float> { SIMD2(cos(angle), sin(angle)) }
}

/// 身體的中線：由尾根經過胸口、弓起的頸到頭，參數 0...1。
struct PhoenixBody {
    private var points: [SIMD2<Float>]
    private static let upright: [SIMD2<Float>] = [SIMD2(0.012, -0.215), SIMD2(0.004, -0.105), SIMD2(0, 0.020), SIMD2(0.034, 0.140), SIMD2(0.048, 0.225), SIMD2(0.004, 0.300)]
    /// 棲息時頸子更彎、頭略低。
    private static let resting: [SIMD2<Float>] = [SIMD2(0.012, -0.215), SIMD2(0.004, -0.105), SIMD2(0, 0.020), SIMD2(0.046, 0.132), SIMD2(0.064, 0.214), SIMD2(0.012, 0.284)]
    /// 低頭：頭埋進胸口。
    private static let bowed: [SIMD2<Float>] = [SIMD2(0.012, -0.200), SIMD2(0.004, -0.100), SIMD2(0, 0.010), SIMD2(0.040, 0.100), SIMD2(0.010, 0.140), SIMD2(-0.050, 0.085)]
    private static let widths: [Float] = [0.024, 0.066, 0.086, 0.052, 0.034, 0.031]

    init() { points = Self.upright }

    mutating func set(open: Float, bow: Float, lift: Float, nod: Float, sway: Float) {
        var index = 0
        while index < points.count {
            let t = Float(index) / 5
            var p = Self.resting[index] + (Self.upright[index] - Self.resting[index]) * open
            p += (Self.bowed[index] - p) * bow
            p.y += lift * (1 - 0.5 * t) + nod * max(0, t - 0.5) * 2
            p.x += sway * t * t
            points[index] = p
            index += 1
        }
    }

    /// Catmull-Rom 內插的位置、往頭的方向（弧度）與半寬。
    func sample(_ q: Float) -> (point: SIMD2<Float>, angle: Float, width: Float) {
        let x = min(4.999, max(0, q * 5)), i = Int(x), t = x - Float(i)
        let p1 = points[i], p2 = points[i + 1]
        let p0 = i > 0 ? points[i - 1] : p1 * 2 - p2, p3 = i < 4 ? points[i + 2] : p2 * 2 - p1
        let a = 2 * p0 - 5 * p1 + 4 * p2 - p3, b = 3 * p1 - p0 - 3 * p2 + p3
        let point = 0.5 * (2 * p1 + (p2 - p0) * t + a * (t * t) + b * (t * t * t))
        let slope = (p2 - p0) + a * (2 * t) + b * (3 * t * t)
        let s = t * t * (3 - 2 * t)
        return (point, atan2(slope.y, slope.x), Self.widths[i] + (Self.widths[i + 1] - Self.widths[i]) * s)
    }
}
