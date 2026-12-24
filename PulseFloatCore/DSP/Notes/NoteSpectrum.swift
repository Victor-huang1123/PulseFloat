import Accelerate
import Foundation

/// 聽音網路的眼睛：任何取樣率的單聲道樣本 → 每 10 毫秒一格的對數頻率頻譜，每個半音三格。
///
/// 同一刻看兩種長度的窗：長窗分得開低音，短窗看得清起音；兩個窗都偏向最新的樣本，反應才快。
/// 值是相對於最近最大聲的分貝數，換算成 0...1，因此和音量無關。訓練工具用的是同一份程式。
struct NoteSpectrum: Sendable {
    /// 內部取樣率（Hz）與每格的樣本數。
    static let rate = 16_000.0
    static let hop = 160
    /// A0 往上 96 個半音，每個半音三格（−33、0、+33 音分）。
    static let semitones = 96
    static let phases = 3
    static let views = 2
    static let frameCount = views * phases * semitones
    /// 比參考音量低這麼多分貝就是 0。
    private static let range: Float = 72
    /// 參考音量每格退多少分貝，以及最低退到哪裡（dBFS）；整格都低於 `silence` 就是沒有聲音。
    private static let release: Float = 0.06
    private static let quietest: Float = -66
    private static let silence: Float = -86

    /// 最新一格：依序是窗（長、短）、半音內的位置、半音。
    private(set) var frame = [Float](repeating: 0, count: frameCount)
    /// 這一格沒有任何聲音，`frame` 全為 0。
    private(set) var isSilent = true
    /// 短窗最近幾格每個半音的分貝數；`latest` 是最新一格的位置。
    private static let depth = 12
    private var recent = [Float](repeating: -120, count: depth * semitones)
    private var latest = 0
    /// 一個音的前六個泛音各在幾個半音以上。
    private static let partials = (0, 12, 19, 24, 28, 31)

    // MARK: - 固定的表

    private struct View: Sendable {
        let log2n: Int
        let window: [Float]
        /// 每格取哪一段 FFT，以及權重。
        var first = [Int](), count = [Int](), start = [Int](), weights = [Float]()

        /// rise、fall：窗的上升與下降各幾個樣本。
        init(rise: Int, fall: Int, log2n: Int) {
            self.log2n = log2n
            window = (0..<rise + fall).map { i in
                let x = i < rise ? (Double(i) + 0.5) / Double(rise) : (Double(rise + fall - i) - 0.5) / Double(fall)
                return Float(pow(sin(.pi / 2 * x), 2))
            }
            let size = 1 << log2n, step = NoteSpectrum.rate / Double(size)
            let sum = window.reduce(0) { $0 + Double($1) }, square = window.reduce(0) { $0 + Double($1 * $1) }
            // 正弦波在頻譜上佔幾格；不論落在哪個音，讀出來都是它的振幅平方。
            let lobe = Double(size) * square / (sum * sum)
            for phase in 0..<NoteSpectrum.phases {
                for semitone in 0..<NoteSpectrum.semitones {
                    let hz = 27.5 * pow(2, (Double(semitone) + Double(phase - 1) / 3) / 12)
                    let half = max(hz * (pow(2, 1 / 36.0) - 1), step)
                    let low = max(1, Int((hz - half) / step) + 1), high = min(size / 2 - 1, Int((hz + half) / step))
                    let triangle = low <= high ? (low...high).map { max(0, 1 - abs(Double($0) * step - hz) / half) } : [0]
                    let scale = 1 / (max(1e-9, min(triangle.reduce(0, +), lobe)) * sum * sum)
                    first.append(min(low, high))
                    count.append(triangle.count)
                    start.append(weights.count)
                    weights += triangle.map { Float($0 * scale) }
                }
            }
        }
    }

    /// 建好之後只讀，多個執行緒同時使用是安全的。
    private final class Tables: @unchecked Sendable {
        let setup: FFTSetup?
        // 190 毫秒與 40 毫秒，下降段 30 與 10 毫秒。
        let views = [View(rise: 2560, fall: 480, log2n: 12), View(rise: 480, fall: 160, log2n: 10)]
        init() { setup = vDSP_create_fftsetup(12, FFTRadix(kFFTRadix2)) }
        deinit { if let setup { vDSP_destroy_fftsetup(setup) } }
    }
    private static let tables = Tables()

    // MARK: - 換取樣率

