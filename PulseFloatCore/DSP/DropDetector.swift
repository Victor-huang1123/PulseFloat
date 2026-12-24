import Foundation
import simd

/// 聽出歌曲的大段落：節奏抽掉（間奏、鋪陳）之後整個節奏組回來的那一拍，或安靜的前奏之後節奏第一次進來的那一拍，也就是爆點。
///
/// 爆點當下就要判定（等下一拍再確認，畫面就跟不上聲音），所以每一下大鼓都拿來和剛過去的八秒比。
/// 現代歌曲的鋪陳常和副歌一樣大聲，小鼓滾奏與主奏也有低頻，只看音量分不出來；真正不一樣的是「平常那種大鼓的規律停了多久」：
/// 每一下打完後量它 75 Hz 以下有多重，夠重的才算這首歌的大鼓，再看它們停了幾拍、少了幾下，
/// 加上爆點前的空拍、低頻比例與整體音量的跳升，合成一個分數。全部是相對值，與音量無關。
///
/// 太久沒有爆點時門檻逐漸放寬，沒有間奏的歌也會在過門、停頓或換段落後的那一下大鼓觸發；但必須比最近十六秒的每一下都特別，重複的循環不會觸發。
///
/// 值型別，初始化後不配置記憶體；序列使用。同一段音訊不論怎麼切塊，找到的爆點都相同。
public struct DropDetector: Sendable {
    /// 這段樣本裡的判定結果。
    public struct Arc: Sendable, Equatable {
        /// 爆點的強度 0...1；0 表示沒有。
        public var drop: Float = 0
        /// 累積的張力 0...1。
        public var tension: Float = 0

        public init(drop: Float = 0, tension: Float = 0) {
            self.drop = drop
            self.tension = tension
        }
    }

    /// 二階低通（trapezoidal state variable filter）。
    private struct LowPass: Sendable {
        var a1: Float = 0, a2: Float = 0, a3: Float = 0, s1: Float = 0, s2: Float = 0

        init(hz: Double, q: Double, sampleRate: Double) {
            let g = tan(.pi * min(hz, sampleRate * 0.4) / sampleRate), a = 1 / (1 + g * (g + 1 / q))
            (a1, a2, a3) = (Float(a), Float(g * a), Float(g * g * a))
        }

        mutating func process(_ x: Float) -> Float {
            let v3 = x - s2, v1 = a1 * s1 + a2 * v3, v2 = s2 + a2 * s1 + a3 * v3
            s1 = 2 * v1 - s1
            s2 = 2 * v2 - s2
            return v2
        }
    }

    /// 最近八秒，每格 0.125 秒；最新的一格是 slots[now]。
    private struct History: Sendable {
        static let slotSeconds: Float = 0.125
        var slots = SIMD64<Float>(repeating: 0)

        /// 距離上一次達到 value 過了幾秒（最多八秒）。
        func quiet(above value: Float, now: Int) -> Float {
            var back = 0
            while back < 64, slots[(now - back) & 63] < value { back += 1 }
            return Float(back) * Self.slotSeconds
        }

        func count(above value: Float, slots count: Int, now: Int) -> Float {
            var total: Float = 0, back = 0
            while back < count {
                if slots[(now - back) & 63] >= value { total += 1 }
                back += 1
            }
            return total
        }

        func sum(slots count: Int, skipping: Int = 0, now: Int) -> Float {
            var total: Float = 0, back = skipping
            while back < skipping + count {
                total += slots[(now - back) & 63]
                back += 1
            }
            return total
        }
    }

