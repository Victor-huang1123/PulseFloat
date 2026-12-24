import Foundation
import PulseFloatCore
import simd

/// 雪夜的時間狀態：燈泡的亮度、風與雪的相位、張力與爆點的亮滅順序、流星。值型別，靜音後 3 秒內全部收斂。
struct SnowMotion {
    /// 相位繞一圈的長度（與 shader 的 64 相同）；所有速率都是整數倍，繞回來沒有接縫。
    private static let cycle: Float = 64
    /// 煙的雜訊不重複，繞回來會換一個形狀，所以好幾小時才繞一圈。
    private static let smokeCycle = 16_384.0
    /// 爆點光環每秒走多遠（設計點），先快後慢。
    private static let ringSpeed: Float = 430
    private static let meteorLife: Float = 0.75

    private(set) var lamps = [Float](repeating: 0, count: SnowLayout.lampCount)
    /// 聖誕樹的燈串由下往上亮到這裡。
    private(set) var fill: Float = 0
    /// 雪的能見度與密度。
    private(set) var air: Float = 0
    private(set) var density: Float = 0
    private(set) var fall: Float = 0
    private(set) var drift: Float = 0
    private(set) var smoke: Double = 0
    private(set) var tension: Float = 0
    /// 爆點那一刻的張力：燈從這個暗度開始被點亮。
    private(set) var held: Float = 0
    private(set) var meteor = BeatPulse()
    private var meteorWait: Float = 0

    var isAtRest: Bool {
        guard air == 0, density == 0, fill == 0, tension == 0, meteor.strength == 0 else { return false }
        var i = 0
        while i < lamps.count {
            if lamps[i] != 0 { return false }
            i += 1
        }
        return true
    }

    mutating func update(frame: SpectrumFrame, beat: BeatField) {
        let step = beat.dt
        var i = 0
        while i < lamps.count {
            // 分析端的尾音永遠不會剛好是 0：看不見的部分直接歸零，才進得了靜止。
            let value = BeatField.resample(frame.values, i, of: lamps.count)
            lamps[i] = approach(lamps[i], value < 2e-3 ? 0 : value, dt: step, attack: 0.012, release: 0.13, snap: 3e-3)
            i += 1
        }
        let loud = beat.activity > 0 ? min(1, 0.35 * beat.level + 0.75 * beat.energy) : 0
        fill = approach(fill, loud < 2e-3 ? 0 : loud, dt: step, attack: 0.05, release: 0.30, snap: 3e-3)
        if beat.dropHit != nil { held = max(tension, beat.tension) }
        tension = approach(tension, beat.dropHit == nil ? beat.tension : 0, dt: step, attack: 0.05, release: beat.dropHit == nil ? 0.10 : 0, snap: 3e-3)
        air = approach(air, beat.activity > 0.02 ? 1 : 0, dt: step, attack: 0.45, release: 0.40, snap: 5e-3)
        density = approach(density, beat.activity > 0.02 ? 0.34 + 0.66 * beat.energy : 0, dt: step, attack: 0.7, release: 0.45, snap: 5e-3)
        // 張力讓風停下來，雪懸在半空。
        let wind = air * max(0, 1 - 1.12 * tension)
        fall = Self.wrap(fall + step * wind * (0.62 + 0.75 * beat.energy))
        drift = Self.wrap(drift + step * wind * (0.35 + 0.65 * beat.energy + 0.8 * beat.bass * beat.bass))
        smoke = (smoke + Double(step * (0.35 + 0.65 * wind))).truncatingRemainder(dividingBy: Self.smokeCycle)

        meteorWait = max(0, meteorWait - step)
        if meteor.strength > 0 {
            meteor.age += step
            if meteor.age >= Self.meteorLife { meteor = BeatPulse() }
        }
        if let hit = beat.snapHit, hit.strength > 0.72, meteorWait == 0, beat.tension < 0.2 {
            meteor = hit
            meteorWait = 3.2
        }
    }

    /// 流星的進度 0...1；沒有時為 −1。打下的那一幀就已經有一小段。
    var meteorProgress: Float { meteor.strength > 0 ? min(1, meteor.age / Self.meteorLife + 0.05) : -1 }

    /// 爆點光環的半徑；沒有時為 −1。
    static func ring(_ beat: BeatField) -> Float {
        guard beat.drop.strength > 0 else { return -1 }
        let t = beat.drop.age + 0.03
        return ringSpeed * t / (1 + 0.28 * t)
    }

    /// 燈還亮著的程度 0...1。order 0 最先熄、1 最後熄；distance 是離星星多遠，爆點時光環到了才亮回來。
    func gate(order: Float, distance: Float, ring: Float) -> Float {
        func alive(_ tension: Float) -> Float {
            let from = 0.06 + 0.80 * order
            return 1 - Self.smooth(from, from + 0.09, tension)
        }
        guard ring >= 0 else { return alive(tension) }
        return max(alive(held), Self.smooth(-4, 14, ring - distance))
    }

    /// 光環剛點亮的那一下比平常更亮，再落回來。
    func flash(distance: Float, ring: Float, strength: Float) -> Float {
        guard ring >= 0, ring > distance else { return 0 }
        return strength * exp(-(ring - distance) / 95)
    }

    /// 大鼓的光沿著聖誕樹往下跑：along 0（頂）…1（底）這一點現在多亮。
    static func cascade(_ beat: BeatField, along: Float) -> Float {
        var sum: Float = 0, i = 0
        while i < beat.kicks.slots.count {
            let hit = beat.kicks.slots[i]
            if hit.strength > 0, hit.age < 0.6 {
                let d = along - front(hit), tail: Float = d > 0 ? 0.05 : 0.20
                sum += hit.strength * hit.strength * exp(-d * d / (tail * tail)) * max(0, 1 - hit.age / 0.6)
            }
            i += 1
        }
        return min(1.5, sum)
    }

    /// 這一下的光跑到樹的哪裡：0 頂…1 底，先快後慢。
    static func front(_ hit: BeatPulse) -> Float {
        let rest = 1 - min(1, (hit.age + 0.035) / 0.44)
        return 1.12 * (1 - rest * rest)
    }

    /// 大鼓讓燈泡串從聖誕樹往兩側彈一下。
    static func swing(_ beat: BeatField, distance: Float) -> Float {
        var sum: Float = 0, i = 0
        while i < beat.kicks.slots.count {
            let hit = beat.kicks.slots[i], t = hit.age + 0.03 - distance / 900
            if hit.strength > 0, t > 0, t < 1 { sum += hit.strength * hit.strength * sin(t * 17) * exp(-t * 4.5) * (1 - t) }
            i += 1
        }
        return sum
    }

    static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    private static func wrap(_ value: Float) -> Float { value >= cycle ? value - cycle : value }
}
