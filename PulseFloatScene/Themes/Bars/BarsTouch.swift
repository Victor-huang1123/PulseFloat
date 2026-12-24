import Foundation
import simd

/// 滑鼠撥動光柱，像撥豎琴：每一柱是一條弦，下端固定在基線、上端固定在視窗之外，手指推彎中段，放開後各自以不同的頻率振動回正
/// （低音長而慢，高音短而快）。柱高是頻譜，永遠不受影響；沒有音樂時手指才把圓珠拉成光柱。位置與彎曲的單位是 pt。
struct BarsTouch {
    /// 一條弦。
    struct Wire: BitwiseCopyable {
        /// 中段想彎到哪裡（往右為正）。
        var bend = TouchSpring()
        /// 真正畫出來的彎曲：撞到隔壁時一起被推開，兩柱之間永遠留著縫。
        var shown: Float = 0
        /// 被碰到的地方有多亮 0...1、在基線上方多高。
        var light: Float = 0, height: Float = 0
        /// 靜音時被拉起的高度，以及帽子停在哪裡（最高柱高的倍數）。
        var rise = TouchSpring()
        var crest: Float = 0, fall: Float = 0
        /// 按下的波走到這裡：抬升、波峰的白熱、拖在後面的光。
        var lift: Float = 0, flash: Float = 0, trail: Float = 0

        var isStill: Bool { bend.isStill && light == 0 && rise.isStill && crest == 0 && lift == 0 && flash == 0 && trail == 0 }
    }

    /// 這一幀的舞台：每個頻段的柱子在哪裡、反應要多大。
    struct Stage {
        /// 最左柱的左緣、每個頻段的間距、整排的寬、基線、最高柱高。
        var left, pitch, width, rail, maxHeight: Float
        /// 相鄰兩個頻段最多可以靠近多少。
        var gap: Float
        /// 線條與動作的倍率（大視窗較大）。
        var unit: Float
        /// 沒有音樂的程度 0...1。
        var silence: Float
        /// 反應的強弱；爆點短片進行中變小。
        var strength: Float
    }

    /// 一次按下：從那裡往兩側傳開的波。
    private struct Strike {
        static let duration: Float = 1
        var x: Float
        var age: Float = 0
        var strength: Float

        /// 波走了多遠（整排寬度的倍數）：一開始很快，越遠越慢。
        var front: Float { 1.08 * (1 - pow(1 - min(1, age / Self.duration), 1.7)) }
    }

    private(set) var wires: [Wire] = []
    private(set) var isActive = false
    /// 視窗往下加速時帽子被留在上面多少（最高柱高的倍數）。
    private(set) var float: Float = 0
    private var strikes: [Strike] = []

    /// 相鄰兩條弦最多擠近多少（間距的倍數）：波長隨速度變長，慢慢劃過時幅度要小，前後兩柱才不會撞在一起。
    private static let slope: Float = 0.5

