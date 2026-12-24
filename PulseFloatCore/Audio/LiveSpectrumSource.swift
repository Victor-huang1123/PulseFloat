import Accelerate
import Foundation

/// 真正的頻譜來源：從 `SampleRingBuffer` 取最新 4096 個樣本 → `SpectrumAnalyzer` → `SpectrumPipeline`。
/// 沒有聲音時就是沒有聲音：柱子自然落回最低點，不顯示任何模擬動畫。
/// 0.25 秒沒有任何新樣本（tap 停止、裝置切換中）時改餵 −160 dB，避免畫面停在舊的有聲緩衝上。
/// 權限被拒時 tap 只會送全 0 的 buffer，表現也是靜音；`mode` 只用來在選單上提示使用者。
/// 只在主執行緒使用；`nextFrame` 每次只配置回傳 frame 的三個陣列。
@MainActor
public final class LiveSpectrumSource: SpectrumSource {
    /// 目前輸入狀態（給選單顯示用，不影響畫面）。
    public enum Mode: Sendable, Equatable {
        /// 正在收到有聲音的系統音訊。
        case live
        /// 連續 2 秒沒有聲音（沒有播放、或沒有錄音權限）。
        case silent
    }

    /// 低於此值（dBFS，以窗內峰值計）視為靜音。
    public static let silenceThresholdDb: Float = -90
    /// 連續靜音多久（秒）後 `mode` 變成 `.silent`。
    public static let silenceHoldSeconds: Double = 2
    /// 多久（秒）沒有新樣本就視為音訊中斷。
    public static let staleInputSeconds: Double = 0.25

    /// 目前輸入狀態；啟動時是 `.silent`，收到有聲音的樣本後變成 `.live`。
    public private(set) var mode: Mode = .silent
    /// 分析用的取樣率（Hz）。
    public private(set) var sampleRate: Double
    /// 要不要聽出彈了哪些音。這是分析裡最費力的一步：畫面用不到時關掉，`notes` 與 `strikes` 就是空陣列。
    public var listensForNotes = true {
        // 停下來的這段時間沒有聽到聲音，記憶已經過期。
        didSet { if listensForNotes, !oldValue { bank.reset() } }
    }

    /// 最近兩三分鐘的音量起伏，以及對每一下大鼓的判斷；給「爆點筆記」用。
    public var dropTape: DropTape? { drops.tape }

    private let ring: SampleRingBuffer
    private let pipeline: SpectrumPipeline
    private let analyzer: SpectrumAnalyzer
    private var scratch: [Float]
    private var sideScratch: [Float]
    private let features = AudioFeatureExtractor()
    private var drums: DrumDetector
    private var drops: DropDetector
    private var bank: NoteBank
    private var fresh: [Float]
    private var readPosition = 0
    private var tension: Float = 0
    private let fftSize = 4096
    private var silentSeconds: Double
    private var staleSeconds: Double = 0
    private var lastTotalWritten = 0

    /// 建立來源；config 會先 `clamped()`，sampleRate 預設 48 kHz（tap 啟動後以 `setSampleRate` 更新）。
    public init(config: VisualizerConfig = .default, ring: SampleRingBuffer, sampleRate: Double = 48_000) {
        self.ring = ring
        self.sampleRate = sampleRate
        pipeline = SpectrumPipeline(config: config)
        analyzer = SpectrumAnalyzer(fftSize: fftSize, sampleRate: sampleRate, layout: pipeline.bandLayout)
        drums = DrumDetector(sampleRate: sampleRate)
        drops = DropDetector(sampleRate: sampleRate)
        drops.startTape()
        bank = NoteBank(sampleRate: sampleRate)
        // 192 kHz、每秒 30 幀時一幀有 6400 個新樣本，比 FFT 還長；留到 ring 一次能讀的上限，鼓點與爆點才不會漏聽。
        fresh = [Float](repeating: 0, count: ring.capacity)
        scratch = [Float](repeating: 0, count: fftSize)
        sideScratch = [Float](repeating: 0, count: fftSize)
        silentSeconds = Self.silenceHoldSeconds
    }

    /// 音訊格式改變時更新取樣率（Hz）；非正或非有限值忽略。可能配置記憶體。
    public func setSampleRate(_ rate: Double) {
        guard rate.isFinite, rate > 0, rate != sampleRate else { return }
        sampleRate = rate
        analyzer.update(sampleRate: rate, layout: pipeline.bandLayout)
        drums.setSampleRate(rate)
        drops.setSampleRate(rate)
        bank.setSampleRate(rate)
    }

    /// 套用新設定；頻帶改變時同步重建分析對應表。可能配置記憶體。
    public func setConfig(_ config: VisualizerConfig) {
        let previousCount = pipeline.bandLayout.count
        let previousLow = pipeline.bandLayout.lo.first
        let previousHigh = pipeline.bandLayout.hi.last
        pipeline.setConfig(config)
        let layout = pipeline.bandLayout
        if layout.count != previousCount || layout.lo.first != previousLow || layout.hi.last != previousHigh {
            analyzer.update(sampleRate: sampleRate, layout: layout)
        }
    }

