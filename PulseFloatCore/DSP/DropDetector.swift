import Foundation
import simd

/// 聽出歌曲的大段落：節奏抽掉（間奏、鋪陳）之後整個節奏組回來的那一拍，或安靜的前奏之後節奏第一次進來的那一拍，也就是爆點。
///
/// 爆點當下就要判定（等下一拍再確認，畫面就跟不上聲音），所以每一下大鼓都拿來和剛過去的四秒比：
/// 這四秒裡沒有同樣重的低頻打擊、低頻與整體都明顯更小，而且夠重的鼓以前就是這首歌的節奏（回來），或這首歌還沒有過節奏（進場）。
/// 全部是相對值，與音量無關。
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

    /// 兩級單極低通。
    private struct LowPass: Sendable {
        var amount: Float = 0, first: Float = 0, second: Float = 0

        init(hz: Double, sampleRate: Double) { amount = Float(1 - exp(-2 * Double.pi * hz / sampleRate)) }

        mutating func process(_ x: Float) -> Float {
            first += (x - first) * amount
            second += (first - second) * amount
            return second
        }
    }

    /// 最近約四秒的最大值或總和，每格 0.25 秒。
    private struct Window: Sendable {
        var slots = SIMD16<Float>(repeating: 0)
        var peak: Float { slots.max() }
    }

    private static let blockSeconds: Float = 0.01
    private static let blocksPerSlot = 25
    /// 剛過去的這幾格屬於這一下鼓自己，不算進「之前的四秒」。
    private static let onsetBlocks = 11
    /// 第一次進場之前至少要聽過幾秒音樂。
    private static let shortestIntro: Float = 5
    /// 兩種爆點的分數門檻：寧可漏掉，不要亂叫。
    private static let entranceBar: Float = 1.26, returnBar: Float = 1.65
    /// 兩次爆點之間至少隔幾秒。
    private static let cooldown: Float = 8
    /// 幾秒完全沒有聲音就當作換了一首歌。
    private static let songGap: Float = 1.4

    private var low = LowPass(hz: 120, sampleRate: 48_000), high = LowPass(hz: 2_500, sampleRate: 48_000)
    private var blockLength = 480
    private var filled = 0
    private var power = SIMD3<Float>(repeating: 0)
    /// 最近 16 格的低頻、整體振幅（RMS）。
    private var lows = SIMD16<Float>(repeating: 0), totals = SIMD16<Float>(repeating: 0)
    private var cursor = 0
    /// 之前四秒的低頻峰值、整體峰值、整體功率與最重的一下鼓。
    private var lowPeaks = Window(), totalPeaks = Window(), totalPowers = Window(), punches = Window()
    private var slot = 0, slotFilled = 0
    /// 還沒滿 `onsetBlocks` 的鼓，之後才放進 `punches`。
    private var freshPunch: Float = 0, freshAge = 0

    /// 這首歌的大鼓平常有多重（低頻往上跳的振幅）；0 表示還不知道。
    private var usual: Float = 0
    /// 最近幾秒有幾下夠重的鼓（慢慢忘記）。
    private var density: Float = 0
    /// 這首歌已經有過穩定的節奏。
    private var hasBeat = false
    /// 這首歌最重的節奏段落裡的大鼓，忘得很慢；以及最近一次聽到這麼重的鼓是幾秒前。
    private var fullest: Float = 0, sinceFullest: Float = 0
    /// 節奏離開了幾秒。
    private var away: Float = 0
    private var heard: Float = 0, silent: Float = 0, sinceDrop: Float = 99
    private var loudest: Float = 0
    /// 高頻與整體的快慢兩種平均（dB），用來聽出越來越滿的鋪陳。
    private var brisk = SIMD2<Float>(repeating: -100), calm = SIMD2<Float>(repeating: -100)
    private var build: Float = 0
    /// 越來越滿持續了幾秒；停下來很快就忘。
    private var building: Float = 0
    /// 幾乎沒有聲音持續了幾秒。
    private var faint: Float = 0
    private var tension: Float = 0
    private var sampleRate = 48_000.0

    public init(sampleRate: Double = 48_000) { setSampleRate(sampleRate) }

    /// 取樣率（Hz）改變時清空狀態；非正或非有限值忽略。
    public mutating func setSampleRate(_ rate: Double) {
        guard rate.isFinite, rate > 0 else { return }
        sampleRate = rate
        reset()
    }

    /// 回到剛開始聽的狀態。
    public mutating func reset() {
        low = LowPass(hz: 120, sampleRate: sampleRate)
        high = LowPass(hz: min(2_500, sampleRate * 0.2), sampleRate: sampleRate)
        blockLength = max(1, Int((Double(Self.blockSeconds) * sampleRate).rounded()))
        filled = 0
        power = .zero
        (lows, totals) = (.zero, .zero)
        (brisk, calm) = (SIMD2(repeating: -100), SIMD2(repeating: -100))
        (sinceDrop, tension) = (99, 0)
        forgetSong()
    }

    /// 換了一首歌：先前的節奏與音量都不再有參考價值。
    private mutating func forgetSong() {
        (lowPeaks, totalPeaks, totalPowers, punches) = (Window(), Window(), Window(), Window())
        (freshPunch, freshAge, usual, density, hasBeat) = (0, 0, 0, 0, false)
        (fullest, sinceFullest) = (0, 0)
        (away, heard, loudest, build, building) = (0, 0, 0, 0, 0)
        faint = 0
    }

    /// 接著處理新的單聲道樣本；kick 是同一段樣本裡 `DrumDetector` 偵測到的大鼓。
    public mutating func process(_ samples: UnsafeBufferPointer<Float>, kick: Float) -> Arc {
        var index = 0
        while index < samples.count {
            let x = samples[index].isFinite ? samples[index] : 0
            let deep = low.process(x), bright = x - high.process(x)
            power += SIMD3(deep * deep, bright * bright, x * x)
            filled += 1
            if filled >= blockLength { finishBlock() }
            index += 1
        }
        let drop = kick > 0 ? judge(kick: kick) : 0
        return Arc(drop: drop, tension: tension)
    }

    private func clamp(_ x: Float, _ low: Float, _ high: Float) -> Float { min(high, max(low, x)) }
    private static func db(_ amplitude: Float) -> Float { 20 * log10f(max(1e-7, amplitude)) }

    /// 判斷這一下大鼓是不是爆點，並記進這首歌的節奏。
    private mutating func judge(kick: Float) -> Float {
        // 低頻這一下跳了多高：最近 4 格的峰值減去最近 14 格的低點。
        var peak: Float = 0, floor = Float.infinity, loud: Float = 0
        var back = 1
        while back <= 14 {
            let value = lows[(cursor - back) & 15]
            floor = min(floor, value)
            if back <= 4 {
                peak = max(peak, value)
                loud = max(loud, totals[(cursor - back) & 15])
            }
            back += 1
        }
        let punch = max(0, peak - floor)
        guard punch > 1e-6 else { return 0 }

        // 相對於之前四秒：最重的一下、低頻峰值、整體峰值、整體平均。
        let mean = (totalPowers.slots.sum() / Float(16 * Self.blocksPerSlot)).squareRoot()
        let lead = Self.db(punch) - Self.db(max(punches.peak, freshPunch))
        let lowRise = Self.db(peak) - Self.db(lowPeaks.peak)
        let peakRise = Self.db(loud) - Self.db(totalPeaks.peak), rise = Self.db(loud) - Self.db(mean)
        let isKnown = usual > 0
        let level = isKnown ? Self.db(punch / usual) : 0

        var drop: Float = 0
        if kick > 0.3, sinceDrop > Self.cooldown {
            let score: Float
            if !hasBeat || level > 4.5 {
                // 進場：從來沒聽過這麼重的鼓。
                let isNew = !isKnown || level > 3
                score = heard > Self.shortestIntro && isNew && lead > 5
                    ? 0.147 * clamp(lowRise, -6, 9) + 0.2 * clamp(peakRise, -3, 6) - Self.entranceBar : -1
            } else {
                // 回來：和這首歌平常的大鼓差不多重，而剛才那段時間沒有這麼重的鼓。權重由標註過的歌擬合。
                let near = 0.153 * clamp(lead, -6, 7) + 0.184 * clamp(lowRise, -6, 9) + 0.137 * clamp(peakRise, -3, 6)
                let past = 0.083 * min(away, 5) - 0.131 * min(density, 4) + 0.042 * clamp(level, -10, -4)
                let usualScore = level > (lead > 8 ? -10.5 : -7) && rise > 4 ? near + past - Self.returnBar : -1
                // 輕的節奏或小鼓滾奏一路打到底、低頻沒有空下來：改看是不是最重的那種鼓隔了很久才回來，或剛鋪陳過。
                let isBigger = lead > 2.2 && lowRise > -1 && peakRise > 1.5 && rise > 5
                let isFullest = sinceFullest > Self.cooldown && Self.db(punch / fullest) > -2.5
                score = isBigger && (isFullest || building > 1.5 && level > 0) ? max(0.5, usualScore) : usualScore
            }
            if score > 0 { drop = min(1, 0.75 + 0.15 * score) }
        }

        // 記住平常的大鼓：重得多的一下代表之前那些不是這首歌的大鼓，從它重新數起；輕很多的不是大鼓。
        if !isKnown || level > 4.5 {
            usual = punch
            (density, hasBeat) = (0, false)
        } else if level > 0 {
            usual += (punch - usual) * 0.3
        } else if level > -9 {
            usual += (punch - usual) * 0.03
        }
        if level > -6 {
            density += 1
            away = max(0, away * 0.4 - 0.8)
        }
        if density > 2.8 { hasBeat = true }
        if punch > fullest * 0.7 {
            sinceFullest = 0
            fullest = punch > fullest * 1.7 ? punch : fullest + max(0, punch - fullest) * 0.3
        }
        freshPunch = max(freshPunch, punch)
        freshAge = 0
        if drop > 0 { (sinceDrop, away, tension, build, building) = (0, 0, 0, 0, 0) }
        return drop
    }

    private mutating func finishBlock() {
        let rms = SIMD3<Float>((power.x / Float(blockLength)).squareRoot(), (power.y / Float(blockLength)).squareRoot(), (power.z / Float(blockLength)).squareRoot())
        (power, filled) = (.zero, 0)
        // 滿 onsetBlocks 的舊格才算「之前」。
        let old = (cursor - Self.onsetBlocks) & 15
        lowPeaks.slots[slot] = max(lowPeaks.slots[slot], lows[old])
        totalPeaks.slots[slot] = max(totalPeaks.slots[slot], totals[old])
        totalPowers.slots[slot] += totals[old] * totals[old]
        lows[cursor] = rms.x
        totals[cursor] = rms.z
        cursor = (cursor + 1) & 15
        if freshPunch > 0 {
            freshAge += 1
            if freshAge > Self.onsetBlocks {
                punches.slots[slot] = max(punches.slots[slot], freshPunch)
                freshPunch = 0
            }
        }
        slotFilled += 1
        if slotFilled >= Self.blocksPerSlot {
            slotFilled = 0
            slot = (slot + 1) & 15
            (lowPeaks.slots[slot], totalPeaks.slots[slot], totalPowers.slots[slot], punches.slots[slot]) = (0, 0, 0, 0)
        }

        loudest = max(rms.z, loudest * (1 - Self.blockSeconds / 60))
        let isSilent = rms.z < max(2e-6, loudest * 0.0015)
        silent = isSilent ? silent + Self.blockSeconds : 0
        if !isSilent { heard += Self.blockSeconds }
        sinceDrop += Self.blockSeconds
        density *= 1 - Self.blockSeconds / 4
        away += Self.blockSeconds
        sinceFullest += Self.blockSeconds
        fullest *= 1 - Self.blockSeconds / 200
        usual *= 1 - Self.blockSeconds / 90
        if silent > Self.songGap { forgetSong() }
        updateTension(high: Self.db(rms.y), total: Self.db(rms.z))
    }

    /// 節奏離開越久越緊；高頻或整體越來越滿（riser、小鼓滾奏）時更快，平靜的間奏慢，太久沒有動靜就放鬆。
    private mutating func updateTension(high: Float, total: Float) {
        let now = SIMD2(high, total)
        brisk += (now - brisk) * (Self.blockSeconds / 0.6)
        calm += (now - calm) * (Self.blockSeconds / 3.5)
        let swell = min(1, max(0, ((brisk - calm).max() - 1.2) / 4))
        build += (swell - build) * (Self.blockSeconds / 0.5)
        building = min(6, max(0, building + (build > 0.2 ? Self.blockSeconds : -Self.blockSeconds * 2)))
        faint = total > Self.db(loudest) - 40 ? 0 : faint + Self.blockSeconds
        var goal: Float = 0
        if hasBeat, away > 1.8 {
            if faint > 0 {
                // 爆點前常有一兩拍全停：屏住呼吸，張力不動；再久就是音樂淡出了。
                if faint < 1.2 { goal = tension }
            } else {
                let waited = away - 1.8
                goal = (1 - exp(-waited * (1 + 1.6 * build) / 3.6)) * (0.8 + 0.2 * min(1, build * 2))
                if waited > 16 { goal *= max(0.25, 1 - (waited - 16) / 20) }
            }
        }
        tension += (goal - tension) * (1 - exp(-Self.blockSeconds / (goal > tension ? 0.35 : 0.25)))
        if goal == 0, tension < 0.002 { tension = 0 }
    }
}
