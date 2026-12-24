import Foundation

/// 一次按鍵：秒、琴鍵 0...87、力度 0...1。
struct Press {
    var on: Double, off: Double, key: Int, velocity: Double
}

/// 亂數作曲：各種鋼琴寫法的隨機但像音樂的音符。
struct Composer {
    enum Style: CaseIterable { case melody, scales, blocks, broken, stride, pop, arpeggio, trill, repeats, octaves, scattered, sparse, hymn }

    private(set) var presses: [Press] = []
    /// 踏板踩下與放開的時刻。
    private(set) var pedals: [(Double, Double)] = []
    private var dice: Dice
    private let reach: ClosedRange<Int>
    private var root = 39, degrees = [0, 2, 4, 5, 7, 9, 11]
    private var beat = 0.5, jitter = 0.005, spread = 0.01, force = 0.6, unevenness = 0.08
    private var usesPedal = false

    init(seed: UInt64, keys: ClosedRange<Int>) {
        dice = Dice(seed)
        reach = keys
    }

    /// 從 start 寫到 end；style 是 nil 時隨機換寫法。
    mutating func write(from start: Double, to end: Double, style: Style? = nil) {
        jitter = dice.chance(0.3) ? 0 : dice.range(0.001, 0.014)
        spread = dice.chance(0.4) ? 0.002 : dice.ratio(0.004, 0.045)
        force = dice.range(0.3, 0.9)
        unevenness = dice.range(0.02, 0.15)
        var time = start
        while time < end - 0.2 {
            let stop = style == nil && dice.chance(0.6) ? min(end, time + dice.range(3, 8)) : end
            root = 39 + dice.int(-6, 6)
            degrees = dice.pick([[0, 2, 4, 5, 7, 9, 11], [0, 2, 3, 5, 7, 8, 10], [0, 2, 3, 5, 7, 8, 11], [0, 2, 4, 6, 7, 9, 11], [0, 1, 4, 5, 7, 8, 10]])
            beat = dice.ratio(0.32, 0.95)
            usesPedal = dice.chance(0.45)
            section(style ?? dice.pick(Self.common), time, stop)
            time = stop
        }
        settle(end)
    }

    /// 出現的比例。
    private static let common: [Style] = [.melody, .scales, .blocks, .blocks, .blocks, .blocks, .broken, .broken, .stride, .pop, .pop, .pop, .pop,
                                          .arpeggio, .arpeggio, .arpeggio, .trill, .repeats, .octaves, .scattered, .scattered, .sparse, .hymn, .hymn]

    private func note(_ degree: Int) -> Int {
        let octave = Int((Double(degree) / 7).rounded(.down))
        return root + octave * 12 + degrees[degree - octave * 7]
    }

    private mutating func press(_ at: Double, _ length: Double, _ key: Int, _ accent: Double = 1) {
        guard reach.contains(key), key >= 0, key < 88 else { return }
        let on = max(0.02, at + dice.gauss() * jitter), velocity = min(1, max(0.08, force * accent + dice.gauss() * unevenness))
        presses.append(Press(on: on, off: on + max(0.03, length), key: key, velocity: velocity))
    }

    private mutating func chord(_ at: Double, _ length: Double, _ keys: [Int], _ accent: Double = 1) {
        let step = dice.chance(0.12) ? dice.range(0.015, 0.05) : 0
        for (i, key) in Set(keys).sorted().enumerated() { press(at + Double(i) * step + dice.unit() * spread, length, key, accent) }
    }

    /// 旋律：走級進，偶爾跳；八度或三六度重疊。
    private mutating func tune(_ start: Double, _ end: Double, center: Int, rhythm: [Double], double: Int? = nil, accent: Double = 1.15) {
        var place = center + dice.int(-3, 3), time = start
        let tie = dice.range(0.5, 1.08)
        while time < end - 0.05 {
            let length = dice.pick(rhythm) * beat
            if !dice.chance(0.08) {
                press(time, length * tie, note(place), accent)
                if let double { press(time, length * tie, note(place + double), accent * 0.9) }
            }
            time += length
            place += dice.chance(0.2) ? dice.int(-5, 5) : dice.int(-2, 2)
            if abs(place - center) > 8 { place = center + dice.int(-3, 3) }
        }
    }