    private static let blockSeconds: Float = 0.005
    private static let blocksPerSlot = 25
    /// 剛過去的這幾格屬於這一下鼓自己，不算進「之前」。
    private static let onsetBlocks = 22
    /// 分數的權重，由標註過的歌擬合；順序見 `features`。依序是大鼓停過之後回來、大鼓一直都在、節奏第一次進場。
    private static let returning = SIMD16<Float>(-5.47, -0.15, 0.88, 0.04, 0.00, 0.00, 2.19, 0.00, 1.01, 3.32, 0.97, -6.42, 1.39, -2.73, 1.32, 4.16)
    private static let continuing = SIMD16<Float>(-6.27, 0.87, 1.64, 1.09, -1.77, 1.06, 0.48, 0.00, -1.71, 0.42, 1.89, -5.21, -0.37, -3.83, 4.10, 5.56)
    private static let entering = SIMD16<Float>(-9.85, -0.40, 1.28, -0.19, 0.00, 0.03, 5.05, 0.00, 0.00, 0.73, 0.96, -0.90, 0.00, -2.26, -0.16, 4.98)
    /// 功率平均與 dB 平均差超過這麼多（÷10）就是說話，不是音樂。
    private static let chatterLimit: Float = 0.5
    /// 剛有過爆點時的門檻（順序同上面三組權重），以及很久沒有爆點之後共用的門檻。
    private static let strictBar: Float = 1.8, continuingBar: Float = 1, entranceBar: Float = 1, relaxedBar: Float = -1.5
    /// 多久沒有爆點開始放寬、多久放到最寬（秒）。
    private static let patience: Float = 26, longest: Float = 80
    /// 爆點之前至少要聽過幾秒音樂。
    private static let shortestIntro: Float = 5
    /// 兩次爆點之間至少隔幾秒。
    private static let cooldown: Float = 8
    /// 幾秒完全沒有聲音就當作換了一首歌。
    private static let songGap: Float = 1.4

    private var deep = LowPass(hz: 75, q: 0.541, sampleRate: 48_000), deeper = LowPass(hz: 75, q: 1.307, sampleRate: 48_000)
    private var low = LowPass(hz: 120, q: 0.541, sampleRate: 48_000), lower = LowPass(hz: 120, q: 1.307, sampleRate: 48_000)
    private var tone = LowPass(hz: 2_500, q: 0.7, sampleRate: 48_000)
    private var blockLength = 240
    private var filled = 0
    /// 還沒滿的這一格：75 Hz 與 120 Hz 以下的峰值、高頻與整體的功率。
    private var part = SIMD4<Float>(repeating: 0)
    /// 最近 32 格的同樣四個值（高頻與整體是 RMS）。
    private var subs = SIMD32<Float>(repeating: 0), lows = SIMD32<Float>(repeating: 0), totals = SIMD32<Float>(repeating: 0), treble = SIMD32<Float>(repeating: 0)
    private var cursor = 0

    /// 之前八秒：整體峰值、高頻峰值、整體與 75 Hz 以下的功率、每一下鼓當下量到的重量、每一下鼓打完後 75 Hz 以下的重量。
    private var peaks = History(), highs = History(), powers = History(), subPowers = History(), punches = History(), bodies = History()
    /// 每格最安靜的瞬間；每格當時的功率平均與 dB 平均差幾 dB。
    private var troughs = History(), spreads = History()
    /// 最近十六秒每一下的分數，每格半秒。
    private var scores = SIMD32<Float>(repeating: -9)
    private var slot = 0, slotFilled = 0, scoreSlot = 0
    private var envelope: Float = 0
    /// 剛打下、還沒打完的一下。
    private var freshPunch: Float = 0, freshScore: Float = -9, freshAge = -1

    /// 這首歌的大鼓平常有多重：當下量到的、打完後 75 Hz 以下的；0 表示還不知道。
    private var usual: Float = 0, usualBody: Float = 0
    /// 這首歌的大鼓平常隔幾秒、四秒裡最多有幾格有它（慢慢忘記），以及上一下是幾秒前。
    private var pace: Float = 1, steadiest: Float = 0, sinceBody: Float = 0
    /// 最近幾秒有幾下夠重的鼓；這首歌已經有過穩定的節奏。
    private var density: Float = 0
    private var hasBeat = false
    /// 節奏離開了幾秒。
    private var away: Float = 0
    private var heard: Float = 0, silent: Float = 0, sinceDrop: Float = 0, loudest: Float = 0
    /// 功率的平均與 dB 的平均：說話一字一頓，兩者差很多；音樂差很少。
    private var meanPower: Float = 0, meanDb: Float = 0
    /// 高頻與整體的快慢兩種平均（dB），用來聽出越來越滿的鋪陳。
    private var brisk = SIMD2<Float>(repeating: -100), calm = SIMD2<Float>(repeating: -100)
    private var build: Float = 0, lag: Float = 0, climb: Float = 0, faint: Float = 0, tension: Float = 0
    private var sampleRate = 48_000.0
    /// 最近聽到的起伏與判斷；`startTape` 之後才有。
    public private(set) var tape: DropTape?

