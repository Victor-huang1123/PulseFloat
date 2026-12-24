import Foundation
import simd

/// 劇本：平常的位置、張力時的下潛、爆點的躍身，全部是張力與爆點經過秒數的純函數。
enum WhaleScript {
    /// 一段關鍵影格，中間用不等距的 Catmull-Rom 內插。
    private struct Track {
        let times: [Float]
        let values: [SIMD16<Float>]

        init(_ keys: [(Float, WhalePose)]) {
            times = keys.map(\.0)
            values = keys.map { Track.pack($0.1) }
        }

        static func pack(_ p: WhalePose) -> SIMD16<Float> {
            SIMD16(p.center.x, p.center.y, p.center.z, p.pitch, p.yaw, p.roll, p.arch, p.twist, p.spread, p.fluke, p.curl, 0, 0, 0, 0, 0)
        }

        func pose(_ time: Float) -> WhalePose {
            let v = value(time)
            return WhalePose(center: SIMD3(v[0], v[1], v[2]), pitch: v[3], yaw: v[4], roll: v[5], arch: v[6], twist: v[7], curl: v[10], spread: v[8], fluke: v[9])
        }

        private func value(_ time: Float) -> SIMD16<Float> {
            let last = times.count - 1
            if time <= times[0] { return values[0] }
            if time >= times[last] { return values[last] }
            var i = 0
            while i < last - 1, times[i + 1] < time { i += 1 }
            let h = times[i + 1] - times[i], t = (time - times[i]) / h
            // 頭尾兩端的速度是 0：起點與終點都接得上靜止的姿勢。
            let ma = i == 0 ? SIMD16<Float>(repeating: 0) : (values[i + 1] - values[i - 1]) / (times[i + 1] - times[i - 1]) * h
            let mb = i + 1 == last ? SIMD16<Float>(repeating: 0) : (values[i + 2] - values[i]) / (times[i + 2] - times[i]) * h
            let t2 = t * t, t3 = t2 * t
            return values[i] * (2 * t3 - 3 * t2 + 1) + ma * (t3 - 2 * t2 + t) + values[i + 1] * (3 * t2 - 2 * t3) + mb * (t3 - t2)
        }
    }

    static let motherLength: Float = 3.6
    static let calfLength: Float = 1.22

    static let motherHome = WhalePose(center: SIMD3(0.36, 0.14, 0), pitch: 0.05, yaw: 0.15, roll: 0.20, arch: 0.16)
    static let calfHome = WhalePose(center: SIMD3(-0.98, 0.66, -0.30), pitch: 0.10, yaw: 0.10, roll: 0.12, arch: 0.22)

    /// 張力 0…1：弓起背、頭先入雲，尾鰭最後才沉下去。
    private static let motherDive = Track([
        (0, motherHome),
        (0.28, WhalePose(center: SIMD3(0.42, 0.20, 0), pitch: 0.06, yaw: 0.13, roll: 0.16, arch: -0.10)),
        (0.56, WhalePose(center: SIMD3(0.56, -0.12, 0), pitch: -0.42, yaw: 0.08, roll: 0.10, arch: -0.85, spread: 0.2)),
        (0.80, WhalePose(center: SIMD3(0.72, -1.30, -0.1), pitch: -0.92, yaw: 0.05, roll: 0.05, arch: -0.62, twist: 0.8, fluke: 0.35)),
        (1, WhalePose(center: SIMD3(0.70, -3.55, -0.2), pitch: -1.20, yaw: 0, roll: 0, arch: -0.1, twist: 0.8, fluke: 0.2))
    ])

    /// 幼鯨晚一步，從媽媽的身前跟著潛下去。
    private static let calfDive = Track([
        (0, calfHome),
        (0.42, WhalePose(center: SIMD3(-0.98, 0.74, 0.10), pitch: 0.08, yaw: 0.10, roll: 0.10, arch: 0)),
        (0.68, WhalePose(center: SIMD3(-0.78, 0.46, 0.50), pitch: -0.55, yaw: 0.05, roll: 0.05, arch: -0.7)),
        (0.88, WhalePose(center: SIMD3(-0.52, -0.70, 0.45), pitch: -1.0, yaw: 0, roll: 0, arch: -0.4)),
        (1, WhalePose(center: SIMD3(-0.42, -2.05, 0.30), pitch: -1.1, yaw: 0, roll: 0, arch: 0))
    ])

