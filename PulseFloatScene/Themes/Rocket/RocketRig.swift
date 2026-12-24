import Foundation
import PulseFloatCore
import simd

/// 與 MSL 的 `RocketPart` 逐位元相同：3×4 矩陣的列與外觀。
struct RocketPartPose: BitwiseCopyable {
    var x = SIMD4<Float>(1, 0, 0, 0), y = SIMD4<Float>(0, 1, 0, 0), z = SIMD4<Float>(0, 0, 1, 0)
    /// 出現 0...1、噴口灼熱、結霜。
    var look = SIMD4<Float>(1, 0, 1, 0)

    init() {}
    init(_ m: simd_float4x4, look: SIMD4<Float>) {
        let t = m.transpose
        (x, y, z) = (t.columns.0, t.columns.1, t.columns.2)
        self.look = look
    }
}

/// 某一刻火箭、塔臂與引擎的姿勢。
struct RocketRig {
    var parts = [RocketPartPose](repeating: RocketPartPose(), count: RocketPart.allCases.count)
    private(set) var booster = RocketFilm.Pose(), upper = RocketFilm.Pose()
    private(set) var engine: (power: Float, length: Float) = (0, 1)

    /// x 是火箭的世界位置；age 為 nil 時立在發射台上。
    mutating func pose(motion: RocketMotion, age: Float?, x: Float, sun: Float) {
        booster = age.map { RocketFilm.booster($0, x: x) } ?? RocketFilm.Pose(position: SIMD3(x, RocketFilm.standing + RocketFilm.pivot, 0))
        upper = age.map { RocketFilm.upper($0, x: x, sun: sun) } ?? booster
        engine = age.map(RocketFilm.engine) ?? (0, 1)
        let hot = max(engine.power, 0.55 * motion.countdown * motion.countdown), frost = 1 - 0.55 * motion.countdown
        let body = SIMD4<Float>(1, hot, frost, 0), main = booster.matrix
        func set(_ part: RocketPart, _ matrix: simd_float4x4, _ look: SIMD4<Float>) { parts[part.rawValue] = RocketPartPose(matrix, look: look) }
        set(.ground, Self.move(SIMD3(x, 0, 0)), SIMD4(1, 0, 0, 0))
        set(.booster, main, body)
        // 落地後上面級在蒸氣裡重新出現：這時它已經回到推進器上。
        let fade = age.map(RocketFilm.upperFade) ?? 1, returned = (age ?? 0) > 1.7
        set(.upper, returned ? main : upper.matrix, SIMD4(fade, age.map { returned ? 0 : 0.4 * RocketFilm.upperEngine($0) } ?? 0, frost, 0))
        let leg = 2.02 * (age.map(RocketFilm.legs) ?? 0), fin = 1.45 * (age.map(RocketFilm.fins) ?? 0)
        var k = 0
        while k < 4 {
            let around = Self.turn(Float(k) * .pi / 2 + 0.62), across = Self.turn(Float(k) * .pi / 2 + 0.30)
            parts[RocketPart.leg0.rawValue + k] = RocketPartPose(main * around * Self.move(SIMD3(RocketParts.legHinge, 0)) * Self.lean(leg), look: body)
            parts[RocketPart.fin0.rawValue + k] = RocketPartPose(main * across * Self.move(SIMD3(RocketParts.finHinge, 0)) * Self.lean(fin), look: body)
            k += 1
        }
        k = 0
        while k < 3 {
            let back = max(motion.arm(k), age.map { RocketFilm.arm(k, $0) } ?? 0), hinge = RocketParts.hinge
            let place = SIMD3(x + hinge.x, RocketParts.armHeights[k], hinge.z)
            parts[RocketPart.arm0.rawValue + k] = RocketPartPose(Self.move(place) * Self.turn(1.95 * back), look: SIMD4(1, 0, 0, 0))
            k += 1
        }
    }

    private static func move(_ p: SIMD3<Float>) -> simd_float4x4 {
        var m = matrix_identity_float4x4
        m.columns.3 = SIMD4(p, 1)
        return m
    }
    /// 繞 y 軸：+x 轉向 +z。
    private static func turn(_ a: Float) -> simd_float4x4 {
        simd_float4x4(SIMD4(cos(a), 0, sin(a), 0), SIMD4(0, 1, 0, 0), SIMD4(-sin(a), 0, cos(a), 0), SIMD4(0, 0, 0, 1))
    }
    /// 繞 z 軸：+y 倒向 +x。
    private static func lean(_ a: Float) -> simd_float4x4 {
        simd_float4x4(SIMD4(cos(a), -sin(a), 0, 0), SIMD4(sin(a), cos(a), 0, 0), SIMD4(0, 0, 1, 0), SIMD4(0, 0, 0, 1))
    }
}