    /// 每個輸出樣本兩側各看幾個輸出樣本寬；相鄰輸入樣本之間切成幾份。
    private static let reach = 10
    private static let steps = 512
    private var ratio = 3.0
    private var taps = 0
    private var filter: [Float] = []
    private var line: [Float] = []
    private var lineEnd = 0
    /// 再過幾個輸入樣本才輪到下一個輸出。
    private var wait = 1.0

    // MARK: - 狀態

    private static let kept = 3_200
    private var stream = [Float](repeating: 0, count: kept * 2)
    private var streamEnd = 0
    private var filled = 0
    /// 連續幾個樣本完全是 0；整個窗都是 0 就不必算頻譜。
    private var zeros = 0
    private var reference = quietest
    private var real = [Float](repeating: 0, count: 2048)
    private var imaginary = [Float](repeating: 0, count: 2048)
    private var padded = [Float](repeating: 0, count: 4096)
    private var power = [Float](repeating: 0, count: 2048)

    init(sampleRate: Double) { setSampleRate(sampleRate) }

    /// 換成新的輸入取樣率（正的有限值）並清空狀態；會配置記憶體。
    mutating func setSampleRate(_ rate: Double) {
        ratio = rate / Self.rate
        let wide = max(1, ratio), half = Int((Double(Self.reach) * wide).rounded(.up))
        taps = 2 * half + 1
        filter = [Float](repeating: 0, count: Self.steps * taps)
        for step in 0..<Self.steps {
            let row = (0..<taps).map { i -> Double in
                // 截止在 7.4 kHz（輸入更低時是它的 0.46 倍）。
                let u = (Double(i - half) + Double(step) / Double(Self.steps)) / wide, x = u * 0.925 * .pi
                guard abs(u) < Double(Self.reach) else { return 0 }
                return (abs(x) < 1e-9 ? 1 : sin(x) / x) * pow(cos(.pi / 2 * u / Double(Self.reach)), 2)
            }
            let sum = row.reduce(0, +)
            for i in 0..<taps { filter[step * taps + i] = Float(row[i] / sum) }
        }
        line = [Float](repeating: 0, count: taps * 2)
        reset()
    }

    /// 回到剛開始聽的狀態。
    mutating func reset() {
        vDSP_vclr(&line, 1, vDSP_Length(line.count))
        vDSP_vclr(&stream, 1, vDSP_Length(stream.count))
        vDSP_vclr(&frame, 1, vDSP_Length(frame.count))
        lineEnd = 0
        wait = 1
        streamEnd = 0
        filled = 0
        zeros = 0
        reference = Self.quietest
        isSilent = true
        var i = 0
        while i < recent.count { recent[i] = -120; i += 1 }
    }

    /// 這個鍵的泛音裡，最近 0.1 秒變大最多的那一個變大了幾分貝。真的按下一定會變大；放開、餘音都只會變小。
    /// 比最強的泛音弱很多的不看，那裡只有雜訊在跳。
    func rise(of key: Int) -> Float {
        let now = latest * Self.semitones + key
        var strongest: Float = -120, best: Float = 0
        withPartials(of: key) { strongest = max(strongest, recent[now + $0]) }
        withPartials(of: key) { offset in
            let level = recent[now + offset]
            guard level > strongest - 30 else { return }
            var lowest = level, row = key + offset
            while row < recent.count { lowest = min(lowest, recent[row]); row += Self.semitones }
            best = max(best, level - lowest)
        }
        return best
    }

    /// 這個鍵最強的那個泛音，0.1 秒來變大（正）或變小（負）了幾分貝。
    func drift(of key: Int) -> Float {
        let now = latest * Self.semitones + key, oldest = (latest + 1 == Self.depth ? 0 : latest + 1) * Self.semitones + key
        var strongest: Float = -121, change: Float = 0
        withPartials(of: key) { offset in
            guard recent[now + offset] > strongest else { return }
            strongest = recent[now + offset]
            change = strongest - recent[oldest + offset]
        }
        return change
    }

    private func withPartials(of key: Int, _ body: (Int) -> Void) {
        let all = Self.partials, room = Self.semitones - key
        body(all.0)
        if all.1 < room { body(all.1) }
        if all.2 < room { body(all.2) }
        if all.3 < room { body(all.3) }
        if all.4 < room { body(all.4) }
        if all.5 < room { body(all.5) }
    }

