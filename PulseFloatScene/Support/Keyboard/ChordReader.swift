import Foundation

/// 從按下的琴鍵聽出現在是什麼和弦。
///
/// 每彈一組音（幾乎同時按下的算一組），就替每一個可能的和弦加減分：和弦裡的音加分，不在裡面的扣分，最低音最重要，旋律的單音只算一點點。
/// 換和弦要先付一次代價，所以分散和弦可以一個音一個音累積，經過音也不會讓名字跳來跳去。
/// 數值由大量隨機的和弦進行挑出來（各種伴奏寫法、旋律、漏聽與多聽的音）。值型別，不配置記憶體。
struct ChordReader {
    /// 一個候選和弦；順序固定，`leads` 與 `starts` 用同一個索引。
    private struct Candidate {
        let root: Int, kind: Chord.Kind
        /// 和弦裡的音、其中特別的音：每個音級一位元。
        let tones: UInt16, colors: UInt16
        let doubt: Float
        func has(_ pitch: Int) -> Bool { tones >> UInt16(pitch) & 1 == 1 }
        func isColor(_ pitch: Int) -> Bool { colors >> UInt16(pitch) & 1 == 1 }
    }

    private struct Strike {
        var key = 0, force: Float = 0
    }

    private static let candidates: [Candidate] = Chord.Kind.allCases.flatMap { kind in
        (0..<12).map { root in
            func mask(_ steps: [Int]) -> UInt16 { steps.reduce(0) { $0 | 1 << UInt16((root + $1) % 12) } }
            return Candidate(root: root, kind: kind, tones: mask(kind.steps), colors: mask(kind.colors), doubt: doubt(kind))
        }
    }

    /// 越少見的種類要越多證據。
    private static func doubt(_ kind: Chord.Kind) -> Float {
        switch kind {
        case .major, .minor: 0
        case .minorSeventh, .seventh: 0.5
        case .majorSeventh, .sus4, .diminished: 0.75
        case .sus2, .diminishedSeventh, .halfDiminished, .augmented, .addNinth: 1.1
        case .sixth, .minorSixth, .seventhSus4: 1.4
        case .power: 0.8
        }
    }

    /// 多久內按下的算同一組、沒有聲音多久之後忘掉（秒）。
    private static let together: Float = 0.04, memory: Float = 1.5
    /// 和聲裡相鄰的兩個音最多差幾個半音；分散著彈時，多久以前的音還算（秒）。
    private static let grip = 5, recent: Float = 0.8
    /// 比這個鍵低的才可能是低音（中央 D 以下）。
    private static let bassLimit = 42
    /// 換和弦的代價；低音也換了時比較小。
    private static let change: Float = 1.15, changeWithBass: Float = 0.7
    /// 最低音、旋律、高音區的份量；不在和弦裡的音扣幾倍。
    private static let bassWeight: Float = 3, tuneWeight: Float = 0.2, highWeight: Float = 0.45, clash: Float = 0.75
    /// 少了根音、少了三度或五度的懷疑：這首歌沒出現過的音加倍，常出現的音只算一點點。
    private static let noRoot: Float = 2, noTone: Float = 0.7, strange: Float = 2, usual: Float = 0.35
    /// 一秒換名字超過這麼多次，彈的是音階或經過句，不是和弦。
    private static let restless: Float = 3
    /// 贏這麼多才換名字。
    private static let margin: Float = 0.5

    private(set) var chord: Chord?
    /// 名字看得到多少 0...1：最近的音大多說得通、名字也不一直換才顯示。
    private(set) var presence: Float = 0

    private var now: Float = 0, silence: Float = 0
    private var group = [Strike](repeating: Strike(), count: 24)
    private var grouped = 0, groupStart: Float = 0
    /// 每個候選目前的分數（最高的是 0），以及它從什麼時候開始算。
    private var leads = [Float](repeating: 0, count: candidates.count), starts = [Float](repeating: 0, count: candidates.count)
    /// 每個音級最後一次在響、最後一次在和聲（不是旋律）裡按下的時刻，以及最近多常出現 0...1。
    private var heard = [Float](repeating: -99, count: 12), harmonic = [Float](repeating: -99, count: 12), common = [Float](repeating: 0, count: 12)
    /// 每個鍵最後一次按下、最後一次當成和聲按下的時刻。
    private var struck = [Float](repeating: -99, count: HeardKeys.count), played = [Float](repeating: -99, count: HeardKeys.count)
    /// 上一組音的時刻、最低音與它最後一次在響的時刻。
    private var judged: Float = -99, bassKey = -1, bassHeard: Float = -99
    /// 現在的名字是哪個候選。
    private var shown = 0
    /// 最近的音有多少說得通 0...1；最近一秒左右換了幾次名字。
    private var fit: Float = 0, churn: Float = 0

