import Foundation

/// 一個正弦成分：頻率（弧度／樣本）、振幅、衰減（每個樣本的對數）、放開之後的衰減。
struct Partial {
    var step: Double, level: Double, decay: Double, damp: Double
}

/// 一次敲擊要發出的聲音。
struct Tone {
    var partials: [Partial] = []
    /// 起音幾個樣本；多久之後改用共同的衰減（取樣音色的循環段），沒有就是無限久。
    var attack = 32, freeze = Int.max, frozen = 0.0
    /// 起音不明顯（弦樂、管風琴的慢起音）。
    var isSoft = false
    var vibrato = 0.0, vibratoStep = 0.0
}

/// 隨機造出來的一件樂器。同一件樂器裡，音色隨琴鍵、力度平滑變化，再加上每個鍵固定的個性。
struct Instrument {
    enum Kind: CaseIterable { case piano, electric, plucked, mallet, harpsichord, synth, bass, sustained, voice }

    let kind: Kind
    private let seed: UInt64
    private var tuning = 0.0, stretch = 0.0, keyTuning = 0.0
    private var stiffTreble = 0.0, stiffBass = 0.0
    private var strikePoint = 0.12, notch = 0.05
    private var slope = 3.0, rolloff = 20.0, rolloffPower = 0.9, rolloffKey = 0.3, touch = 1.0
    private var lowCut = 80.0, lowSlope = 9.0
    private var scatter = 3.0, evenness = 0.0, zone = 1
    private var body = [Double]()
    private var decay = 1.2, decayKey = 0.6, decayHigh = 2_000.0, decayPower = 1.0
    private var fastShare = 0.8, slowRatio = 4.0, detune = 0.8
    private var damper = 0.1, freeze = 0.0
    private var attack = 0.002, gainPower = 1.6, registerTilt = 0.0
    private var knock = [[Float]](), knockLevel = 0.0, releaseLevel = 0.0
    /// 音板自己的低頻共振（赫茲、秒、分貝）：每按一個鍵都一起響，位置固定，聽起來像另外按了一個低音。
    private var board = [(hz: Double, ring: Double, level: Double)](), boardTilt = 0.0
    private var ratios = [Double]()
    /// 這件樂器彈得到的琴鍵。
    let keys: ClosedRange<Int>

    init(_ kind: Kind, _ dice: inout Dice) {
        self.kind = kind
        seed = dice.next()
        tuning = dice.chance(0.12) ? dice.range(-45, 45) : dice.gauss() * 7
        stretch = dice.range(0, 1.6)
        keyTuning = dice.ratio(0.3, 4)
        stiffTreble = dice.gauss() * 0.45 + (dice.chance(0.15) ? -3 : 0)
        stiffBass = dice.gauss() * 0.55
        strikePoint = dice.range(0.06, 0.15)
        notch = dice.ratio(0.03, 0.5)
        slope = dice.range(0, 6)
        rolloff = dice.ratio(3.5, 42)
        rolloffPower = dice.range(0.6, 1.1)
        rolloffKey = dice.range(-0.55, 0.4)
        touch = dice.range(0, 1.6)
        lowCut = dice.ratio(35, 170)
        lowSlope = dice.range(4, 20)
        scatter = dice.range(1.5, 9)
        evenness = dice.chance(0.55) ? dice.range(-4, 9) : 0
        zone = dice.chance(0.5) ? 1 : dice.int(2, 6)
        let bumps = dice.range(1, 5.5)
        for _ in 0..<16 { body.append(dice.gauss() * bumps) }
        decay = dice.ratio(0.35, 3.2)
        decayKey = dice.range(0.35, 0.95)
        decayHigh = dice.ratio(700, 6_000)
        decayPower = dice.range(0.7, 1.5)
        fastShare = dice.range(0.3, 0.96)
        slowRatio = dice.range(1.5, 8)
        detune = dice.chance(0.07) ? dice.range(3, 12) : dice.ratio(0.1, 2.5)
        damper = dice.ratio(0.02, 0.28)
        freeze = dice.chance(0.35) ? dice.ratio(0.12, 1.2) : 0
        attack = dice.ratio(0.0006, 0.007)
        gainPower = dice.range(1, 2.4)
        registerTilt = dice.range(-0.12, 0.12)
        knockLevel = dice.range(-50, -13)
        releaseLevel = dice.range(-60, -32)
        for _ in 0..<4 { knock.append(Self.thump(&dice)) }
        switch kind {
        case .piano, .harpsichord, .synth, .sustained, .voice: keys = 0...87
        case .electric: keys = 7...84
        case .plucked: keys = 7...80
        case .mallet: keys = 15...87
        case .bass: keys = 3...36
        }
        if (kind == .piano && dice.chance(0.85)) || ([.plucked, .mallet, .electric].contains(kind) && dice.chance(0.4)) {
            for _ in 0..<dice.int(2, 8) { board.append((dice.ratio(42, 340), dice.ratio(0.025, 0.5), dice.range(-46, -9))) }
            boardTilt = dice.range(0, 6)
        }
        switch kind {
        case .piano: break
        case .electric:
            rolloff = dice.ratio(25, 70); stiffTreble = -4; stiffBass = -3
            ratios = [dice.range(5.5, 8), dice.range(14, 21)]
        case .plucked, .bass:
            strikePoint = dice.range(0.08, 0.4); slope = dice.range(3, 8); rolloff = dice.ratio(2, 22); lowCut = dice.ratio(25, 80)
            stiffTreble = -3; stiffBass -= 1; fastShare = 1; decay = dice.ratio(0.2, 1.2); damper = dice.ratio(0.01, 0.12)
        case .mallet:
            ratios = dice.pick([[1, 3.93, 9.4], [1, 4, 10.1], [1, 2.76, 5.4, 8.93], [1, 2, 3.02, 4.2], [1, 3, 6.2]]); decay = dice.ratio(0.12, 1.5)
        case .harpsichord:
            slope = dice.range(0, 3); rolloff = dice.ratio(1, 6); touch = 0; gainPower = 0.2; decay = dice.ratio(0.4, 1.5)
        case .synth:
            slope = dice.range(4, 9); rolloff = dice.ratio(0.5, 12); stiffTreble = -9; stiffBass = -9; notch = 1; freeze = dice.chance(0.5) ? 0.15 : 0
        case .sustained, .voice:
            slope = dice.range(3, 9); rolloff = dice.ratio(1, 14); stiffTreble = -9; stiffBass = -9; notch = 1; lowCut = 30
            attack = kind == .voice ? dice.ratio(0.03, 0.15) : dice.ratio(0.003, 0.2); decay = 40; decayHigh = 1e6; fastShare = 1; freeze = 0; damper = dice.ratio(0.03, 0.3)
        }
    }

