import Foundation
import simd

/// 直接從最新的聲音樣本偵測鼓點：低頻（大鼓、落地鼓）與高頻（小鼓、拍手、hi-hat）各有自己的濾波器、包絡與門檻。
///
/// 為什麼不用頻譜：4096 點 FFT 的窗長 85 ms，又經過顯示用的平滑，鼓點要晚 20...40 ms 才看得出來；
/// 而且貝斯持續時低頻一直是滿的，只看音量會把每一下 hi-hat 都當成大鼓。這裡看的是「比剛剛大了多少 dB」。
///
/// 值型別，初始化後不配置記憶體；序列使用。同一段音訊不論怎麼切塊，結果都相同。
public struct DrumDetector: Sendable {
    /// 一段樣本裡打下的鼓；0 表示沒有，否則是 0...1 的強度（相對於最近幾秒最大聲的一下）。
    public struct Hits: Sendable, Equatable {
        /// 大鼓等低頻的打擊。
        public var kick: Float = 0
        /// 小鼓、拍手、hi-hat 等高頻的打擊。
        public var snap: Float = 0

        public init(kick: Float = 0, snap: Float = 0) {
            self.kick = kick
            self.snap = snap
        }
    }

    /// 二階 IIR（transposed direct form II）。
    private struct Biquad: Sendable {
        var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0
        var z1: Float = 0, z2: Float = 0

        init() {}

        init(highPass: Bool, hz: Double, q: Double, sampleRate: Double) {
            let w = 2 * Double.pi * min(hz, sampleRate * 0.45) / sampleRate
            let alpha = sin(w) / (2 * q), c = cos(w), a0 = 1 + alpha
            let edge = highPass ? (1 + c) / 2 : (1 - c) / 2
            b0 = Float(edge / a0)
            b1 = Float((highPass ? -(1 + c) : 1 - c) / a0)
            b2 = b0
            a1 = Float(-2 * c / a0)
            a2 = Float((1 - alpha) / a0)
        }

        mutating func process(_ x: Float) -> Float {
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            return y
        }
    }

    /// 一個頻段的包絡與起音判定；每 `blockSeconds` 前進一格。
    private struct Band: Sendable {
        struct Tuning: Sendable {
            /// 包絡的下降時間常數（秒）。
            var release: Double
            /// 至少要比剛剛大多少 dB。
            var minimumRise: Float
            /// 平常的起伏（顫動、拍頻）越大，門檻跟著提高幾倍。
            var ripple: Float
            /// 往上跳的幅度至少要有最近最大一跳的幾成。
            var share: Float
            /// 往回看幾格找低點。
            var lookBack: Int
            /// 越過門檻後等幾格才確認大小：真正的鼓在這段時間內就會衝到頂，慢慢變大的長音不會。
            var confirm: Int
            /// 兩下之間至少隔幾格。
            var gap: Int
        }

        static let floorDb: Float = -75
        let tuning: Tuning
        var first = Biquad(), second = Biquad()
        var decay: Float = 0
        var envelope: Float = 0
        var past = SIMD16<Float>(repeating: 0)
        var cursor = 0
        /// 最近幾秒最大的一跳（線性振幅），慢慢往下忘。
        var biggest: Float = 0
        var ripple: Float = 0
        var wait = 0
        var isArmed = true
        /// 剛越過門檻、還在等確認的格數；0 表示沒有。
        var pending = 0
        var base: Float = 0

        init(_ tuning: Tuning) { self.tuning = tuning }

        mutating func step(_ x: Float) {
            let y = abs(second.process(first.process(x)))
            envelope = y > envelope ? y : envelope * decay
        }

        static func db(_ amplitude: Float) -> Float { max(floorDb, 20 * log10f(max(1e-6, amplitude))) }

        /// 這一格相對於剛剛的低點上升了多少 dB。
        private(set) var rise: Float = 0

