import Foundation
import PulseFloatCore
import simd

/// 每幀交給 shader 的狀態；與 MSL 的 `RainUniforms` 逐位元相同。
struct RainUniforms: BitwiseCopyable {
    /// 寬高比、對焦 0...1、霧的濃度（張力）0...1、水幕經過的秒數（沒有時為 −1）。
    var stage = SIMD4<Float>(2.6, 0, 0, -1)
    /// 燈的總亮度、全部點亮的程度、靜止時偏暖的程度、霧由四周爬回來的進度。
    var light = SIMD4<Float>.zero
    var warm = SIMD4<Float>.zero
    var night = SIMD4<Float>.zero
    /// 四盞街燈、四輛車的水平位置。
    var street = SIMD4<Float>.zero
    var cars = SIMD4<Float>.zero
    /// 撐傘的人：x（佔寬度的比例）、步伐 −1...1。
    var walker = SIMD4<Float>.zero
    /// 24 柱的高度。
    var levels: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
        = (.zero, .zero, .zero, .zero, .zero, .zero)
}

/// 雨窗的 CPU 狀態：燈光、焦點、霧與玻璃上的水。
struct RainMotion {
    /// 爆點的大場面全長（秒）；要短於 3 秒，中途靜音才來得及停下。
    static let washLength: Float = 2.6

    private(set) var beat = BeatField()
    private(set) var drops: RainDrops
    /// 手指碰過的玻璃；沒有人碰時是 nil。
    private(set) var touch: RainTouch?
    /// 目前視窗的寬高比。
    private(set) var aspect: Float = 2.6
    private var levels = [Float](repeating: 0, count: RainStreet.columns)
    private var street = SIMD4<Float>(repeating: 0.4)
    private var flow: Float = 0
    private var haze: Float = 0
    private var wash: Float = -1
    private var isLampSettled = true

    init() {
        drops = RainDrops(aspect: 2.6)
        var i = 0
        while i < levels.count { levels[i] = Self.restLevel(i); i += 1 }
    }

    var isAtRest: Bool { beat.isAtRest && flow == 0 && haze == 0 && wash < 0 && isLampSettled && !drops.isSettling && touch == nil }

    mutating func resize(aspect: Float) { self.aspect = aspect }

    /// 在 `update` 之後呼叫：手指這一幀做的事。平復之後整個丟掉，和從來沒有人碰過一樣。
    mutating func touch(_ pointer: PointerField, amount: Float) {
        guard touch != nil || !pointer.isIdle else { return }
        var hand = touch ?? RainTouch(aspect: aspect, seed: Int(pointer.position.x * 8) &+ pointer.pressCount)
        touch = nil
        let glass = RainTouch.Glass(aspect: aspect, flow: flow, haze: haze, sheet: wash >= 0 ? Self.edge(wash) : -1, amount: amount)
        hand.update(pointer, glass: glass, rain: &drops, dt: beat.dt)
        if hand.isActive { touch = hand }
    }

    /// 靜止時的天際線：幾扇還亮著的窗，柔和起伏。
    private static func restLevel(_ i: Int) -> Float {
        let x = Float(i)
        return 0.34 + 0.13 * sin(x * 0.9 + 0.6) + 0.09 * sin(x * 2.3 + 1.9)
    }

    private static func spread(_ value: Float, _ mean: Float) -> Float {
        min(1, max(0.05, 0.02 + 0.92 * value + 0.75 * (value - mean)))
    }

