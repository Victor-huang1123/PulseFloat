import Foundation
import simd

/// 爆點的短片：點火、升空、入軌、級間分離、推進器返航落地。全部是爆點經過秒數的純函數，所以每一次都準時落地。
///
/// 世界座標以發射台為準：y 0 是水線，視窗高 10 個單位；y 60 附近是軌道上的場景。
enum RocketFilm {
    static let length: Float = 2.4
    /// 火箭立在發射台上時，噴口離水線的高度。
    static let standing: Float = 0.62
    /// 火箭繞著這一點轉（箭身局部座標的高度）。
    static let pivot: Float = 2.9
    static let orbit: Float = 60
    static let separation: Float = 0.86

    struct Pose {
        var position = SIMD3<Float>(0, 0, 0)
        /// 由垂直往右倒的角度、機頭往鏡頭後方轉的角度、繞箭身自轉。
        var tilt: Float = 0, yaw: Float = 0, roll: Float = 0
        var scale: Float = 1

        /// 把箭身局部座標轉到世界。
        var matrix: simd_float4x4 {
            let axis = direction, side = SIMD3(cos(tilt) * cos(yaw), -sin(tilt), -cos(tilt) * sin(yaw)), depth = simd_cross(side, axis)
            let x = (side * cos(roll) - depth * sin(roll)) * scale, y = axis * scale, z = (side * sin(roll) + depth * cos(roll)) * scale
            return simd_float4x4(SIMD4(x, 0), SIMD4(y, 0), SIMD4(z, 0), SIMD4(position - y * RocketFilm.pivot, 1))
        }

        var direction: SIMD3<Float> { SIMD3(sin(tilt) * cos(yaw), cos(tilt), -sin(tilt) * sin(yaw)) }
        /// 箭身局部高度 y 處的世界位置。
        func point(_ y: Float) -> SIMD3<Float> { position + direction * ((y - RocketFilm.pivot) * scale) }
    }