    /// 爆點經過秒數：破雲、騰空、慢慢翻身、落下、在雲裡轉回來、浮上來。
    private static let motherLeap = Track([
        (0, WhalePose(center: SIMD3(-0.62, -0.86, 0.10), pitch: 1.00, yaw: 0.10, roll: 0.10, arch: 0.05, spread: 0.1, fluke: 0.1)),
        (0.24, WhalePose(center: SIMD3(-0.46, -0.16, 0.25), pitch: 0.94, yaw: 0.16, roll: 0.32, arch: 0.28, spread: 0.55, fluke: -0.2)),
        (0.55, WhalePose(center: SIMD3(-0.28, 0.32, 0.40), pitch: 0.80, yaw: 0.20, roll: 0.85, arch: 0.42, spread: 1.0, fluke: -0.1)),
        (0.85, WhalePose(center: SIMD3(-0.08, 0.56, 0.45), pitch: 0.60, yaw: 0.22, roll: 1.42, arch: 0.30, spread: 1.1)),
        (1.12, WhalePose(center: SIMD3(0.16, 0.38, 0.45), pitch: 0.34, yaw: 0.20, roll: 1.95, arch: 0.05, spread: 0.9)),
        (1.35, WhalePose(center: SIMD3(0.40, -0.66, 0.40), pitch: 0.06, yaw: 0.14, roll: 2.25, arch: -0.1, spread: 0.6)),
        // 頭先入雲，尾幹翹起來，張開的尾鰭最後才滑進去；雲底下轉身，再浮上來。
        (1.46, WhalePose(center: SIMD3(0.74, -1.02, 0.30), pitch: -0.30, yaw: 0.10, roll: 1.35, arch: 0.45, twist: 0.7, curl: 0.45, spread: 0.3)),
        (1.58, WhalePose(center: SIMD3(1.00, -1.42, 0.15), pitch: -0.56, yaw: 0.06, roll: 0.55, arch: 0.78, twist: 1.0, curl: 0.35, fluke: 0.1)),
        (1.68, WhalePose(center: SIMD3(1.12, -1.74, 0.05), pitch: -0.64, yaw: 0.05, roll: 0.35, arch: 0.55, twist: 1.1, curl: 0.35, fluke: 0.25)),
        (1.79, WhalePose(center: SIMD3(1.00, -2.02, 0), pitch: -0.48, yaw: 0.08, roll: 0.25, arch: -0.10, twist: 0.9, curl: 0.45, fluke: 0.2)),
        (1.90, WhalePose(center: SIMD3(0.56, -1.46, 0), pitch: 0.16, yaw: 0.14, roll: 0.20, arch: 0.22)),
        (2.06, WhalePose(center: SIMD3(0.26, -0.24, 0), pitch: 0.28, yaw: 0.15, roll: 0.16, arch: 0.30)),
        (2.24, WhalePose(center: SIMD3(0.33, 0.18, 0), pitch: 0.08, yaw: 0.15, roll: 0.19, arch: 0.12)),
        (2.4, motherHome)
    ])

    /// 幼鯨學媽媽：雲浪過後從左邊小小地跳一下。
    private static let calfLeap = Track([
        (0, WhalePose(center: SIMD3(-1.70, -1.75, -0.30), pitch: 1.1, yaw: 0.1, roll: 0, arch: 0.2)),
        (1.58, WhalePose(center: SIMD3(-1.72, -1.60, -0.30), pitch: 1.1, yaw: 0.1, roll: 0, arch: 0.2)),
        (1.86, WhalePose(center: SIMD3(-1.36, 0.30, -0.28), pitch: 0.92, yaw: 0.12, roll: 0.5, arch: 0.5, spread: 0.8)),
        (2.07, WhalePose(center: SIMD3(-1.10, 0.80, -0.28), pitch: 0.18, yaw: 0.12, roll: 0.3, arch: -0.2, spread: 0.5)),
        (2.25, WhalePose(center: SIMD3(-1.00, 0.70, -0.30), pitch: 0.0, yaw: 0.10, roll: 0.14, arch: 0.1)),
        (2.4, calfHome)
    ])

    static func motherDive(_ tension: Float) -> WhalePose { motherDive.pose(tension) }
    static func calfDive(_ tension: Float) -> WhalePose { calfDive.pose(tension) }
    static func motherLeap(_ age: Float) -> WhalePose { motherLeap.pose(age) }
    static func calfLeap(_ age: Float) -> WhalePose { calfLeap.pose(age) }

    /// 破雲的位置（x、z）與落水的位置。
    static let burst = SIMD2<Float>(-0.10, 0.15)
    static let splash = SIMD2<Float>(0.45, 0.30)
    static let splashTime: Float = 1.30

    /// 鏡頭：xy 是往右、往上的平移，z 是放大倍率。punch 是爆點的力道 0...1。
    static func camera(age: Float?, punch: Float, tension: Float) -> SIMD3<Float> {
        guard let age else { return SIMD3(0, -0.05 * tension, 1 + 0.07 * tension * tension) }
        let rise = smooth(0.08, 0.60, age) * (1 - smooth(1.02, 1.42, age))
        let push = 0.07 * punch * exp(-age / 0.16)
        func shake(_ t: Float, _ size: Float) -> Float { t > 0 ? size * punch * sin(t * 52) * exp(-t / 0.13) : 0 }
        return SIMD3(shake(age, 0.018), 0.60 * rise + shake(age + 0.02, 0.03) + shake(age - splashTime, 0.035), 1 + push - 0.20 * rise)
    }

    /// 體內的星星飛出去、攤成銀河（0 在身體裡…1 完全攤開）。
    static func galaxy(_ age: Float) -> Float { smooth(0.42, 1.02, age) * (1 - smooth(1.62, 2.30, age)) }

    /// 躍身時全身亮起的程度。
    static func blaze(_ age: Float) -> Float { exp(-max(0, age - 0.25) / 0.9) * (1 - smooth(1.2, 2.2, age)) }

    /// 0…1 的平滑階梯。
    static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }
}
