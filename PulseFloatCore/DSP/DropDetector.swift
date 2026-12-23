import Foundation

/// 聽出歌曲的大段落：節奏抽掉、張力往上推（間奏、鋪陳），然後整個低頻回來的那一拍，也就是爆點。
///
/// 只看低頻與整體響度相對於這首歌最近幾十秒的高低，不看絕對音量。爆點當下就要判定（等下一拍再確認就來不及了），
/// 所以只在「低頻已經不見一段時間」之後，等第一下夠重的大鼓。
///
/// 值型別，初始化後不配置記憶體；序列使用。同一段音訊不論怎麼切塊，結果都相同。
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

    private static let blockSeconds: Float = 0.01
    /// 低頻比平常小這麼多 dB 以上，才算節奏抽掉了。
    private static let missingDb: Float = 9
    /// 至少抽掉多久（秒）才可能有爆點。
    private static let shortestBreak: Float = 1.6
    /// 兩次爆點之間至少隔幾秒。
    private static let cooldown: Float = 8

    private var smoothing: Float = 0
    private var first: Float = 0, second: Float = 0
    private var blockLength = 480
    private var filled = 0
    private var power: Float = 0
    /// 低頻現在的響度與這首歌平常的響度（dB）。
    private var now: Float = -90, usual: Float = -90
    private var missing: Float = 0
    private var sinceDrop: Float = 99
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
        smoothing = Float(1 - exp(-2 * Double.pi * 120 / sampleRate))
        blockLength = max(1, Int((Double(Self.blockSeconds) * sampleRate).rounded()))
        (first, second, power) = (0, 0, 0)
        filled = 0
        (now, usual) = (-90, -90)
        (missing, sinceDrop, tension) = (0, 99, 0)
    }

    /// 接著處理新的單聲道樣本；kick 是同一段樣本裡 `DrumDetector` 偵測到的大鼓。
    public mutating func process(_ samples: UnsafeBufferPointer<Float>, kick: Float) -> Arc {
        var index = 0
        while index < samples.count {
            let x = samples[index].isFinite ? samples[index] : 0
            first += (x - first) * smoothing
            second += (first - second) * smoothing
            power += second * second
            filled += 1
            if filled >= blockLength { finishBlock() }
            index += 1
        }
        var arc = Arc(tension: tension)
        if kick > 0.5, missing > Self.shortestBreak, sinceDrop > Self.cooldown {
            arc.drop = min(1, 0.6 + (missing - Self.shortestBreak) * 0.1)
            arc.tension = 0
            (missing, sinceDrop, tension) = (0, 0, 0)
        }
        return arc
    }

    private mutating func finishBlock() {
        let db = 10 * log10f(max(1e-9, power / Float(blockLength)))
        (power, filled) = (0, 0)
        now += (db - now) * (1 - exp(-Self.blockSeconds / (db > now ? 0.06 : 0.35)))
        usual += (now - usual) * (1 - exp(-Self.blockSeconds / (now > usual ? 0.8 : 40)))
        sinceDrop += Self.blockSeconds
        missing = now < usual - Self.missingDb ? missing + Self.blockSeconds : max(0, missing - Self.blockSeconds * 4)
        let goal = missing > 1 ? 1 - exp(-(missing - 1) / 3) : 0
        tension += (goal - tension) * (1 - exp(-Self.blockSeconds / (goal > tension ? 0.4 : 0.12)))
        if goal == 0, tension < 0.002 { tension = 0 }
    }
}