    static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let u = min(1, max(0, (x - a) / (b - a)))
        return u * u * (3 - 2 * u)
    }

    static func smoother(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let u = min(1, max(0, (x - a) / (b - a)))
        return u * u * u * (u * (u * 6 - 15) + 10)
    }

    // MARK: - 鏡頭

    /// 鏡頭升高的距離：等火箭衝出畫面才追上去，穿過雲層停在軌道，再俯衝回來。
    static func climb(_ t: Float) -> Float { orbit * (smoother(0.36, 0.78, t) - smoother(1.33, 1.67, t)) }

    /// 鏡頭在軌道場景裡的比例 0...1。
    static func space(_ t: Float) -> Float { smooth(36, 58, climb(t)) }

    /// 雲層的濃度：回到地面就完全沒有，視窗再高也看不到它憑空消失；到了軌道讓給地球的弧線。
    static func deck(_ t: Float) -> Float { smooth(1.5, 9, climb(t)) * (1 - smooth(0.72, 0.86, t) + smooth(1.30, 1.40, t)) }

    /// 雲海多沉下去的距離：火箭進了軌道，雲頂還要繼續往下退出畫面。
    static func sink(_ t: Float) -> Float { 30 * (smooth(0.66, 0.86, t) - smooth(1.30, 1.43, t)) }

    /// 倒數的火光：點火就被火焰蓋過，落地之後才讓下一次倒數接手。
    static func pilot(_ t: Float) -> Float { max(exp(-t * 12), smooth(2.05, 2.36, t)) }

    /// 日出的進度：上面級點火時太陽剛好露出弧線。
    static func sunrise(_ t: Float) -> Float { smooth(0.84, 1.20, t) }

    static func zoom(_ t: Float) -> Float {
        1 - 0.07 * smooth(0.02, 0.35, t) * (1 - smooth(0.5, 0.7, t)) + 0.42 * smoother(0.52, 0.86, t) * (1 - smoother(1.30, 1.62, t))
    }

    /// 點火與觸地的震動（單位）。
    static func shake(_ t: Float) -> SIMD2<Float> {
        let a = 0.11 * exp(-t * 4.5) * (1 - smooth(0.4, 0.6, t)), b = 0.05 * exp(-abs(t - 2.07) * 9) * (1 - smooth(2.2, 2.36, t)) * smooth(1.85, 2.05, t)
        return SIMD2(sin(t * 71) * a + sin(t * 83) * b, cos(t * 93) * a * 0.7 + cos(t * 77) * b)
    }

    // MARK: - 火箭

    /// 火箭竄出畫面之後高度跟著鏡頭走：穿過雲層時箭尾與火焰一直在畫面裡，再慢慢落到軌道上的位置。
    private static func ascent(_ t: Float, x: Float) -> SIMD3<Float> {
        let ground = standing + pivot + 75 * max(0, t - 0.05) * max(0, t - 0.05)
        let high = climb(t) + 2.1 + 1.6 * (t - 0.7) + 7 * (1 - smooth(0.44, 0.80, t))
        return SIMD3(x + (-4.4 + 8 * (t - 0.7) - x) * smooth(0.42, 0.72, t), ground + (high - ground) * smooth(0.40, 0.54, t), 0)
    }

    private static func turning(_ t: Float) -> Pose {
        Pose(tilt: 1.13 * smoother(0.52, 0.82, t), yaw: 0.42 * smoother(0.55, 0.85, t), roll: 0.9 * smoother(0.5, 0.95, t))
    }

    /// 推進器：分離後翻身，最後拖著火焰落回發射台。
    static func booster(_ t: Float, x: Float) -> Pose {
        var pose = turning(t)
        let up = ascent(min(t, separation), x: x), after = max(0, t - separation)
        let drift = SIMD3(8 * after / (1 + 7 * after) - 4.2 * after * after, 1.6 * after / (1 + 5 * after) - 3.4 * after * after, 0)
        let fall = 40 * max(0, 2.06 - t) * max(0, 2.06 - t), home = smooth(1.38, 1.62, t)
        let high = up + drift, low = SIMD3(x, standing + pivot + fall, 0)
        if t <= separation {
            pose.position = up
        } else {
            // 俯衝時鏡頭與推進器一起往下掉，出了雲底鏡頭先到地面等它。
            let dive = climb(t) + 1.9 + 4.7 * smooth(1.33, 1.50, t), y = high.y + (dive - high.y) * smooth(1.26, 1.36, t)
            pose.position = SIMD3(high.x + (low.x - high.x) * home, y + (low.y - y) * smooth(1.545, 1.66, t), 0)
        }
        let flip = smoother(0.90, 1.52, t)
        pose.tilt += (2 * .pi - 1.13) * flip
        pose.yaw *= 1 - flip
        pose.roll += (2 * .pi - 0.9) * smoother(0.95, 1.6, t)
        return pose
    }

    /// 上面級：朝地平線上的日出（世界 x 為 sun）滑去，越來越遠。
    static func upper(_ t: Float, x: Float, sun: Float) -> Pose {
        guard t > separation else { return booster(t, x: x) }
        var pose = turning(t)
        let start = ascent(separation, x: x), after = t - separation, far = smooth(0.08, 0.72, after)
        let near = start + SIMD3(8 * after + 7 * after * after, 1.6 * after + 0.6 * after * after, 0)
        pose.position = near + (SIMD3(sun, orbit + 0.95, -4) - near) * far
        pose.tilt += 0.24 * far
        pose.yaw += 0.75 * far
        pose.scale = 1 - 0.76 * far
        return pose
    }

    /// 上面級在 0...1 之間看得見：飛遠後消失，回到地面時在蒸氣裡重新出現。
    static func upperFade(_ t: Float) -> Float { t < 1.7 ? 1 - smooth(1.42, 1.5, t) : smooth(2.12, 2.24, t) }

    // MARK: - 引擎與機構

    /// 推進器主引擎：推力與火焰長度。
    static func engine(_ t: Float) -> (power: Float, length: Float) {
        if t < 1.3 {
            return (1 - smooth(0.76, 0.84, t), 1.5 + 7.4 * smooth(0.02, 0.36, t))
        }
        return (smooth(1.44, 1.56, t) * (1 - smooth(2.05, 2.11, t)) * 0.9, 1.4 + 3.4 * (1 - smooth(1.7, 2.06, t)))
    }

    static func upperEngine(_ t: Float) -> Float { smooth(0.95, 1.03, t) * (1 - smooth(1.4, 1.5, t)) }
    static func legs(_ t: Float) -> Float { smoother(1.68, 1.94, t) * (1 - smoother(2.13, 2.30, t)) }
    static func fins(_ t: Float) -> Float { smoother(0.98, 1.2, t) * (1 - smoother(2.12, 2.28, t)) }
    static func arm(_ index: Int, _ t: Float) -> Float {
        let i = Float(index)
        return smooth(-0.03, 0.07, t) * (1 - smoother(2.10 + 0.02 * i, 2.32 + 0.02 * i, t))
    }

    // MARK: - 煙

    /// 導焰槽噴出的煙：經過秒數與濃度。
    static func launchSmoke(_ t: Float) -> SIMD2<Float> { SIMD2(t + 0.05, 1 - smooth(0.85, 1.25, t)) }
    static func landingSmoke(_ t: Float) -> SIMD2<Float> { SIMD2(max(0, t - 1.76), smooth(1.76, 1.88, t) * (1 - smooth(2.12, 2.385, t))) }
    /// 包住整枚火箭的蒸氣柱。
    static func steam(_ t: Float) -> Float { smooth(1.98, 2.12, t) * (1 - smooth(2.17, 2.39, t)) }
}
