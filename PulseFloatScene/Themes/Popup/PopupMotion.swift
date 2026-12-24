import Foundation
import PulseFloatCore
import simd

/// 阻尼彈簧；用解析解前進，dt 再大也不會發散。
struct PopupSpring {
    var x: Float = 0
    var v: Float = 0

    /// 一步的係數；同一組彈簧共用，不必每片重算。
    struct Step {
        let xx, xv, vx, vv: Float

        /// hertz 是無阻尼頻率，damping 小於 1。
        init(hertz: Float, damping: Float, dt: Float) {
            let w = 2 * Float.pi * hertz, wd = w * (1 - damping * damping).squareRoot()
            let e = exp(-damping * w * dt), c = cos(wd * dt), s = sin(wd * dt)
            xx = e * (c + damping * w / wd * s)
            xv = e * s / wd
            vx = -e * w * w / wd * s
            vv = e * (c - damping * w / wd * s)
        }
    }

    mutating func advance(to target: Float, _ step: Step) {
        let d = x - target
        x = target + d * step.xx + v * step.xv
        v = d * step.vx + v * step.vv
        if abs(x - target) < 6e-4, abs(v) < 0.012 { (x, v) = (target, 0) }
    }
}

/// 小鼓推出來的彈簧片：頂端是一隻紙鳥、紙魚或紙星。
struct PopupJack {
    static let life: Float = 0.78
    static let places: [Float] = [-2.35, 2.15, -0.65, 3.35, -3.75, 0.75]
    var age = PopupJack.life
    var strength: Float = 0
    var seed: Float = 0

    /// 伸出多少 0...1.1：一下子彈到頂、晃兩下、縮回去。
    var reach: Float {
        guard age < Self.life else { return 0 }
        let t = age + 0.022, up = 1 - exp(-t * 17) * cos(t * 21)
        return up * (1 - PopupDrop.smooth(0.44, Self.life, age))
    }
}

/// 立體書的狀態：頻譜紙片、摺平的程度、彈簧片、轉盤。只由音訊推動。
struct PopupMotion {
    private(set) var chapter = PopupChapter.city
    private(set) var previous = PopupChapter.city
    private(set) var levels = [PopupSpring](repeating: PopupSpring(), count: PopupLayout.strips)
    private(set) var jacks = [PopupJack](repeating: PopupJack(), count: PopupJack.places.count)
    /// 張力把世界摺下去的程度 0...1；爆點那一幀歸零，之後由 `PopupDrop.rise` 接手。
    private(set) var fold: Float = 0
    /// 爆點發生時已經摺到哪裡。
    private(set) var foldAtDrop: Float = 0
    /// 音樂在走的程度；慢慢的飄移都乘上它，停下來時回到同一個構圖。
    private(set) var swing: Float = 0
    /// 後方的紙轉盤：每一下重拍轉過兩個褶。
    private(set) var wheel = PopupSpring()
    private var wheelTarget: Float = 0
    /// hi-hat 的閃光落在哪些燙金上。
    private(set) var flashSeed: Float = 0

    var isSettled: Bool {
        guard fold == 0, swing == 0, wheel.v == 0, wheel.x == wheelTarget else { return false }
        var i = 0
        while i < levels.count {
            if levels[i].x != 0 || levels[i].v != 0 { return false }
            i += 1
        }
        i = 0
        while i < jacks.count {
            if jacks[i].age < PopupJack.life { return false }
            i += 1
        }
        return true
    }

    mutating func update(frame: SpectrumFrame, beat: BeatField) {
        let dt = beat.dt
        var i = 0
        if beat.dropHit != nil {
            (previous, chapter) = (chapter, chapter.next)
            foldAtDrop = fold
            fold = 0
            // 舊的一章的彈簧片隨著翻頁收走。
            i = 0
            while i < jacks.count {
                jacks[i].age = PopupJack.life
                i += 1
            }
        }
        fold = approach(fold, beat.tension, dt: dt, attack: 0.10, release: 0.30, snap: 2e-3)
        swing = approach(swing, beat.activity > 0.02 ? 1 : 0, dt: dt, attack: 0.9, release: 0.32, snap: 2e-3)

        let step = PopupSpring.Step(hertz: 5.6, damping: 0.42, dt: dt)
        i = 0
        while i < levels.count {
            let raw = beat.activity > 0 ? BeatField.resample(frame.values, i, of: levels.count) : 0
            levels[i].advance(to: raw > 1e-3 ? raw : 0, step)
            i += 1
        }
        if let hit = beat.kickHit, hit.strength > 0.5 { wheelTarget += 2 * .pi / 20 }
        if wheelTarget > 2 * .pi {
            wheelTarget -= 2 * .pi
            wheel.x -= 2 * .pi
        }
        wheel.advance(to: wheelTarget, PopupSpring.Step(hertz: 3.4, damping: 0.45, dt: dt))

        i = 0
        while i < jacks.count {
            jacks[i].age = min(PopupJack.life, jacks[i].age + dt)
            i += 1
        }
        if let hit = beat.snapHit {
            flashSeed = hit.seed
            // 新的一章立起來之前沒有地方可以彈。
            if beat.drop.strength == 0 || beat.drop.age > 0.7 { launch(hit) }
        }
    }

    /// 重的一下彈出一隻；太密的時候只留燙金的閃光，不搶同一片彈簧。
    private mutating func launch(_ hit: BeatPulse) {
        guard hit.strength > 0.30 else { return }
        var busy = 0, best = -1, i = 0
        let first = Int(hit.seed * Float(jacks.count))
        while i < jacks.count {
            let k = (first + i) % jacks.count
            if jacks[k].age < 0.5 { busy += 1 } else if best < 0, jacks[k].age >= PopupJack.life { best = k }
            i += 1
        }
        guard best >= 0, busy < 3 else { return }
        jacks[best] = PopupJack(age: 0, strength: hit.strength, seed: hit.seed)
    }

    /// 這一層被大鼓震起來的位移 -1...1：打下的那一幀就在最高點，前面的層跳得多、後面的晃得慢。
    /// delay 是離書背較遠的地方晚多少秒才輪到。
    static func bounce(_ beat: BeatField, layer: Int, delay: Float = 0) -> Float {
        let hertz = 3.7 - 0.17 * Float(layer), reach = 1.12 - 0.075 * Float(layer)
        var sum: Float = 0, i = 0
        while i < beat.kicks.slots.count {
            let hit = beat.kicks.slots[i], t = hit.age - delay
            if hit.strength > 0, t >= 0 { sum += hit.strength * hit.strength * exp(-t * 6.2) * cos(2 * .pi * hertz * t) }
            i += 1
        }
        return min(1.3, max(-1.3, sum)) * reach
    }
}
