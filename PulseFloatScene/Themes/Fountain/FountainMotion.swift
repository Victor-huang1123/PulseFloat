import Foundation
import PulseFloatCore
import simd

/// 水舞的時間狀態：每支噴嘴最近一秒的水速、水砲與交叉水弧、張力。值型別，靜音後 3 秒內全部收斂。
///
/// 水的位置不存在這裡：shader 從「τ 秒前離開噴嘴時的速度」直接算出彈道，所以永遠不會累積誤差。
struct FountainMotion {
    static let jetCount = 48
    /// 每支噴嘴記住幾筆水速；`depth * step` 要比最高的水柱落回水面的時間長。
    static let depth = 96
    static let step: Float = 0.01
    /// 重力與滿格的出水速度（設計點／秒）：最高約 121 點，0.4 秒到頂。
    static let gravity: Float = 1512
    static let topSpeed: Float = 605
    /// 場景時鐘繞一圈的長度；shader 裡所有的週期都整除它，繞回來沒有接縫。
    static let clockWrap: Float = 57.6
    /// 一發水砲、一道水弧從離開噴嘴到全部落回水面的時間。
    static let shotLife: Float = 1.05

    struct Shot {
        var x: Float = 0, age: Float = 0, strength: Float = 0, seed: Float = 0
        /// 只有燈光與池面的浪，沒有水柱（爆點的水幕還在空中時）。
        var dry = false
    }

    private(set) var levels = [Float](repeating: 0, count: jetCount)
    /// 水速（`topSpeed` 的倍數）：第 jet 支的第 slot 筆在 `jet * depth + slot`，最新的一筆是 `head`。
    private(set) var history = [Float](repeating: 0, count: jetCount * depth)
    private(set) var head = 0
    /// 最新一筆是多久以前寫的（不到一個 step）。
    private(set) var lag: Float = 0
    private(set) var clock: Float = 0
    private(set) var air: Float = 0
    private(set) var sway: Float = 0
    private(set) var boil: Float = 0
    private(set) var tension: Float = 0
    private(set) var cannons = [Shot](repeating: Shot(), count: 6)
    private(set) var arcs = [Shot](repeating: Shot(), count: 5)
    private var cannonCount = 0
    private var arcWait: Float = 0
    /// 還有幾筆歷史不是 0；歸零之後空中就沒有水了。
    private var wet = 0

    var isAtRest: Bool {
        guard wet == 0, air == 0, boil == 0, sway == 0, tension == 0, arcWait == 0 else { return false }
        return !cannons.contains { $0.strength > 0 } && !arcs.contains { $0.strength > 0 }
    }

    /// 第 index 支噴嘴的位置 −1...1。
    static func place(_ index: Int) -> Float { (Float(index) + 0.5) / Float(jetCount) * 2 - 1 }

    mutating func update(frame: SpectrumFrame, beat: BeatField, amount: Float) {
        // 爆點的最高點時間變慢，整個場景一起慢。
        let step = beat.drop.strength > 0 ? Self.dropClock(beat.drop.age) - Self.dropClock(max(0, beat.drop.age - beat.dt)) : beat.dt
        let flow = beat.drop.strength > 0 && beat.dropHit == nil ? step : beat.dt
        tension = approach(tension, beat.dropHit == nil ? beat.tension : 0, dt: beat.dt, attack: 0.04, release: beat.dropHit == nil ? 0.10 : 0, snap: 3e-3)
        air = approach(air, beat.activity > 0.02 ? 1 : 0, dt: beat.dt, attack: 0.25, release: 0.35, snap: 5e-3)
        let loud = beat.activity > 0.02 ? beat.energy : 0
        sway = approach(sway, loud < 0.01 ? 0 : 0.35 + 0.65 * loud, dt: beat.dt, attack: 0.6, release: 0.40, snap: 5e-3)
        boil = approach(boil, loud < 0.01 ? 0 : min(1, 0.25 + 0.9 * loud), dt: beat.dt, attack: 0.5, release: 0.40, snap: 5e-3)
        updateShots(beat, flow: flow)
        updateLevels(frame, beat: beat, amount: amount)

        if air > 0 || wet > 0 { clock += flow }
        if clock >= Self.clockWrap { clock -= Self.clockWrap }
        lag += flow
        while lag >= Self.step {
            lag -= Self.step
            push()
        }
        if wet == 0 && air == 0 { (lag, clock) = (0, 0) }
    }

    private mutating func push() {
        head = (head + 1) % Self.depth
        var jet = 0, any = false
        while jet < Self.jetCount {
            // 高度正比於水速的平方；開根號之後水柱的高度才是頻段的音量。
            let speed = levels[jet].squareRoot()
            history[jet * Self.depth + head] = speed
            if speed > 0 { any = true }
            jet += 1
        }
        wet = any ? Self.depth : max(0, wet - 1)
    }