    mutating func update(_ pointer: PointerField, stage: Stage, dt: Float, caps: inout [BarsCap]) {
        if wires.count != caps.count { wires = [Wire](repeating: Wire(), count: caps.count) }
        let motion = pointer.calm ? 0 : stage.strength
        if pointer.press != nil, strikes.count == 4 { strikes.removeFirst() }
        if let press = pointer.press { strikes.append(Strike(x: press.x, strength: stage.strength)) }
        float = max(0, -pointer.sway.y) * 0.1 * motion
        isActive = pointer.presence > 0 || !strikes.isEmpty || pointer.sway != .zero

        let up = max(0, stage.rail - pointer.position.y), hand = Hand(pointer, unit: stage.unit)
        var index = 0
        while index < wires.count {
            var wire = wires[index]
            let x = stage.left + (Float(index) + 0.5) * stage.pitch, tone = Float(index) / Float(max(1, wires.count - 1))
            let frequency = 4 * pow(2.1, tone), omega = 2 * Float.pi * frequency
            wire.fade(dt)

            // 手指：前方的弦順著移動的方向被推開；停著不動時往兩側讓開一點。
            let touch = hand.touch(x)
            if touch.near > 0.25 { wire.height = up }
            wire.light = max(wire.light, 0.5 * touch.near)
            if hand.crosses(x) {
                // 剛好劃過這條弦：從現在的位置放開，振幅至少有這麼大。
                let reach = min(12 * stage.unit, Self.slope * abs(pointer.velocity.x) / omega) * motion * pointer.presence
                wire.pluck(reach * hand.side, omega: omega)
                wire.light = max(wire.light, (0.4 + 0.6 * pointer.pace) * pointer.presence)
                wire.height = up
                caps[index].toss((0.55 + pointer.pace) * motion.squareRoot() * pointer.presence)
            }

            var lifted = stage.silence * motion * touch.hill * (0.3 + 0.48 * pointer.pace)
            var item = 0
            while item < strikes.count {
                lifted += strike(strikes[item], &wire, &caps[index], x: x, omega: omega, dt: dt, motion: motion, stage: stage)
                item += 1
            }
            let grip = touch.hold * Hand.stiffness, pull = omega * omega + grip
            let target = (grip * touch.push * motion + omega * omega * pointer.sway.x * 11 * stage.unit * motion) / pull
            wire.bend.advance(dt: dt, to: target, frequency: pull.squareRoot() / (2 * .pi),
                              damping: (0.11 * omega + touch.hold * Hand.drag) / pull.squareRoot(), snap: 0.02)
            wire.climb(to: min(0.7, lifted), dt: dt)
            if !wire.isStill { isActive = true }
            wires[index] = wire
            index += 1
        }
        var item = 0
        while item < strikes.count {
            strikes[item].age += dt
            if strikes[item].age >= Strike.duration { strikes.remove(at: item) } else { item += 1 }
        }
        if isActive { separate(gap: stage.gap) }
    }

    /// 被推過來的弦一半自己停住、一半推著隔壁走，像一排珠子；頻譜的每一柱因此永遠分得清楚。
    private mutating func separate(gap: Float) {
        var index = 0, pushed = -Float.infinity
        while index < wires.count {
            pushed = max(wires[index].bend.value, pushed - gap)
            wires[index].shown = pushed
            index += 1
        }
        var held = Float.infinity
        while index > 0 {
            index -= 1
            held = min(wires[index].bend.value, held + gap)
            wires[index].shown = (wires[index].shown + held) / 2
        }
    }

    /// 波這一幀對一條弦做的事；回傳靜音時要把它拉多高。
    private func strike(_ strike: Strike, _ wire: inout Wire, _ cap: inout BarsCap, x: Float, omega: Float, dt: Float, motion: Float, stage: Stage) -> Float {
        guard dt > 0 else { return 0 }
        var next = strike
        next.age += dt
        let away = abs(x - strike.x), before = strike.age == 0 ? -1 : strike.front * stage.width, front = next.front * stage.width
        let power = exp(-away / (0.45 * stage.width)), behind = front - away
        if away > before, away <= front {
            // 往外推；和劃過一樣，波走得慢的時候幅度要小，波前才不會撞上還沒動的那一柱。
            let reach = min(9 * stage.unit * power, 0.8 * Self.slope * (front - max(0, before)) / dt / omega) * min(1, away / (6 * stage.unit))
            wire.pluck((x < strike.x ? -1 : 1) * reach * motion, omega: omega)
            cap.toss(1.7 * power.squareRoot() * motion.squareRoot())
            (wire.flash, wire.trail) = (max(wire.flash, power * strike.strength), max(wire.trail, 0.85 * power * strike.strength))
        }
        let wide = 16 * stage.unit, near = behind / wide
        guard near > -2.5, near < 6 else { return 0 }
        // 波峰抬起柱子，後面越過平衡點再收回。
        let crest = near < 0 ? exp(-near * near) : exp(-0.9 * near) * cos(1.5 * near)
        wire.lift += crest * power * motion
        return stage.silence * motion * 0.5 * power * (near < 0 ? exp(-near * near) : exp(-0.5 * near))
    }