    private mutating func section(_ style: Style, _ start: Double, _ end: Double) {
        let melody = 7 + dice.int(-1, 5), withTune = dice.chance(0.65), bars = beat * Double(dice.pick([2, 3, 4, 4]))
        var time = start
        switch style {
        case .melody: tune(start, end, center: dice.int(-6, 16), rhythm: dice.pick([[1, 1, 2], [0.5, 0.5, 1], [0.5, 0.25, 0.25]]), double: dice.chance(0.2) ? dice.pick([-2, -5, 2]) : nil)
        case .octaves: tune(start, end, center: dice.int(-14, 12), rhythm: dice.pick([[1, 0.5], [0.5, 0.5, 1]]), double: dice.pick([7, -7, 7, 14]))
            if withTune { harmony(start, end, bars) { me, at, c in me.chord(at, bars * 0.9, [me.note(c), me.note(c + 2), me.note(c + 4)], 0.8) } }
        case .scales:
            let step = dice.ratio(0.065, 0.22), both = dice.pick([nil, 7, 14, 9, -7]), hold = dice.range(0.7, 1.5)
            var place = dice.int(-14, 10), way = dice.chance(0.5) ? 1 : -1
            let chromatic = dice.chance(0.2)
            while time < end - 0.05 {
                let key = chromatic ? root + place : note(place)
                press(time, step * hold, key)
                if let both { press(time, step * hold, chromatic ? key + 12 : note(place + both), 0.9) }
                place += way
                if place > 18 || place < -18 || dice.chance(0.05) { way = -way; place += 2 * way }
                time += step
            }
        case .blocks, .hymn:
            let every = style == .hymn ? beat : dice.pick([bars, bars / 2, beat]), hold = dice.range(0.4, 1.02)
            harmony(start, end, every) { me, at, c in
                let size = me.dice.int(3, 5), inversion = me.dice.int(0, 2), base = c - me.dice.pick([0, 7, 7])
                var keys = (0..<size).map { me.note(base + [0, 2, 4, 7, 9, 11, 14][$0 + inversion]) }
                if style == .hymn { keys = [me.note(c - 14), me.note(c - 7 + me.dice.pick([2, 4])), me.note(c + me.dice.pick([0, 2])), me.note(c + me.dice.pick([4, 7, 9]))] }
                if me.dice.chance(0.25) { keys.append(me.note(base + 6)) }
                if me.dice.chance(0.4) { keys = Dictionary(grouping: keys) { $0 % 12 }.values.compactMap { $0.min() }.sorted() }
                me.chord(at, every * hold, keys)
                if style == .blocks, me.dice.chance(0.6) { me.chord(at, every * hold, me.dice.chance(0.4) ? [me.note(c - 14), me.note(c - 21)] : [me.note(c - 14)], 1.05) }
            }
            if withTune, style == .blocks { tune(start, end, center: melody + 3, rhythm: [1, 0.5, 0.5]) }
        case .broken:
            let shape = dice.pick([[0, 4, 2, 4], [0, 2, 4, 2], [0, 4, 7, 4], [0, 2, 4, 7]]), step = beat / Double(dice.pick([2, 2, 3, 4])), low = dice.pick([0, 7, 7, 14]), hold = dice.range(0.6, 1.6)
            harmony(start, end, bars) { me, at, c in
                var t = at, i = 0
                while t < min(end, at + bars) - 0.01 { me.press(t, step * hold, me.note(c - low + shape[i % shape.count]), 0.85); t += step; i += 1 }
            }
            if withTune { tune(start, end, center: melody, rhythm: [1, 1, 0.5], double: dice.chance(0.15) ? 7 : nil) }
        case .stride:
            harmony(start, end, bars) { me, at, c in
                var t = at, i = 0
                while t < min(end, at + bars) - 0.01 {
                    if i % 2 == 0 { me.chord(t, me.beat * 0.6, me.dice.chance(0.4) ? [me.note(c - 14), me.note(c - 21)] : [me.note(c - (i % 4 == 0 ? 14 : 10))]) } else { me.chord(t, me.beat * 0.4, [0, 2, 4].map { me.note(c - 7 + $0) }, 0.8) }
                    t += me.beat / 2
                    i += 1
                }
            }
            if withTune { tune(start, end, center: melody + 2, rhythm: [0.5, 0.5, 0.25]) }
        case .pop:
            let pulse = beat / Double(dice.pick([1, 1, 2])), hold = dice.range(0.4, 1), low = dice.pick([0, 0, 7])
            harmony(start, end, bars) { me, at, c in
                me.chord(at, bars * 0.97, me.dice.chance(0.6) ? [me.note(c - 14), me.note(c - 7)] : [me.note(c - 14)])
                var t = at
                let voicing = me.dice.pick([[0, 2, 4], [2, 4, 7], [4, 7, 9], [2, 4, 6, 8], [0, 4, 7], [0, 2, 4, 7]])
                while t < min(end, at + bars) - 0.01 {
                    if !me.dice.chance(0.08) { me.chord(t, pulse * hold, voicing.map { me.note(c - low + $0) }, 0.8) }
                    t += pulse
                }
            }
            if withTune { tune(start, end, center: melody, rhythm: dice.pick([[0.5], [0.5, 1], [0.25, 0.5]])) }
        case .arpeggio:
            let step = dice.ratio(0.06, 0.19), width = dice.int(4, 9), shape = [0, 4, 7, 9, 11, 14, 16, 18, 21], hold = dice.chance(0.5) ? dice.range(0.7, 1.4) : dice.range(2, 8), low = dice.pick([14, 14, 7, 21])
            harmony(start, end, bars) { me, at, c in
                var t = at, i = 0
                while t < min(end, at + bars) - 0.01 {
                    let turn = i % (2 * width - 2), place = turn < width ? turn : 2 * width - 2 - turn
                    me.press(t, step * hold, me.note(c - low + shape[place]), 0.85)
                    t += step
                    i += 1
                }
            }
            if withTune { tune(start, end, center: melody + 1, rhythm: [1, 0.5, 2]) }
        case .trill:
            while time < end - 0.3 {
                let step = dice.ratio(0.055, 0.13), low = note(dice.int(-12, 14)), other = low + dice.pick([1, 2, 2, 3, 4, 7, 12, 12]), until = min(end, time + dice.range(0.6, 2.5))
                var i = 0
                while time < until { press(time, step * 1.05, i % 2 == 0 ? low : other); time += step; i += 1 }
                time += dice.range(0, 0.5)
            }
        case .repeats:
            while time < end - 0.3 {
                let step = dice.ratio(0.085, 0.4), size = dice.pick([1, 1, 2, 3, 4]), base = dice.int(-14, 12), hold = dice.range(0.3, 0.97)
                let keys = (0..<size).map { note(base + [0, 2, 4, 7][$0]) }, until = min(end, time + dice.range(0.8, 3))
                // 偶爾少一下、彈完停一停：放開的聲音後面不一定有下一下。
                while time < until {
                    if !dice.chance(0.12) { chord(time, step * hold, keys) }
                    time += step
                }
                if dice.chance(0.5) { time += dice.range(0.1, 1) }
            }
        case .scattered:
            // 不照音階、不照拍子：網路不能只靠「像不像音樂」來猜。同時響的音平均不超過五、六個。
            let rate = dice.ratio(1.5, 11), hold = min(dice.ratio(0.08, 1.5), 5 / rate), span = dice.chance(0.5) ? (0, 87) : (dice.int(5, 40), dice.int(45, 87))
            while time < end { press(time, hold * dice.ratio(0.4, 2.5), dice.int(span.0, span.1)); time += dice.chance(0.25) ? dice.range(0, 0.02) : -log(max(1e-6, dice.unit())) / rate }
        case .sparse:
            while time < end - 0.2 { chord(time, dice.ratio(0.08, 2.5), dice.chance(0.6) ? [dice.int(0, 87)] : [dice.int(0, 60), dice.int(20, 87)], dice.range(0.5, 1.4)); time += dice.ratio(0.3, 2.2) }
        }
        if usesPedal {
            var t = start
            let every = dice.chance(0.8) ? bars : bars * 2, late = dice.range(0, 0.12)
            while t < end { pedals.append((t + late, min(end, t + every) + late - 0.03)); t += every }
        }
    }

    /// 每隔一段換一個和弦。
    private mutating func harmony(_ start: Double, _ end: Double, _ every: Double, _ body: (inout Composer, Double, Int) -> Void) {
        var time = start
        while time < end - 0.05 {
            body(&self, time, dice.pick([0, 0, 1, 2, 3, 3, 4, 4, 5, 5, 6]) - dice.pick([0, 0, 7]))
            time += every
        }
    }

    /// 同一個鍵不可能在 60 毫秒內按兩次；重彈之前要先放開。
    private mutating func settle(_ end: Double) {
        presses.sort { $0.on < $1.on }
        var last = [Int](repeating: -1, count: 88), kept: [Press] = []
        for press in presses where press.on < end {
            if last[press.key] >= 0 {
                let i = last[press.key]
                if press.on - kept[i].on < 0.06 { continue }
                kept[i].off = min(kept[i].off, press.on - 0.008)
            }
            last[press.key] = kept.count
            kept.append(press)
        }
        presses = kept
    }
}