    /// 從 `index` 往後讀，湊滿一格就停下來回傳 true；讀完還沒湊滿回傳 false。
    mutating func advance(_ samples: UnsafeBufferPointer<Float>, _ index: inout Int) -> Bool {
        while index < samples.count {
            line[lineEnd] = samples[index].isFinite ? min(8, max(-8, samples[index])) : 0
            line[lineEnd + taps] = line[lineEnd]
            lineEnd += 1
            if lineEnd == taps { lineEnd = 0 }
            index += 1
            wait -= 1
            var isReady = false
            while wait <= 0 {
                let step = min(Self.steps - 1, Int(-wait * Double(Self.steps)))
                var value: Float = 0
                line.withUnsafeBufferPointer { line in
                    filter.withUnsafeBufferPointer { filter in
                        guard let x = line.baseAddress, let h = filter.baseAddress else { return }
                        vDSP_dotpr(x + lineEnd, 1, h + step * taps, 1, &value, vDSP_Length(taps))
                    }
                }
                wait += ratio
                stream[streamEnd] = value
                stream[streamEnd + Self.kept] = value
                streamEnd += 1
                if streamEnd == Self.kept { streamEnd = 0 }
                zeros = value == 0 ? min(zeros + 1, Self.kept) : 0
                filled += 1
                if filled == Self.hop {
                    filled = 0
                    isReady = true
                }
            }
            if isReady {
                analyze()
                return true
            }
        }
        return false
    }

    private mutating func analyze() {
        if zeros == Self.kept {
            if !isSilent { vDSP_vclr(&frame, 1, vDSP_Length(frame.count)) }
            isSilent = true
            reference = max(reference - Self.release, Self.quietest)
            return
        }
        let bins = Self.phases * Self.semitones, tables = Self.tables
        guard let setup = tables.setup else { return }
        var view = 0
        while view < Self.views {
            let table = tables.views[view], size = 1 << table.log2n, length = table.window.count
            stream.withUnsafeBufferPointer { stream in
                guard let x = stream.baseAddress else { return }
                vDSP_vmul(x + streamEnd + Self.kept - length, 1, table.window, 1, &padded, 1, vDSP_Length(length))
            }
            var i = length
            while i < size { padded[i] = 0; i += 1 }
            real.withUnsafeMutableBufferPointer { real in
                imaginary.withUnsafeMutableBufferPointer { imaginary in
                    guard let r = real.baseAddress, let m = imaginary.baseAddress else { return }
                    var split = DSPSplitComplex(realp: r, imagp: m)
                    padded.withUnsafeBytes { raw in
                        guard let pairs = raw.bindMemory(to: DSPComplex.self).baseAddress else { return }
                        vDSP_ctoz(pairs, 2, &split, 1, vDSP_Length(size / 2))
                    }
                    vDSP_fft_zrip(setup, &split, 1, vDSP_Length(table.log2n), FFTDirection(FFT_FORWARD))
                    vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(size / 2))
                }
            }
            table.weights.withUnsafeBufferPointer { weights in
                power.withUnsafeBufferPointer { power in
                    guard let w = weights.baseAddress, let p = power.baseAddress else { return }
                    i = 0
                    while i < bins {
                        var sum: Float = 0
                        vDSP_dotpr(p + table.first[i], 1, w + table.start[i], 1, &sum, vDSP_Length(table.count[i]))
                        frame[view * bins + i] = sum + 1e-12
                        i += 1
                    }
                }
            }
            view += 1
        }
        normalize()
    }

    /// 記下短窗這一格每個半音的分貝數（`frame` 此時還是分貝）。
    private mutating func remember() {
        latest = latest + 1 == Self.depth ? 0 : latest + 1
        let row = latest * Self.semitones, short = Self.phases * Self.semitones
        var i = 0
        while i < Self.semitones {
            recent[row + i] = max(frame[short + i], frame[short + Self.semitones + i], frame[short + 2 * Self.semitones + i])
            i += 1
        }
    }

    /// 振幅平方 → 相對於最近最大聲的 0...1。
    private mutating func normalize() {
        let count = vDSP_Length(Self.frameCount)
        var one: Float = 1, low: Float = 0, loudest: Float = 0
        frame.withUnsafeMutableBufferPointer { frame in
            guard let x = frame.baseAddress else { return }
            vDSP_vdbcon(x, 1, &one, x, 1, count, 0)
            vDSP_maxv(x, 1, &loudest, count)
        }
        remember()
        isSilent = !(loudest > Self.silence)
        reference = max(isSilent ? Self.quietest : loudest, reference - Self.release, Self.quietest)
        var scale = isSilent ? 0 : 1 / Self.range, offset = isSilent ? 0 : 1 - reference / Self.range
        frame.withUnsafeMutableBufferPointer { frame in
            guard let x = frame.baseAddress else { return }
            vDSP_vsmsa(x, 1, &scale, &offset, x, 1, count)
            vDSP_vclip(x, 1, &low, &one, x, 1, count)
        }
    }
}