        /// 一格結束：回傳這一格確認的打擊強度（沒有時為 0）。weight 0...1 是「像不像鼓」的加權。
        mutating func finishBlock(seconds: Float, weight: Float = 1) -> Float {
            var lowest = envelope
            var index = 1
            while index <= tuning.lookBack {
                lowest = min(lowest, past[(cursor - index + 32) & 15])
                index += 1
            }
            past[cursor & 15] = envelope
            cursor = (cursor + 1) & 15
            rise = Self.db(envelope) - Self.db(lowest)
            biggest = max(0.004, biggest * (1 - seconds / 4))
            wait = max(0, wait - 1)

            var hit: Float = 0
            let threshold = min(9, max(tuning.minimumRise, tuning.minimumRise * 0.6 + tuning.ripple * ripple))
            if pending > 0 {
                pending -= 1
                if pending == 0 {
                    let jump = max(0, envelope - base) * weight
                    if jump > biggest * tuning.share {
                        biggest = max(biggest, jump)
                        hit = min(1, max(0.15, 0.15 + 0.85 * (jump / biggest - tuning.share) / (1 - tuning.share)))
                        wait = tuning.gap
                    }
                }
            } else if isArmed && wait == 0 && rise > threshold && envelope > 0.002 {
                pending = tuning.confirm
                base = lowest
                isArmed = false
            }
            if !isArmed && pending == 0 && rise < threshold * 0.6 { isArmed = true }
            // 平常的起伏只在沒有鼓點時學，鼓點本身不會把門檻推高。
            if wait == 0 { ripple += (rise - ripple) * min(1, seconds / 0.8) }
            return hit
        }
    }

    private static let blockSeconds = 0.005
    private var low = Band(.init(release: 0.075, minimumRise: 3.0, ripple: 1.0, share: 0.30, lookBack: 8, confirm: 2, gap: 20))
    private var high = Band(.init(release: 0.020, minimumRise: 5.0, ripple: 1.0, share: 0.12, lookBack: 8, confirm: 1, gap: 14))
    private var blockLength = 240
    private var filled = 0
    /// 最近幾格高頻上升的 dB，每格退 2.5。
    private var click: Float = 0
    private var sampleRate = 48_000.0

    public init(sampleRate: Double = 48_000) { setSampleRate(sampleRate) }

    /// 取樣率（Hz）改變時重新計算濾波器並清空狀態；非正或非有限值忽略。
    public mutating func setSampleRate(_ rate: Double) {
        guard rate.isFinite, rate > 0 else { return }
        sampleRate = rate
        reset()
    }

    /// 回到剛開始聽的狀態。
    public mutating func reset() {
        low = Band(low.tuning)
        high = Band(high.tuning)
        // 兩級 Butterworth（四階）：小鼓的鼓身（180 Hz 以上）不會漏進低頻段。
        low.first = Biquad(highPass: false, hz: 110, q: 0.541, sampleRate: sampleRate)
        low.second = Biquad(highPass: false, hz: 110, q: 1.307, sampleRate: sampleRate)
        high.first = Biquad(highPass: true, hz: 5_500, q: 0.541, sampleRate: sampleRate)
        high.second = Biquad(highPass: true, hz: 5_500, q: 1.307, sampleRate: sampleRate)
        low.decay = Float(exp(-1 / (low.tuning.release * sampleRate)))
        high.decay = Float(exp(-1 / (high.tuning.release * sampleRate)))
        blockLength = max(1, Int((Self.blockSeconds * sampleRate).rounded()))
        filled = 0
        click = 0
    }

    /// 接著處理新的單聲道樣本，回傳這段時間裡打下的鼓。
    public mutating func process(_ samples: UnsafeBufferPointer<Float>) -> Hits {
        var hits = Hits()
        var index = 0
        while index < samples.count {
            let x = samples[index].isFinite ? samples[index] : 0
            low.step(x)
            high.step(x)
            filled += 1
            if filled >= blockLength {
                filled = 0
                // 大鼓的槌頭會同時帶出一點高頻；貝斯換音沒有，加權後兩者更分得開。
                hits.snap = max(hits.snap, high.finishBlock(seconds: Float(Self.blockSeconds)))
                click = max(high.rise, click - 2.5)
                let weight = 1 - 0.5 * (1 - min(1, click / 10))
                hits.kick = max(hits.kick, low.finishBlock(seconds: Float(Self.blockSeconds), weight: weight))
            }
            index += 1
        }
        return hits
    }
}