    /// 前進 dt 秒並回傳這一幀；dt 夾在 0…0.05 秒。
    public func nextFrame(dt: TimeInterval) -> SpectrumFrame {
        let step = dt.isFinite ? min(0.05, max(0, dt)) : 0

        let total = ring.totalWritten
        if total != lastTotalWritten {
            lastTotalWritten = total
            staleSeconds = 0
        } else {
            staleSeconds += step
        }
        let stale = staleSeconds >= Self.staleInputSeconds

        var peak: Float = 0
        let sampleCount = fftSize
        let ring = ring
        scratch.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            sideScratch.withUnsafeMutableBufferPointer { sideBuffer in
                _ = ring.copyLatest(into: base, side: sideBuffer.baseAddress, count: sampleCount)
            }
            vDSP_maxmgv(base, 1, &peak, vDSP_Length(sampleCount))
        }
        let levelDb = peak > 0 ? 20 * log10f(peak) : -160
        let audible = !stale && levelDb >= Self.silenceThresholdDb
        silentSeconds = audible ? 0 : min(Self.silenceHoldSeconds, silentSeconds + step)
        mode = silentSeconds >= Self.silenceHoldSeconds ? .silent : .live

        if stale {
            pipeline.withRawDb { raw in
                var index = 0
                while index < raw.count {
                    raw[index] = -160
                    index += 1
                }
            }
        } else {
            let analyzer = analyzer
            scratch.withUnsafeBufferPointer { samples in
                pipeline.withRawDb { raw in analyzer.analyze(samples: samples, into: raw) }
            }
        }
        var frame = pipeline.process(dt: step)
        let (hits, arc) = listen(stale: stale)
        // 音訊中斷時偵測器已經歸零，畫面仍要慢慢放鬆。
        tension = stale ? tension * exp(-Float(step) / 0.25) : arc.tension
        if tension < 0.002 { tension = 0 }
        let analyzer = analyzer
        let features = features
        let centers = pipeline.bandLayout.center
        frame.features = scratch.withUnsafeBufferPointer { mid in
            sideScratch.withUnsafeBufferPointer { side in
                analyzer.withBinLevels { bins in
                    features.update(dt: step, audible: audible, binDb: stale ? nil : bins, binHz: analyzer.binHz,
                                    mid: mid, side: side, bands: frame.values, bandCenters: centers)
                }
            }
        }
        if audible {
            frame.features.kick = hits.kick
            frame.features.snap = hits.snap
            frame.features.drop = arc.drop
            frame.wave = makeWave()
            if listensForNotes { (frame.notes, frame.strikes, frame.piano) = (bank.notes, bank.strikes, bank.piano) }
        }
        bank.clearStrikes()
        // 爆點前常有半拍到一拍全停：偵測器會屏住張力，安靜的那一刻也要照樣傳下去。
        frame.features.tension = tension
        return frame
    }

    /// 最近一段波形，左右聲道由 mid／side 還原。
    private func makeWave() -> [SIMD2<Float>] {
        let count = SpectrumFrame.waveLength, start = fftSize - count
        return scratch.withUnsafeBufferPointer { mid in
            sideScratch.withUnsafeBufferPointer { side in
                [SIMD2<Float>](unsafeUninitializedCapacity: count) { buffer, filled in
                    var i = 0
                    while i < count {
                        let m = mid[start + i], s = side[start + i]
                        let pair = SIMD2(m + s, m - s)
                        buffer.initializeElement(at: i, to: SIMD2(pair.x.isFinite ? pair.x : 0, pair.y.isFinite ? pair.y : 0))
                        i += 1
                    }
                    filled = count
                }
            }
        }
    }

    /// 把上一幀之後的新樣本（每個剛好一次）交給鼓點、爆點與音高偵測；音訊中斷後從頭聽起。
    private func listen(stale: Bool) -> (DrumDetector.Hits, DropDetector.Arc) {
        if stale {
            drums.reset()
            drops.reset()
            bank.reset()
            readPosition = ring.totalWritten
            return (DrumDetector.Hits(), DropDetector.Arc())
        }
        let ring = ring
        let capacity = fresh.count
        var position = readPosition
        let count = fresh.withUnsafeMutableBufferPointer { buffer in
            buffer.baseAddress.map { ring.copyNew(since: &position, into: $0, maxCount: capacity) } ?? 0
        }
        readPosition = position
        return fresh.withUnsafeBufferPointer { buffer in
            let samples = UnsafeBufferPointer(rebasing: buffer[0..<count])
            let hits = drums.process(samples)
            if listensForNotes { bank.process(samples) }
            return (hits, drops.process(samples, kick: hits.kick))
        }
    }
}