    mutating func update(_ keys: [HeardKeys.Key], isPlaying: Bool, dt: Float) {
        silence = isPlaying ? 0 : silence + dt
        presence = approach(presence, isPlaying && chord != nil && fit > 0.5 && churn < Self.restless ? 1 : 0, dt: dt, attack: 0.05, release: 0.25, snap: 0.01)
        guard isPlaying else {
            if silence > Self.memory, presence == 0, now > 0 { self = ChordReader() }
            return
        }
        now += dt
        churn *= exp(-dt)
        listen(keys)
        guard grouped > 0, now - groupStart >= Self.together else { return }
        judge(keys)
        grouped = 0
    }

    private static func pitch(_ key: Int) -> Int { (key + 9) % 12 }

    private mutating func listen(_ keys: [HeardKeys.Key]) {
        var i = 0
        while i < keys.count {
            if keys[i].isDown {
                heard[Self.pitch(i)] = now
                if i == bassKey { bassHeard = now }
            }
            if keys[i].strike > 0, grouped < group.count {
                if grouped == 0 { groupStart = now }
                group[grouped] = Strike(key: i, force: keys[i].strike)
                grouped += 1
                struck[i] = now
            }
            i += 1
        }
    }

    // MARK: - 一組音到齊了

    private mutating func judge(_ keys: [HeardKeys.Key]) {
        judged = now
        var low = group[0].key, i = 1
        while i < grouped { low = min(low, group[i].key); i += 1 }
        // 正在響的音裡最低與最高的。
        var bottom = low, top = low
        i = 0
        while i < keys.count {
            if keys[i].isDown { bottom = min(bottom, i); top = max(top, i) }
            i += 1
        }
        let isBass = low == bottom && low < Self.bassLimit, hasNewBass = isBass && (bassKey < 0 || Self.pitch(low) != Self.pitch(bassKey))
        if isBass, bassKey < 0 || low - bassKey < 8 || now - bassHeard > 0.5 { (bassKey, bassHeard) = (low, now) }
        let weights = weigh(low: low, top: top, isBass: isBass)
        accumulate(weights, root: isBass ? Self.pitch(low) : -1, cost: hasNewBass ? Self.changeWithBass : Self.change)
        name(weights, keys)
    }

    /// 這一組裡每個音級的份量。
    private mutating func weigh(low: Int, top: Int, isBass: Bool) -> SIMD16<Float> {
        var weights = SIMD16<Float>(repeating: 0), i = 0
        while i < grouped {
            let strike = group[i], pitch = Self.pitch(strike.key)
            // 最高的音離和聲很遠，就是旋律；很近的話是同一隻手按的和弦，或是分解和弦的下一個音。
            let isLowest = strike.key == low && isBass, isGripped = isGripped(strike.key)
            let isTune = strike.key == top && strike.key > 38 && !isLowest && !isGripped && !isNearHarmony(strike.key)
            let role = isTune ? Self.tuneWeight : isLowest ? Self.bassWeight : 1
            weights[pitch] = max(weights[pitch], (0.6 + 0.4 * strike.force) * role * (strike.key > 48 && !isGripped ? Self.highWeight : 1))
            if !isTune { (harmonic[pitch], played[strike.key]) = (now, now) }
            i += 1
        }
        i = 0
        while i < 12 {
            common[i] += (weights[i] > 0 ? 0.12 * (1 - common[i]) : 0) - 0.01 * common[i]
            i += 1
        }
        return weights
    }

