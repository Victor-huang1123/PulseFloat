import Foundation
import simd

/// 爆點：一個滑奏掃過鍵盤，琴鍵依序跳離琴身，白鍵與黑鍵各成一股捲成雙螺旋，再從左到右一個個落回原位。
/// 全部是爆點經過秒數的純函數：琴鍵只繞 x 軸轉，位置永遠留在自己的那一欄。
enum PianoDrop {
    /// 一個琴鍵在空中的姿勢。
    struct Pose: Equatable {
        /// 琴鍵中心離開原位的量。
        var y: Float = 0, z: Float = 0
        /// 繞 x 軸的角度。
        var angle: Float = 0
        /// 離開琴身的程度 0...1。
        var flight: Float = 0
        /// 滑奏掃到、或落回時的亮光。
        var flash: Float = 0
    }

    static let radius: Float = 5.3, turns: Float = 1.6
    /// 螺旋的軸：畫面中央偏上。
    static let axis = SIMD2<Float>(7.6, 1.6)
    private static let sweep: Float = 0.30, rise: Float = 0.42
    private static let firstLanding: Float = 1.40, landings: Float = 0.58, fall: Float = 0.46
    /// 最後一個鍵落定。
    static let lastLanding = firstLanding + landings

    static func launch(_ along: Float) -> Float { sweep * along - 0.02 }
    static func landing(_ along: Float) -> Float { firstLanding + landings * along }
    /// 結尾的光由最後落定的鍵往回跑，0.2 秒到另一端。
    static func chord(_ along: Float) -> Float { lastLanding + 0.2 * (1 - along) }
    /// 那道光經過之後的亮度 0...1；2.4 秒前淡完。
    static func chordLight(age: Float, along: Float) -> Float {
        let since = age - chord(along)
        return since > 0 ? 1.7 * (1 - exp(-since / 0.045)) * exp(-since / 0.15) * ending(age) : 0
    }
    private static func ending(_ age: Float) -> Float { 1 - smooth(2.22, 2.39, age) }

    /// 螺旋在這一刻、這一欄的相位；黑鍵在對面。
    static func phase(age: Float, along: Float, isBlack: Bool, seed: Float) -> Float {
        2 * .pi * turns * (along - 0.5) - 1.9 * age + 0.6 * exp(-age / 0.5) + (isBlack ? .pi : 0) + 0.9 + 0.5 * seed
    }

    static func pose(age: Float, along: Float, isBlack: Bool, seed: Float) -> Pose {
        let start = launch(along), land = landing(along)
        guard age > start else { return Pose() }
        var pose = Pose()
        if age >= land {
            let since = age - land
            pose.y = 0.42 * abs(sin(since * 19)) * exp(-since / 0.07) * ending(age)
            pose.flash = 0.8 * exp(-since / 0.09) * ending(age) + 0.85 * chordLight(age: age, along: along)
            return pose
        }
        // 往外：猛然彈起、略微衝過頭；回來：越落越快。
        let out = min(1, (age - start) / rise), back = max(0, (age - (land - fall)) / fall)
        let eased = 1 - pow(1 - out, 3) * (1 - 1.6 * out)
        pose.flight = min(1, 1 - pow(1 - out, 3)) * (1 - pow(back, 2.6))
        let reach = eased * (1 - pow(back, 2.6))
        // 起飛與降落都走最近的方向，不會多轉一圈。
        let whole = 2 * Float.pi, now = phase(age: age, along: along, isBlack: isBlack, seed: seed)
        let anchor = phase(age: age < 0.9 ? start + rise : land, along: along, isBlack: isBlack, seed: seed)
        let nearest = now - whole * (anchor / whole).rounded()
        pose.angle = nearest * reach
        let far = SIMD2(axis.x + radius * cos(now), axis.y - (isBlack ? 2.1 : 3.2) + radius * sin(now))
        pose.y = far.x * reach + 1.6 * sin(.pi * min(1, out)) * (1 - back)
        pose.z = far.y * reach
        pose.flash = 1.9 * exp(-(age - start) / 0.13)
        return pose
    }

    static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }
}
