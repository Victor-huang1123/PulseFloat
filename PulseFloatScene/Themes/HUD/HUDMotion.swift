import PulseFloatCore
import simd

/// 爆點的短片。張力：瀑布停住、壓成一條線，鎖定環往中央合攏。
/// 爆點：線炸開，儀表的零件迎面飛過；鏡頭俯衝進剛才那幾秒的稜線之間，像在峽谷裡飛，途中整個世界轉一圈，
/// 盡頭是同一台儀表——零件一個接一個卡回去。飛到的那一台和平常的這一台完全相同，所以落地時不會跳。
struct HUDMotion {
    /// 儀表的零件；順序也是 shader 裡的層。
    enum Part: Int, CaseIterable {
        case pane, topLeft, topRight, bottomRight, bottomLeft, loudness, pitch, ring, left, right, scale, overlay, lock
    }

    /// 低通過的張力 0...1；爆點那一幀歸零。
    private(set) var tense: Float = 0
    /// 爆點那一刻壓得多緊，從那裡炸開。
    private(set) var coiled: Float = 0
    /// 鎖定環轉了多少（弧度）。
    private(set) var turn: Float = 0
    private(set) var age: Float = -1
    private(set) var power: Float = 1
    private var side: Float = 1

    static let end: Float = 2.3
    var isFilming: Bool { age >= 0 }
    var isActive: Bool { isFilming || tense > 0 }

    mutating func update(_ beat: BeatField) {
        if beat.dropHit != nil {
            // 沒有張力就來的爆點也要先縮一下才炸得開。
            (coiled, tense) = (max(0.55, tense), 0)
            (power, side) = (0.6 + 0.4 * beat.drop.strength, beat.drop.seed < 0.5 ? -1 : 1)
        } else if beat.drop.strength > 0, beat.drop.age < Self.end {
            // 短片還沒演完又開始醞釀：演完再收緊。
            tense = 0
        } else {
            tense = approach(tense, beat.tension, dt: beat.dt, attack: 0.26, release: 0.32, snap: 4e-3)
        }
        age = beat.drop.strength > 0 && beat.drop.age < Self.end ? beat.drop.age : -1
        turn = tense > 0 ? (turn + beat.dt * (0.5 + 5 * tense * tense)).truncatingRemainder(dividingBy: 2 * .pi) : 0
    }

    /// 瀑布的流速：張力與飛行時停住。
    var flow: Float { isFilming ? Self.smooth((age - 1.75) / 0.4) : 1 - Self.smooth(tense * 1.6) }

    // MARK: - 鏡頭

    /// 第二台儀表放在多遠（以 155 pt 高為準）。
    static let loop: Float = 1600
    /// 峽谷有幾列稜線：最後一列剛好在減速之前飛過去。
    static let canyonRows = 44
    /// 往前走了多遠：衝出去、在峽谷裡全速、最後減速停在儀表前。
    var travel: Float {
        guard isFilming else { return 0 }
        return Self.path(age, Self.course)
    }
    private static let course: [(time: Float, value: Float, speed: Float)] = [(0, 0, 700), (0.34, 400, 1050), (1.12, 1090, 830), (1.78, 1600, 0)]

    /// 0 是平常的角度，1 是貼著谷底往前看。
    var dive: Float { isFilming ? Self.smooth(age / 0.32) * (1 - Self.smooth((age - 1.02) / 0.68)) : 0 }
    var canyon: Float { isFilming ? Self.smooth(age / 0.30) : 0 }
    /// 倒掛的峽谷由頭頂降下來：滾轉的時候四面都是稜線。
    var ceiling: Float { isFilming ? Self.smooth((age - 0.36) / 0.42) * (1 - Self.smooth((age - 1.14) / 0.30)) : 0 }
    var roll: Float {
        guard isFilming else { return 0 }
        let u = min(1, max(0, (age - 0.50) / 1.22))
        return side * 2 * .pi * u * u * u * (u * (u * 6 - 15) + 10)
    }
    /// 現在看到的是哪一台。
    var isBeyond: Bool { isFilming && travel > 560 }
    /// 前景玻璃的不透明度：穿過第一台時淡出，離開峽谷後第二台淡入。
    var presence: Float {
        guard isFilming else { return 1 }
        return isBeyond ? Self.smooth((travel - 1180) / 200) : 1 - Self.smooth((travel - 190) / 150)
    }
    /// 壓成一條線的程度。
    var squash: Float { isFilming ? coiled * (1 - Self.smooth((age + 0.03) / 0.20)) : Self.smooth(tense) * 0.96 }
    /// 瀑布的長度倍率：收成一線、炸開時衝過頭。
    var length: Float { isFilming ? 0.04 + 0.96 * Self.settle((age + 0.06) / 0.30) : 1 - 0.96 * Self.smooth(tense * 1.15) }
    var flash: Float { isFilming ? power * exp(-age / 0.10) : 0 }