    private mutating func updateShots(_ beat: BeatField, flow: Float) {
        var i = 0
        while i < cannons.count {
            if cannons[i].strength > 0 {
                cannons[i].age += flow
                if cannons[i].age >= Self.shotLife { cannons[i] = Shot() }
            }
            i += 1
        }
        i = 0
        while i < arcs.count {
            if arcs[i].strength > 0 {
                arcs[i].age += flow
                if arcs[i].age >= Self.shotLife { arcs[i] = Shot() }
            }
            i += 1
        }
        // 爆點那一下由整排水砲接手；水幕還在空中時，後面幾下只亮燈、起浪。
        let curtain = beat.drop.strength > 0 && beat.drop.age < 1.3, room = curtain ? 1 : 1 - 0.8 * tension
        if let hit = beat.kickHit, hit.strength > 0.12, beat.dropHit == nil {
            let order: [Float] = [0, -0.26, 0.26, -0.50, 0.50]
            let shot = Shot(x: order[cannonCount % order.count], strength: hit.strength * room, seed: hit.seed, dry: curtain)
            if Self.insert(shot, into: &cannons), hit.strength > 0.5 { cannonCount += 1 }
        }
        arcWait = max(0, arcWait - beat.dt)
        if let hit = beat.snapHit, hit.strength > 0.45, arcWait == 0, !curtain, tension < 0.5, beat.dropHit == nil {
            if Self.insert(Shot(strength: hit.strength, seed: hit.seed), into: &arcs) { arcWait = 0.2 }
        }
    }

    /// 只放進空格，或擠掉比較弱又快落完的；空中的大水砲不會忽然消失。
    private static func insert(_ shot: Shot, into slots: inout [Shot]) -> Bool {
        var target = 0, least = Float.infinity, i = 0
        while i < slots.count {
            let weight = slots[i].strength * (1 - slots[i].age / shotLife)
            if weight < least { (least, target) = (weight, i) }
            i += 1
        }
        guard least < 0.12 else { return false }
        slots[target] = shot
        return true
    }

    private mutating func updateLevels(_ frame: SpectrumFrame, beat: BeatField, amount: Float) {
        var jet = 0
        while jet < Self.jetCount {
            let x = Self.place(jet), value = contrast(frame.values, jet)
            // 安靜的頻段也留一點湧泉；大鼓把整排水往上推一把，離水砲越近越高。
            var target = value < 4e-3 ? 0 : 0.035 + 0.66 * value
            if beat.activity > 0.02 { target = max(target, 0.03) }
            if target > 0 { target += beat.kick * beat.kick * 0.13 * min(1.3, amount) * exp(-x * x * 2.2) }
            target *= gate(x, beat: beat)
            // 張力到底時，中央還有一小叢湧泉在顫動。
            if beat.drop.strength == 0, tension > 0.5, abs(x) < 0.12 { target = max(target, (0.075 + 0.03 * beat.wave(9, Double(jet))) * (1 - 5 * abs(x))) }
            // 雨還沒停，中央的新水柱就先竄起來，再落回那個頻段的音量。
            if beat.drop.strength > 0, target > 0 {
                let rise = beat.drop.age - 0.24 * abs(x)
                target = max(target, 0.62 * exp(-x * x * 5) * Self.smooth(1.12, 1.34, rise) * (1 - Self.smooth(1.50, 2.05, rise)) * beat.drop.strength)
            }
            levels[jet] = approach(levels[jet], min(1.06, target), dt: beat.dt, attack: 0.016, release: 0.10, snap: 2e-3)
            jet += 1
        }
    }

    /// 一個頻段減去左右鄰居的平均再放大：密集的編曲也看得出一支一支高低不同的水柱，而不是一道牆。
    private func contrast(_ values: [Float], _ jet: Int) -> Float {
        let own = BeatField.resample(values, jet, of: Self.jetCount)
        guard own > 0 else { return 0 }
        var sum: Float = 0, weight: Float = 0, i = max(0, jet - 4)
        while i <= min(Self.jetCount - 1, jet + 4) {
            sum += BeatField.resample(values, i, of: Self.jetCount)
            weight += 1
            i += 1
        }
        return min(1, max(0, pow(own, 1.4) + 1.6 * (own - sum / weight)))
    }

    /// 噴嘴開多大 0...1：張力由外往內關，爆點之後由中央往兩側重新打開。
    private func gate(_ x: Float, beat: BeatField) -> Float {
        if beat.drop.strength > 0 {
            let from = 1.10 + 0.44 * abs(x)
            return Self.smooth(from, from + 0.32, beat.drop.age)
        }
        return Self.sink(x, tension)
    }

    /// 張力 tension 時，位置 x 的噴嘴與水下燈還開著多少；最中央只剩細小的水泡。
    static func sink(_ x: Float, _ tension: Float) -> Float {
        let from = 0.04 + 0.72 * (1 - abs(x))
        return 1 - smooth(from, from + 0.16, tension)
    }

    /// 爆點的場景時間：到最高點時幾乎停住 0.4 秒，前後都接回正常的速度。
    static func dropClock(_ age: Float) -> Float { age - 0.36 * smooth(0.54, 1.18, age) }

    static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }
}
