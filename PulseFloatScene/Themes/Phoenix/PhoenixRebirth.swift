import Foundation
import simd

/// 爆點「浴火重生」的時間軸，全部是爆點經過秒數的函數，2.4 秒時精確回到平常的樣子。
///
/// 0 卵裂開、火柱竄起 → 0.27 巨翼張到視窗之外 → 0.74 往前往下搧 → 0.76...1.3 火浪由中央掃到兩側，
/// 身體與覆羽在浪後現身 → 1.3...2.16 飛羽像流星一樣落回翅膀。
enum PhoenixRebirth {
    static let sweepStart: Float = 0.74
    static let waveStart: Float = 0.76

    /// 火浪前緣到中央的距離（橫向，視窗高為 1）；浪還沒開始時為負。
    static func front(_ age: Float) -> Float {
        let t = (age - waveStart) / 0.56
        return t <= 0 ? -0.4 : 1.75 * pow(min(2, t), 1.25) - 0.12
    }

    /// 火浪經過橫向位置 x 之後的秒數；還沒到時為負。
    static func sincePassing(_ x: Float, age: Float) -> Float {
        age - waveStart - 0.56 * pow((abs(x) + 0.12) / 1.75, 0.8)
    }

    /// 巨翼的姿勢：豎直的火柱猛然張開、停住一口氣、微微後仰，再往前壓下。
    static func giantPose(_ age: Float) -> PhoenixPose {
        let t = min(1, max(0, (age - 0.02) / 0.25)), back = t - 1
        let opened = 1 + 2.1 * back * back * back + 1.1 * back * back
        var pose = PhoenixPose.mix(.torch, .blaze, opened)
        let breath = 0.07 * sin(max(0, age - 0.27) * 3.2) + 0.13 * PhoenixMotion.smooth(0.52, 0.76, age)
        pose.arm += SIMD3(0.8, 0.6, 0.6) * breath
        pose.fan += SIMD4(0.3, 0.6, 0.9, 1.0) * breath
        return PhoenixPose.mix(pose, .sweep, PhoenixMotion.smooth(sweepStart, sweepStart + 0.40, age))
    }

    /// 火浪開始之前，巨翼的肩膀先對齊鳥自己的肩膀（0...1）。
    static func aligned(_ age: Float) -> Float { PhoenixMotion.smooth(0.50, 0.86, age) }

    /// 鳥自己的翅膀：火浪經過時與巨翼疊在同一副骨架上，看起來是一對翅膀燒成另一對，之後才揚回原來的姿勢 own。
    /// 0.42 秒以前羽毛還是卵的碎片，不能換姿勢。
    static func birdPose(_ age: Float, _ own: PhoenixPose) -> PhoenixPose {
        guard age >= 0.42, age < 1.62 else { return own }
        var pose = PhoenixPose.mix(giantPose(age), own, PhoenixMotion.smooth(1.02, 1.62, age))
        pose.reach = own.reach
        return pose
    }

    /// 視窗邊緣淡出的寬度（pt）：巨翼與火浪衝出視窗時放寬，落定前慢慢收回。
    static func margin(_ age: Float) -> Float { 13 + 7 * (1 - PhoenixMotion.smooth(1.2, 2.2, age)) }

    static func giantOpacity(_ age: Float) -> Float {
        PhoenixMotion.smooth(0.02, 0.09, age + 0.017) * (1 - PhoenixMotion.smooth(0.98, 1.20, age))
    }

    /// 飛羽落定的時刻：由身體往翼尖一根接一根。
    static func landing(_ order: Float, _ seed: Float) -> Float { 1.32 + 0.73 * order + 0.11 * seed }

    /// 收攏時每根羽毛飛到卵面上的位置：像松果的鱗片，由下往上一排排疊。
    static func egg(_ index: Int, of count: Int) -> (point: SIMD2<Float>, angle: Float, length: Float, width: Float) {
        let rows = 13, per = max(1, (count + rows - 1) / rows), row = index / per
        let height = Float(row) / Float(rows - 1)
        let across = (Float(index % per) + (row % 2 == 0 ? 0.25 : 0.75)) / Float(per) * 2 - 1
        let y = -0.215 + 0.415 * height
        // 蛋形：下半較寬。
        let v = (y + 0.02) / 0.225
        let half = 0.160 * max(0, 1 - v * v).squareRoot() * (1 - 0.16 * v)
        let x = sin(across * 1.5)
        let tilt = x * (0.85 * height - 0.95 * max(0, 0.45 - height))
        return (SIMD2(half * x * 0.96, y + 0.040), -.pi / 2 + tilt, 0.098 - 0.02 * height, 0.0285)
    }
}