    /// 琴槌敲到弦、鍵碰到底的悶響：一小段噪音敲響幾個音板共振，低的可以拖到十分之一秒。
    private static func thump(_ dice: inout Dice) -> [Float] {
        let rate = NoteSpectrum.rate, count = Int(dice.ratio(0.03, 0.3) * rate), strike = dice.ratio(0.001, 0.02) * rate
        var out = [Double](repeating: 0, count: count)
        for _ in 0..<dice.int(2, 5) {
            let hz = dice.ratio(45, 2_600), ring = min(dice.ratio(0.004, 0.12), 25 / hz + 0.004) * rate
            let r = exp(-1 / ring), a = 2 * r * cos(2 * .pi * hz / rate), b = -r * r, level = dice.ratio(0.2, 1) * (1 - r)
            var y1 = 0.0, y2 = 0.0
            for i in 0..<count {
                let y = dice.gauss() * exp(-Double(i) / strike) + a * y1 + b * y2
                y2 = y1
                y1 = y
                out[i] += y * level * min(1, Double(count - i) / 200)
            }
        }
        let power = sqrt(out.prefix(480).reduce(0) { $0 + $1 * $1 } / Double(min(480, count)))
        return out.map { Float($0 / max(1e-9, power)) }
    }

    func loudness(_ key: Int, _ velocity: Double) -> Double {
        var own = Dice(seed &+ UInt64(key) &* 77)
        return pow(velocity, gainPower) * amplitude(registerTilt * Double(key - 44) + own.gauss() * 1.3)
    }

    /// 起音雜訊（樣本、振幅）與放開時的雜訊；振幅相對於這個音。
    func noise(_ dice: inout Dice, released: Bool) -> ([Float], Double) {
        guard kind == .piano || kind == .electric || kind == .plucked || kind == .mallet || kind == .harpsichord else { return ([], 0) }
        return (dice.pick(knock), amplitude((released ? releaseLevel : knockLevel) + dice.gauss() * 2.5))
    }