    /// 和同時按下的另一個音很近：同一隻手按的和弦。
    private func isGripped(_ key: Int) -> Bool {
        var i = 0
        while i < grouped {
            if group[i].key != key, abs(group[i].key - key) <= Self.grip { return true }
            i += 1
        }
        return false
    }

    /// 剛剛才在它下面不遠的地方彈過和聲。
    private func isNearHarmony(_ key: Int) -> Bool {
        var i = max(0, key - Self.grip)
        while i < key {
            if now - played[i] < Self.recent { return true }
            i += 1
        }
        return false
    }

    /// root 是剛彈下的最低音，很可能就是根音；沒有彈低音時是 -1。
    private mutating func accumulate(_ weights: SIMD16<Float>, root: Int, cost: Float) {
        var best = -Float.infinity, i = 0
        while i < leads.count {
            let candidate = Self.candidates[i]
            // 落後太多的，等於從這一組音才換成它。
            if leads[i] < -cost { (leads[i], starts[i]) = (-cost, groupStart - 0.02) }
            var pitch = 0
            while pitch < 12 {
                leads[i] += candidate.has(pitch) ? weights[pitch] : -weights[pitch] * Self.clash
                pitch += 1
            }
            if candidate.root == root { leads[i] += 0.2 }
            best = max(best, leads[i])
            i += 1
        }
        i = 0
        while i < leads.count { leads[i] -= best; i += 1 }
    }

    private mutating func name(_ weights: SIMD16<Float>, _ keys: [HeardKeys.Key]) {
        var best = -Float.infinity, current = -Float.infinity, index = 0, i = 0
        while i < leads.count {
            let score = score(i), candidate = Self.candidates[i]
            if score > best { (best, index) = (score, i) }
            if candidate.root == chord?.root, candidate.kind == chord?.kind { current = score }
            i += 1
        }
        let candidate = Self.candidates[index]
        var inside: Float = 0, known = 0, pitch = 0
        while pitch < 12 {
            if candidate.has(pitch) {
                inside += weights[pitch]
                if judged - heard[pitch] < 2.5 { known += 1 }
            }
            pitch += 1
        }
        let total = max(1e-3, weights.sum())
        fit += (inside / total - fit) * min(1, 0.22 * total)
        // 至少聽到兩個不同的音才說得出是什麼和弦。
        if best > current + Self.margin, known >= 2 {
            chord = Chord(root: candidate.root, kind: candidate.kind, bass: candidate.root)
            shown = index
            churn += 1
        }
        // 這個和弦開始以來最低的音，太久以前的不算。
        let start = max(starts[shown], now - 1.6), isSettled = now - starts[shown] > 0.4
        i = 0
        while i < Self.bassLimit {
            if struck[i] >= start || isSettled && keys[i].isDown {
                chord?.bass = Self.pitch(i)
                return
            }
            i += 1
        }
    }

    /// 累積的分數，減掉種種懷疑：少見的種類、最低音不是根音、該有的音沒有聽到。
    private func score(_ index: Int) -> Float {
        let candidate = Self.candidates[index]
        var score = leads[index] - candidate.doubt, pitch = 0
        if bassKey >= 0 {
            let step = (Self.pitch(bassKey) - candidate.root + 12) % 12
            score -= step == 0 ? 0 : step == 3 || step == 4 || step == 7 ? 0.25 : 0.5
        }
        // 剛換和弦時，其他的音還來不及聽到。
        let trust = 0.35 + 0.65 * Self.ramp(judged - starts[index], 0.1, 0.9)
        while pitch < 12 {
            if candidate.isColor(pitch) {
                // 特別的音要在這個和弦裡、由和聲彈過，而且不能太久以前。
                let isPlayed = harmonic[pitch] >= starts[index]
                score -= isPlayed ? 6 * Self.ramp(judged - heard[pitch], 0.6, 2.2) : 6
            } else if candidate.has(pitch) {
                score -= (pitch == candidate.root ? Self.noRoot : Self.noTone) * Self.ramp(judged - heard[pitch], 0.25, 1.4)
                    * (Self.strange - (Self.strange - Self.usual) * common[pitch]) * trust
            }
            pitch += 1
        }
        return score
    }

    private static func ramp(_ x: Float, _ low: Float, _ high: Float) -> Float { min(1, max(0, (x - low) / (high - low))) }
}