    mutating func update(frame: SpectrumFrame, dt rawDT: Double, amount: Float) {
        beat.update(frame: frame, dt: rawDT)
        let dt = beat.dt
        flow = approach(flow, beat.activity > 0.02 ? 1 : 0, dt: dt, attack: 0.25, release: 0.45, snap: 0.01)
        haze = approach(haze, beat.tension, dt: dt, attack: 0.12, release: 0.10, snap: 0.004)
        let isLive = beat.activity > 0.02
        isLampSettled = true
        // 以平均為準拉開高低差：滿載的歌整排都亮時，仍看得出頻譜的輪廓。
        var mean: Float = 0
        var i = 0
        while i < levels.count { mean += BeatField.resample(frame.values, i, of: levels.count); i += 1 }
        mean /= Float(levels.count)
        i = 0
        while i < levels.count {
            // 很小聲時回到靜止的天際線，音樂淡出不會先整排熄掉再亮起來。
            let quiet = Self.restLevel(i) * max(0, 1 - beat.level * 2.5)
            let target = isLive ? max(quiet, Self.spread(BeatField.resample(frame.values, i, of: levels.count), mean)) : Self.restLevel(i)
            levels[i] = approach(levels[i], target, dt: dt, attack: 0.030, release: isLive ? 0.16 : 0.4, snap: 2e-3)
            if levels[i] != target { isLampSettled = false }
            i += 1
        }
        i = 0
        while i < RainStreet.streetLamps {
            // 每盞街燈聽不同的低頻，一起被大鼓點亮。
            let low = BeatField.sample(frame.values, at: 0.01 + 0.05 * Float(i))
            let target = isLive ? 0.10 + 0.30 * low * low + 1.7 * amount * beat.kick * beat.kick : 0.42
            street[i] = approach(street[i], target, dt: dt, attack: 0, release: isLive ? 0.09 : 0.4, snap: 2e-3)
            if street[i] != target { isLampSettled = false }
            i += 1
        }

        if beat.dropHit != nil { wash = 0 } else if wash >= 0 {
            wash += dt
            if wash >= Self.washLength { wash = -1 }
        }
        if let hit = beat.kickHit { drops.kick(hit.strength) }
        if let hit = beat.snapHit, wash < 0 || wash > 0.4 { drops.snap(hit.strength, treble: beat.treble, amount: amount) }
        // 屏息時水也幾乎停住。
        drops.update(aspect: aspect, dt: dt, flow: flow * (1 - 0.75 * haze), energy: beat.energy, kicks: beat.kicks, amount: amount)
        if wash >= 0 {
            let edge = Self.edge(wash)
            if edge < 1.3 { drops.wash(above: edge) }
            drops.resettle(min(1, max(0, (wash - 0.85) / 1.45)))
        } else if beat.drop.strength == 0 {
            drops.resettle(1)
        }
    }

    /// 水幕下緣的高度（MSL 有同樣的式子）；打下的那一幀已經進到畫面裡。
    static func edge(_ age: Float) -> Float { 0.13 + 1.35 * pow(age / 0.27, 1.25) }

    private func cars() -> SIMD4<Float> {
        var cars = SIMD4<Float>.zero
        var i = 0
        while i < RainStreet.cars {
            let isAway = i % 2 == 0
            let turn = Float(beat.angle(isAway ? 0.30 : 0.38) / (2 * .pi)) + 0.13 + Float(i) * 0.31
            let p = turn - turn.rounded(.down)
            cars[i] = (isAway ? p : 1 - p) * (aspect + 0.7) - 0.35
            i += 1
        }
        return cars
    }

    func uniforms(street scene: RainStreet) -> RainUniforms {
        var u = RainUniforms()
        var focus: Float = 0, allOn: Float = 0, regrow: Float = 1
        if wash >= 0 {
            focus = Self.ramp(wash, 0.02, 0.62) * (1 - Self.ramp(wash, 1.55, Self.washLength))
            allOn = Self.ramp(wash, -0.06, 0.16) * (1 - Self.ramp(wash, 1.1, 2.3))
            regrow = min(1, max(0, (wash - 1.35) / (Self.washLength - 1.35)))
        }
        u.stage = SIMD4(aspect, focus, haze, wash)
        u.light = SIMD4((0.55 + 0.45 * flow) * (1 - 0.35 * haze), allOn, 1 - flow, regrow)
        u.warm = SIMD4(scene.warm, 1)
        u.night = SIMD4(scene.night, 1)
        u.street = street
        u.cars = cars()
        u.walker = SIMD4(0.52 + 0.27 * beat.wave(0.045, 0.4), beat.wave(4.2), 0, 0)
        func pack(_ i: Int) -> SIMD4<Float> { SIMD4(levels[i], levels[i + 1], levels[i + 2], levels[i + 3]) }
        u.levels = (pack(0), pack(4), pack(8), pack(12), pack(16), pack(20))
        return u
    }

    private static func ramp(_ x: Float, _ a: Float, _ b: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }
}