    public init(sampleRate: Double = 48_000) { setSampleRate(sampleRate) }

    /// 從現在起記下聽到的起伏與每一下的判斷。會配置記憶體。
    public mutating func startTape() { tape = DropTape(sampleRate: sampleRate) }

    /// 把記下的起伏重新判斷一次；結果的順序與 `tape.events` 相同。記錄的開頭之前聽過什麼已經不知道，最前面一分鐘左右的分數會和當時不同。
    public static func replay(_ tape: DropTape) -> [DropTape.Verdict] {
        var detector = DropDetector(sampleRate: tape.sampleRate), next = 0
        return tape.events.map { event in
            while next < event.block {
                detector.advance(tape.blocks[next])
                next += 1
            }
            guard event.kick > 0 else {
                detector.reset()
                return DropTape.Verdict()
            }
            (detector.part, detector.filled) = (event.part, event.filled)
            defer { (detector.part, detector.filled) = (.zero, 0) }
            return detector.judge(kick: event.kick)
        }
    }

    /// 取樣率（Hz）改變時清空狀態；非正或非有限值忽略。
    public mutating func setSampleRate(_ rate: Double) {
        guard rate.isFinite, rate > 0 else { return }
        sampleRate = rate
        reset()
        if tape != nil { startTape() }
    }

    /// 回到剛開始聽的狀態。
    public mutating func reset() {
        deep = LowPass(hz: 75, q: 0.541, sampleRate: sampleRate)
        deeper = LowPass(hz: 75, q: 1.307, sampleRate: sampleRate)
        low = LowPass(hz: 120, q: 0.541, sampleRate: sampleRate)
        lower = LowPass(hz: 120, q: 1.307, sampleRate: sampleRate)
        tone = LowPass(hz: 2_500, q: 0.7, sampleRate: sampleRate)
        blockLength = max(1, Int((Double(Self.blockSeconds) * sampleRate).rounded()))
        (filled, part, envelope) = (0, .zero, 0)
        (subs, lows, totals, treble) = (.zero, .zero, .zero, .zero)
        (brisk, calm) = (SIMD2(repeating: -100), SIMD2(repeating: -100))
        tension = 0
        forgetSong()
        tape?.restart()
    }

    /// 換了一首歌：先前的節奏與音量都不再有參考價值。
    private mutating func forgetSong() {
        (peaks, highs, powers, subPowers) = (History(), History(), History(), History())
        (punches, bodies, troughs, spreads) = (History(), History(), History(), History())
        scores = SIMD32(repeating: -9)
        (freshPunch, freshScore, freshAge) = (0, -9, -1)
        (usual, usualBody, pace, steadiest, sinceBody) = (0, 0, 1, 0, 0)
        (density, hasBeat, away, heard, loudest, sinceDrop) = (0, false, 0, 0, 0, 99)
        (meanPower, meanDb, build, lag, climb, faint) = (0, 0, 0, 0, 0, 0)
    }

    /// 接著處理新的單聲道樣本；kick 是同一段樣本裡 `DrumDetector` 偵測到的大鼓。
    public mutating func process(_ samples: UnsafeBufferPointer<Float>, kick: Float) -> Arc {
        var index = 0
        while index < samples.count {
            let x = samples[index].isFinite ? samples[index] : 0
            let high = x - tone.process(x)
            part.x = max(part.x, abs(deeper.process(deep.process(x))))
            part.y = max(part.y, abs(lower.process(low.process(x))))
            part.z += high * high
            part.w += x * x
            filled += 1
            if filled >= blockLength { finishBlock() }
            index += 1
        }
        guard kick > 0 else { return Arc(tension: tension) }
        let verdict = judge(kick: kick)
        tape?.mark(kick: kick, part: part, filled: filled, verdict: verdict)
        return Arc(drop: verdict.drop, tension: tension)
    }