    /// 弦在高度 `y`（pt）彎了中段的幾倍；和 shader 的 `bars_belly` 相同。
    static func belly(_ y: Float, maxHeight: Float) -> Float {
        let t = min(1, max(0, y / (1.2 * maxHeight))), s = t * (1.1 - 0.1 * t)
        return 4 * s * (1 - s)
    }
}

extension BarsTouch.Wire {
    /// 光慢慢散開；看不見之後直接歸零，靜止的畫面才會逐像素相同。
    fileprivate mutating func fade(_ dt: Float) {
        light *= exp(-dt / 0.2)
        flash *= exp(-dt / 0.055)
        trail *= exp(-dt / 0.17)
        lift = 0
        if light < 0.004 { light = 0 }
        if flash < 0.004 { flash = 0 }
        if trail < 0.004 { trail = 0 }
    }

    /// 撥一下，讓它最遠晃到 `reach`；已經晃得更大時不再加，來回劃也不會越晃越大。
    fileprivate mutating func pluck(_ reach: Float, omega: Float) {
        let energy = reach * reach - bend.value * bend.value - bend.velocity * bend.velocity / (omega * omega)
        if energy > 0 { bend.velocity += (reach < 0 ? -1 : 1) * omega * energy.squareRoot() }
    }

    /// 被拉起時很快、放開後慢慢沉回圓珠；帽子在上面多停一下再掉下來。
    fileprivate mutating func climb(to target: Float, dt: Float) {
        // 快慢之間要平滑：突然切換的話，同一幀放開的幾柱會一樣高，排成樓梯。
        rise.advance(dt: dt, to: target, frequency: 1.9 + 5.6 * BarsWave.smooth(-0.04, 0.16, target - rise.value), damping: 0.98, snap: 4e-4)
        rise.value = max(0, rise.value)
        if rise.value >= crest { (crest, fall) = (rise.value, -0.1) } else {
            fall += 2.6 * dt
            crest = max(rise.value, crest - max(0, fall) * dt)
        }
    }
}

/// 這一幀的手指。
private struct Hand {
    /// 手指比弦硬得多：彈性與阻尼（每秒平方、每秒）。
    static let stiffness: Float = 5600, drag: Float = 60

    private let from: Float, to: Float, presence: Float, unit: Float
    /// 往右劃是 1，往左是 -1，停著是 0，中間平滑。
    private let way: Float, lean: Float
    var side: Float { to >= from ? 1 : -1 }

    init(_ pointer: PointerField, unit: Float) {
        (from, to, presence, self.unit) = (pointer.previous.x, pointer.position.x, pointer.presence, unit)
        way = pointer.velocity.x / (abs(pointer.velocity.x) + 90)
        lean = 2 + 7 * pointer.pace
    }

    func crosses(_ x: Float) -> Bool { to > from ? x > from && x <= to : x >= to && x < from }

    /// near 是離手指多近；hold 是手指抓住這條弦的程度、push 要把它推到哪裡；hill 是靜音時拉起的山丘。
    func touch(_ x: Float) -> (near: Float, hold: Float, push: Float, hill: Float) {
        guard presence > 0 else { return (0, 0, 0, 0) }
        let d = (x - to) / (26 * unit), moving = abs(way), ahead = way < 0 ? -d : d
        guard abs(d) < 3 else { return (0, 0, 0, 0) }
        let near = exp(-d * d), front = ahead > 0 ? near : 0
        let hold = moving * front + (1 - moving) * near
        // 讓開：靠近手指的往外移，中央不動。
        let part = 3.4 * unit * d * exp(0.5 - d * d)
        return (near * presence, hold * presence, way * lean * unit * front + (1 - moving) * part, exp(-0.6 * d * d) * presence)
    }
}