    // MARK: - 零件

    struct Pose {
        var spin: Float = 0, tilt: Float = 0, push = SIMD3<Float>.zero, alpha: Float = 1, light: Float = 0
        /// 跟著世界（鏡頭）走，還是留在駕駛艙裡。
        var rides = false
    }

    private static let docks: [Float] = [0, 1.38, 1.50, 1.62, 1.74, 1.56, 1.68, 1.80, 1.44, 1.52, 0, 0, 0]

    func pose(_ part: Part) -> Pose {
        var pose = Pose()
        let index = Float(part.rawValue)
        guard isFilming else {
            // 張力：外圈的零件往後退、變暗，把視線讓給中央那條線。
            guard tense > 0 else { return pose }
            let k = Self.smooth(tense)
            switch part {
            case .overlay, .lock, .pane: break
            case .topLeft, .topRight, .bottomLeft, .bottomRight: pose.push.z = -64 * k
            case .ring, .left, .right: pose.push.z = -26 * k
            default: (pose.push.z, pose.alpha) = (-40 * k, 1 - 0.45 * k)
            }
            return pose
        }
        switch part {
        case .overlay, .lock: return pose
        case .pane, .scale:
            pose.rides = true
            pose.alpha = isBeyond ? Self.smooth((travel - 1060) / 280) : 1 - Self.smooth((travel - 120) / 170)
            if part == .pane { pose.light = flash }
            return pose
        default: break
        }
        let start = Self.docks[part.rawValue], back = coiled * -40 * max(0, 1 - age / 0.05)
        if age < 0.5 {
            // 炸開：越來越快地迎面飛過，每個零件自己翻滾。
            let u = (age + 0.03) / 0.44, way: Float = part.rawValue % 2 == 0 ? 1 : -1
            pose.push = SIMD3(0, 0, back + 400 * pow(u, 1.7) * (0.85 + 0.05 * index.truncatingRemainder(dividingBy: 4)))
            pose.spin = way * 0.9 * u * u
            pose.tilt = -way * 0.6 * u * u
            pose.alpha = 1 - Self.smooth((u - 0.62) / 0.36)
            pose.light = flash
            return pose
        }
        // 歸位：從觀眾這一側翻半圈飛回來，衝過頭一點再卡住。
        let u = (age - start) / 0.34
        guard u > 0 else { pose.alpha = 0; return pose }
        let rest = 1 - Self.settle(u), way: Float = part.rawValue % 2 == 0 ? 1 : -1
        pose.push = SIMD3(0, 0, 250 * rest)
        pose.spin = way * .pi * rest * (part == .loudness || part == .pitch ? 0.4 : 1)
        pose.alpha = Self.smooth(u / 0.45)
        pose.light = u > 0.55 ? 1.1 * exp(-(u - 0.55) * 3.2) * max(0, min(1, (Self.end - age) / 0.1)) : 0
        return pose
    }

    // MARK: - 曲線

    static func smooth(_ x: Float) -> Float {
        let t = min(1, max(0, x))
        return t * t * (3 - 2 * t)
    }

    /// 機械式的到位：衝過頭約 8% 再退回來；0 以前是 0、1 以後正好是 1。
    static func settle(_ x: Float) -> Float {
        let u = min(1, max(0, x)) - 1
        return 1 + u * u * (2.4 * u + 1.4)
    }

    /// 經過每個（時刻, 位置, 速度）的平滑路徑；最後一個之後停住。
    static func path(_ t: Float, _ keys: [(time: Float, value: Float, speed: Float)]) -> Float {
        var i = 1
        while i < keys.count {
            let a = keys[i - 1], b = keys[i]
            if t < b.time {
                let d = b.time - a.time, u = max(0, (t - a.time) / d), u2 = u * u, u3 = u2 * u
                return a.value * (2 * u3 - 3 * u2 + 1) + a.speed * d * (u3 - 2 * u2 + u) + b.value * (3 * u2 - 2 * u3) + b.speed * d * (u3 - u2)
            }
            i += 1
        }
        return keys.last?.value ?? 0
    }
}

extension HUDMotion {
    /// 壓成一條線時線在哪個高度。
    func lineHeight(_ layout: HUDLayout) -> Float { layout.size.y * 0.52 }
}