    private static func db(_ amplitude: Float) -> Float { 20 * log10f(max(1e-7, amplitude)) }

    /// 判斷這一下大鼓是不是爆點，並記進這首歌的節奏。
    private mutating func judge(kick: Float) -> DropTape.Verdict {
        // 剛打下的這一刻：最近 9 格加上還沒滿的這一格的峰值，減去最近 28 格的低點。
        var sub = part.x, peak = part.y, floor = Float.infinity, high: Float = 0
        var loud: Float = filled * 2 > blockLength ? (part.w / Float(filled)).squareRoot() : 0
        var back = 1
        while back <= 28 {
            let at = cursor - back
            floor = min(floor, max(lows[at & 31], max(lows[(at - 1) & 31], lows[(at - 2) & 31])))
            if back <= 9 {
                sub = max(sub, subs[at & 31])
                peak = max(peak, lows[at & 31])
                loud = max(loud, totals[at & 31])
                high = max(high, treble[at & 31])
            }
            back += 1
        }
        let punch = max(0, peak - floor)
        guard punch > 1e-6 else { return DropTape.Verdict() }
        let level = usual > 0 ? Self.db(punch / usual) : 12
        let isReturn = hasBeat && steadiest >= 2 && level <= 10
        let input = features(punch: punch, sub: sub, loud: loud, high: high, level: level)
        let isAway = isReturn && input[13] <= 0.25 * input[14]
        let score = (input * (isAway ? Self.returning : isReturn ? Self.continuing : Self.entering)).sum()

        var verdict = DropTape.Verdict(score: score)
        if kick > 0.3, sinceDrop > Self.cooldown, heard > Self.shortestIntro, isReturn ? input[7] > -1.5 : level > 3, input[11] < Self.chatterLimit || !isReturn && level > 11 {
            let eager = min(1, max(0, (min(sinceDrop, heard) - Self.patience) / (Self.longest - Self.patience)))
            // 節奏才停不到三秒（過門、一小節的停頓）：剛有過爆點時不算，隔得越久越可以。
            let isBrief = isReturn && max(input[12], log2f(1 + bodies.quiet(above: usualBody * 0.7, now: slot))) < 2
            // 比平常輕很多的一下是滾奏的一部分，不是整個節奏回來。
            let usualBar = isAway ? Self.strictBar : isReturn ? Self.continuingBar : Self.entranceBar
            let bar = usualBar + max(0, -4 - level) * 0.8 + (isBrief ? 3.5 * (1 - eager) : 0)
            let isSpecial = eager > 0 && isReturn && steadiest > 3 && score > max(scores.max(), freshScore) + 0.5
            verdict.bar = isSpecial ? bar + (Self.relaxedBar - bar) * eager : bar
            if score > verdict.bar { verdict.drop = min(1, 0.8 + 0.06 * max(0, score - bar)) }
        }

        // 記住平常的大鼓：重得多的一下代表之前那些不是這首歌的大鼓，從它重新數起；輕很多的不是大鼓。
        if usual == 0 || level > 4.5 {
            usual = punch
            (density, hasBeat) = (0, false)
        } else if level > 0 {
            usual += (punch - usual) * 0.3
        } else if level > -9 {
            usual += (punch - usual) * 0.03
        }
        if level > -6 { density += 1 }
        if density > 2.8 { hasBeat = true }
        freshPunch = max(freshPunch, punch)
        freshScore = max(freshScore, score)
        freshAge = 0
        if verdict.drop > 0 { (sinceDrop, away, tension, build, climb) = (0, 0, 0, 0, 0) }
        return verdict
    }

    /// 最近三秒裡聲音最連貫的時候，功率平均與 dB 平均差多少（÷10）；爆點前停一拍不會變大，說話一直都大。
    private var chatter: Float {
        var least: Float = 0.9, back = 0
        while back < 24 {
            least = min(least, spreads.slots[(slot - back) & 63] / 10)
            back += 1
        }
        return max(0, least)
    }