    /// velocity 0...1。
    func tone(_ key: Int, _ velocity: Double, _ dice: inout Dice) -> Tone {
        var tone = Tone()
        // 取樣鋼琴幾個鍵共用一份取樣，個性因此一組一組地變。
        var own = Dice(seed &+ UInt64(key / zone) &* 131), ownKey = Dice(seed &+ UInt64(key) &* 977)
        let rate = NoteSpectrum.rate, octave = Double(key - 48) / 12
        let curve = stretch * (octave > 0 ? octave * octave : -octave * octave * 0.7)
        let f0 = hertz(key) * pow(2, (tuning + curve + ownKey.gauss() * keyTuning) / 1_200)
        let midi = Double(key + 21)
        let stiff = exp(0.0926 * midi - 13.64 + stiffTreble) + exp(-0.0847 * midi - 5.82 + stiffBass)
        let tau = max(0.04, decay * pow(2, -octave * decayKey))
        // 越輕越暗；粗弦的泛音多，低音每千赫掉得通常比中音少。
        let dark = rolloff * pow(2, (0.62 - velocity) * 1.6 * touch) * pow(2, -octave * rolloffKey)
        let share = min(1, max(0, fastShare + own.gauss() * 0.08)), detuned = detune * exp(own.gauss() * 0.5)
        tone.attack = max(4, Int(attack * pow(2, -octave * 0.35) * (1.4 - 0.7 * velocity) * rate))
        tone.isSoft = Double(tone.attack) > 0.022 * rate
        if freeze > 0 {
            tone.freeze = Int(freeze * rate)
            tone.frozen = 1 / (tau * 1.5 * rate)
        }
        let limit = min(7_500, rate * 0.47), harmonic = ratios.isEmpty || kind == .electric
        let count = harmonic ? min(80, Int(limit / f0)) : ratios.count
        guard count > 0 else { return tone }
        var strongest = 0.0, list: [(Double, Double)] = []
        for n in 1...count {
            let order = Double(n), multiple = harmonic ? order * sqrt((1 + stiff * order * order) / (1 + stiff)) : ratios[n - 1], hz = f0 * multiple
            if hz > limit { break }
            var level = -slope * log2(order) - dark * pow(hz / 1_000, rolloffPower) + dark * pow(f0 / 1_000, rolloffPower)
            level += 20 * log10(notch + (1 - notch) * abs(sin(.pi * order * strikePoint)))
            if hz < lowCut { level -= lowSlope * log2(lowCut / hz) }
            if n % 2 == 0 { level += evenness }
            let place = min(14.99, max(0, log2(hz / 27.5) * 1.85)), node = Int(place)
            level += body[node] + (body[node + 1] - body[node]) * (place - Double(node)) + own.gauss() * scatter
            if !harmonic { level = -Double(n - 1) * (6 + 5 * scatter / 7) + own.gauss() * 4 }
            let a = amplitude(level + dice.gauss() * 0.5)
            strongest = max(strongest, a)
            list.append((hz, a))
        }
        if kind == .electric { for (i, ratio) in ratios.enumerated() where f0 * ratio < limit { list.append((f0 * ratio, strongest * amplitude(-14 - 10 * Double(i) + 14 * (velocity - 0.6)))) } }
        // 不論泛音怎麼分配，總能量一樣。
        let norm = 1 / sqrt(max(1e-18, list.reduce(0) { $0 + $1.1 * $1.1 }))
        for (hz, a) in list where a > strongest * 2.5e-4 {
            let fast = 1 / (tau * rate) * (1 + pow(hz / decayHigh, decayPower)) * exp(own.gauss() * 0.35), step = 2 * .pi * hz / rate
            let release = 1 / (damper * pow(2, -octave * 0.4) * rate) * (0.6 + hz / 1_500), damp = key >= 69 && kind == .piano ? fast : release
            let share = min(1, max(0.05, share + own.gauss() * 0.12))
            tone.partials.append(Partial(step: step, level: a * norm * share, decay: fast, damp: damp))
            guard share < 0.98 else { continue }
            // 另外兩根弦各差一點點音高，衰減也慢：聲音先快後慢地變弱，同時一起一伏。
            for side in [1.0, -1] {
                let bend = pow(2, side * detuned * (0.3 + 0.9 * own.unit()) / 1_200), weight = 0.5 + side * (own.unit() - 0.5) * 0.8
                tone.partials.append(Partial(step: step * bend, level: a * norm * (1 - share) * weight, decay: fast / slowRatio * (0.7 + 0.6 * own.unit()), damp: damp))
            }
        }
        for mode in board {
            let level = amplitude(mode.level + boardTilt * octave + ownKey.gauss() * 4 + dice.gauss() * 1.5), fade = 1 / (mode.ring * rate)
            tone.partials.append(Partial(step: 2 * .pi * mode.hz / rate, level: min(1.5, level), decay: fade, damp: fade))
        }
        if kind == .voice || (kind == .sustained && detune > 1) {
            tone.vibrato = dice.range(0.001, kind == .voice ? 0.03 : 0.006)
            tone.vibratoStep = 2 * .pi * dice.range(4, 7) / rate
        }
        return tone
    }
}