    /// 這一下和之前八秒的差別；秒數取對數，dB 除以十，讓各項的份量相近。
    private func features(punch: Float, sub: Float, loud: Float, high: Float, level: Float) -> SIMD16<Float> {
        let tiny = max(1e-6, loudest * 0.003)
        func limit(_ x: Float, _ low: Float, _ high: Float) -> Float { min(high, max(low, x)) }
        func ratio(_ a: Float, _ b: Float) -> Float { Self.db(max(tiny, a)) - Self.db(max(tiny, b)) }
        func span(_ seconds: Float) -> Float { log2f(1 + min(7, seconds)) }
        let known = min(64, max(1, Int(heard / History.slotSeconds))), recent = min(16, known)
        let mean = (powers.sum(slots: recent, now: slot) / Float(recent * Self.blocksPerSlot)).squareRoot()
        let subMean = (subPowers.sum(slots: recent, now: slot) / Float(recent * Self.blocksPerSlot)).squareRoot()
        let longMean = (powers.sum(slots: known, now: slot) / Float(known * Self.blocksPerSlot)).squareRoot()
        var trough = envelope, back = 0
        while back < 6 {
            trough = min(trough, troughs.slots[(slot - back) & 63])
            back += 1
        }
        // 平常那種大鼓停了幾拍：當下的重量與打完後的重量兩種量法取短的。
        let resting = min(punches.quiet(above: punch * 0.7, now: slot), bodies.quiet(above: usualBody * 0.5, now: slot))
        // 多久沒有這麼重的一下、剛才是不是停了一拍；大鼓一直都在時，兩者同時成立才像爆點。
        let alone = span(punches.quiet(above: punch * 0.7, now: slot)), pause = limit(ratio(mean, trough), 0, 12) / 10
        return SIMD16(
            1,
            limit(log2f(max(0.1, resting) / pace), 0, 4),
            span(peaks.quiet(above: loud * 0.92, now: slot)),
            alone * pause,
            limit(bodies.count(above: usualBody * 0.5, slots: 32, now: slot), 0, 8) / 10,
            span(highs.quiet(above: high * 0.8, now: slot)),
            limit(ratio(loud, longMean), 0, 12) / 10,
            limit(Self.db(punch / max(1e-7, loudest)), -20, 0) / 10,
            limit(level, -12, 3) / 10,
            pause,
            limit(ratio(sub, subMean) - ratio(loud, mean), -6, 12) / 10,
            chatter,
            alone,
            limit(bodies.count(above: usualBody * 0.7, slots: 32, now: slot), 0, 8) / 10,
            limit(steadiest, 0, 8) / 10,
            limit(level, 0, 12) / 10
        )
    }

    private mutating func finishBlock() {
        let levels = SIMD4(part.x, part.y, (part.z / Float(blockLength)).squareRoot(), (part.w / Float(blockLength)).squareRoot())
        (part, filled) = (.zero, 0)
        tape?.add(levels)
        advance(levels)
    }

    /// 一格過去了；levels 是這一格 75 Hz 與 120 Hz 以下的峰值、高頻與整體的 RMS。
    private mutating func advance(_ levels: SIMD4<Float>) {
        // 滿 onsetBlocks 的舊格才算「之前」。
        let old = (cursor - Self.onsetBlocks) & 31
        peaks.slots[slot] = max(peaks.slots[slot], totals[old])
        highs.slots[slot] = max(highs.slots[slot], treble[old])
        powers.slots[slot] += totals[old] * totals[old]
        subPowers.slots[slot] += subs[old] * subs[old]
        envelope = max(levels.w, envelope * 0.9)
        troughs.slots[slot] = min(troughs.slots[slot], envelope)
        subs[cursor] = levels.x
        lows[cursor] = levels.y
        treble[cursor] = levels.z
        totals[cursor] = levels.w
        cursor = (cursor + 1) & 31
        if freshAge >= 0 {
            freshAge += 1
            if freshAge >= Self.onsetBlocks { settle() }
        }
        slotFilled += 1
        if slotFilled >= Self.blocksPerSlot { nextSlot() }

        loudest = max(levels.w, loudest * (1 - Self.blockSeconds / 60))
        let isSilent = levels.w < max(2e-6, loudest * 0.0015)
        silent = isSilent ? silent + Self.blockSeconds : 0
        if !isSilent { heard += Self.blockSeconds }
        sinceDrop += Self.blockSeconds
        sinceBody += Self.blockSeconds
        density *= 1 - Self.blockSeconds / 4
        usual *= 1 - Self.blockSeconds / 90
        usualBody *= 1 - Self.blockSeconds / 90
        let audible = max(levels.w, loudest * 0.02)
        let amount = meanPower == 0 ? 1 : Self.blockSeconds / min(5, max(0.3, heard))
        meanPower += (audible * audible - meanPower) * amount
        meanDb += (Self.db(audible) - meanDb) * amount
        if silent > Self.songGap { forgetSong() }
        updateTension(high: Self.db(levels.z), total: Self.db(levels.w))
    }

    /// 一下鼓打完了：量它 75 Hz 以下有多重，夠重的才是這首歌的大鼓。
    private mutating func settle() {
        // 只算這一下多出來的：持續的貝斯與和弦根音在打下之前就已經在響。
        var before = Float.infinity, back = Self.onsetBlocks + 1
        while back <= 29 {
            let at = cursor - back
            before = min(before, max(subs[at & 31], max(subs[(at - 1) & 31], subs[(at - 2) & 31])))
            back += 1
        }
        let body = max(0, subs.max() - before)
        if usualBody > 0, body >= usualBody * 0.5 {
            let longer = log2f(min(12, max(0.1, sinceBody)) / pace)
            pace *= exp2f(longer * (longer > 1.6 ? 0.08 : 0.25))
            sinceBody = 0
        }
        if usualBody == 0 {
            usualBody = body
            sinceBody = 0
        } else if body > usualBody {
            let isHeavier = body > usualBody * 1.3
            usualBody += (body - usualBody) * 0.3
            // 出現更重的鼓：先前數的可能只是貝斯或鋼琴的低音，用新的標準重數。
            if isHeavier {
                steadiest = min(steadiest, bodies.count(above: usualBody * 0.7, slots: 32, now: slot) + 1)
            }
        } else if body > usualBody * 0.35 {
            usualBody += (body - usualBody) * 0.05
        }
        bodies.slots[slot] = max(bodies.slots[slot], body)
        punches.slots[slot] = max(punches.slots[slot], freshPunch)
        scores[scoreSlot] = max(scores[scoreSlot], freshScore)
        (freshPunch, freshScore, freshAge) = (0, -9, -1)
    }

    private mutating func nextSlot() {
        slotFilled = 0
        steadiest = max(steadiest * (1 - History.slotSeconds / 40), bodies.count(above: usualBody * 0.7, slots: 32, now: slot))
        spreads.slots[slot] = 10 * log10f(max(1e-12, meanPower)) - meanDb
        if hasBeat, heard > 6 { followVolume() }
        // 兩秒裡該有的大鼓少了一大半，就是節奏離開了。
        let expected = steadiest / 2, present = bodies.count(above: usualBody * 0.6, slots: 16, now: slot)
        if !hasBeat || expected < 1 || present >= expected * 0.6 {
            away = 0
        } else if away > 0 || present < expected * 0.4 && bodies.quiet(above: usualBody * 0.6, now: slot) > max(1, pace * 2.5) {
            away += History.slotSeconds
        }
        slot = (slot + 1) & 63
        (peaks.slots[slot], highs.slots[slot], powers.slots[slot], subPowers.slots[slot]) = (0, 0, 0, 0)
        (punches.slots[slot], bodies.slots[slot], troughs.slots[slot], spreads.slots[slot]) = (0, 0, .infinity, .infinity)
        if slot & 3 == 0 {
            scoreSlot = (scoreSlot + 1) & 31
            scores[scoreSlot] = -9
        }
    }

    /// 播放器的音量調小了：低頻、高頻與整體變小得一樣多、已經停住，而且大鼓還在。不換算的話，變輕的大鼓會被當成節奏離開。
    /// 把調小之前的記憶換算成現在的音量。
    private mutating func followVolume() {
        func mean(_ count: Int, skipping: Int = 0) -> SIMD3<Float> {
            let scale = 1 / Float(count)
            return SIMD3(Self.db((subPowers.sum(slots: count, skipping: skipping, now: slot) * scale).squareRoot()),
                         Self.db((powers.sum(slots: count, skipping: skipping, now: slot) * scale).squareRoot()),
                         Self.db(highs.sum(slots: count, skipping: skipping, now: slot) * scale))
        }
        // 最近一秒和再往前隔半秒的四秒相比。
        let change = mean(8) - mean(32, skipping: 12), shift = change.sum() / 3
        guard shift < -5, change.max() - change.min() < 3.5, abs((mean(4) - mean(4, skipping: 4)).sum()) < 7.5 else { return }
        let gain = exp2f(shift / 6.02)
        guard bodies.count(above: usualBody * gain * 0.6, slots: 12, now: slot) >= steadiest * 0.225 else { return }
        var back = 8
        while back < 64 {
            let at = (slot - back) & 63
            peaks.slots[at] *= gain
            highs.slots[at] *= gain
            punches.slots[at] *= gain
            bodies.slots[at] *= gain
            troughs.slots[at] *= gain
            powers.slots[at] *= gain * gain
            subPowers.slots[at] *= gain * gain
            back += 1
        }
        (usual, usualBody, loudest) = (usual * gain, usualBody * gain, loudest * gain)
        // 音量的落差混在平均裡看起來像說話，會擋住之後的張力與爆點：從現在的音量、兩秒前的起伏重新算起。
        meanPower = powers.sum(slots: 8, now: slot) / Float(8 * Self.blocksPerSlot)
        meanDb = 10 * log10f(max(1e-12, meanPower)) - spreads.slots[(slot - 16) & 63]
    }

    /// 節奏離開越久越緊；高頻或整體越來越滿（riser、小鼓滾奏）時更快，平靜的間奏慢，太久沒有動靜就放鬆。
    private mutating func updateTension(high: Float, total: Float) {
        let now = SIMD2(high, total)
        if heard < Self.blockSeconds * 1.5 { (brisk, calm) = (now, now) }
        brisk += (now - brisk) * (Self.blockSeconds / 0.6)
        calm += (now - calm) * (Self.blockSeconds / 3.5)
        let lift = (brisk - calm).max() - 1.2, swell = min(1, max(0, lift / 4))
        lag += (lift - lag) * (Self.blockSeconds / 0.5)
        build += (swell - build) * (Self.blockSeconds / 0.5)
        faint = total > Self.db(loudest) - 40 ? 0 : faint + Self.blockSeconds
        // 換段落是一下子變大聲，之後差距只會縮小；差距一直維持好幾秒的才是鋪陳，就算大鼓沒有停也一樣。
        if faint == 0 { climb = min(6, max(0, climb + (lift > 0.6 && lift > lag * 0.95 ? 1 : -1.5) * Self.blockSeconds)) }
        var goal: Float = 0
        if faint > 0 {
            // 爆點前常有一兩拍全停：屏住呼吸，張力不動；再久就是音樂淡出了。
            if faint < 1.2 { goal = tension }
        } else {
            goal = min(0.9, max(0, (climb - 1.5) / 2))
            if away > 0 {
                var waiting = (1 - exp(-away * (1 + 1.6 * build) / 1.5)) * (0.8 + 0.2 * min(1, max(build * 2, (away - 5) / 6)))
                if away > 34 { waiting *= max(0.25, 1 - (away - 34) / 20) }
                goal = max(goal, waiting)
            }
        }
        if goal > 0, faint == 0, chatter > Self.chatterLimit { goal = 0 }
        // 停了那麼久還沒回來就是音樂停了：很快放掉，畫面才來得及靜下來。
        tension += (goal - tension) * (1 - exp(-Self.blockSeconds / (goal > tension ? 0.35 : faint > 0 || heard == 0 ? 0.08 : 0.25)))
        if goal == 0, tension < 0.002 { tension = 0 }
    }
}
