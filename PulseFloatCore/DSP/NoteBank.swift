import Accelerate
import Foundation

/// 從聲音樣本聽出正在響的音：鋼琴 88 鍵（A0...C8）各一個 0...1 的值，0 表示沒有在響。
///
/// 為什麼不用現成的頻譜：4096 點 FFT 的格距 11.7 Hz，中央 C 以下相鄰兩個半音分不開。這裡每個半音一個共振器
/// （兩級串接，頻寬約一個半音，低音用降低取樣率後的訊號），得到對數頻率的振幅，再把它拆成「哪些音、各多大聲」的和：
/// 每個音都有整串泛音的樣板，泛音因此算在基音頭上，不會另外按下高八度的鍵；鼓聲由寬頻樣板吸收。
///
/// 值型別，初始化後不配置記憶體；序列使用。同一段音訊不論怎麼切塊、不論音量大小，結果都相同。
public struct NoteBank: Sendable {
    /// 琴鍵數（A0...C8）。
    public static let keyCount = 88

    struct Tuning: Sendable {
        /// 頻寬是半音寬度的幾倍；越窄分得越開，但反應越慢。
        var width: Float = 0.44
        /// 最長的時間常數（秒）；最低的幾個音只能靠泛音分辨。
        var longest: Float = 0.031
        /// 每格做幾次拆解。
        var passes = 7
        var sparsity: Float = 0.04
        /// 起音至少要在最近最大聲的音以下幾 dB 之內。
        var start: Float = 15.5
        /// 低於這個就算放開。
        var stop: Float = 35
        /// 從這個音自己的最高點掉了幾 dB 就算放開。
        var fall: Float = 18
        /// 起音要比剛剛大多少 dB。
        var rise: Float = 11.4
        /// 沒有明顯起音時，持續幾格才承認（弦樂的慢起音）。
        var patience = 5
        /// 要比同一刻的寬頻噪音強幾倍。
        var noise: Float = 2.9
        var voices = 10
        /// 低音純音與寬頻噪音樣板的抑制量：太便宜的話，低音的基音會被它們吃掉。
        var hum: Float = 0.15
        var hiss: Float = 0.042
        /// 鼓聲有多大聲，音就至少要有它的幾成才算數。
        var masking: Float = 0.21
        /// 鼓聲每比這個音大一倍，起音多等幾格：噪音裡碰巧突出的一格撐不久。
        var crash: Float = 0.75
        /// 每高一個八度放大 2 的幾次方。
        var tilt = 0.025
        /// 正在響的低音的泛音位置上，要比那個低音小不到幾 dB 才算另一個音。
        var shadow: Float = 1.7
    }

    // MARK: - 樣板

    /// 分析的半音數：琴鍵再往上一個八度，高音才看得到泛音。
    private static let binCount = 100
    private static let timbres = 4
    private static let hums = 18
    private static let noises = 14
    private static let parts = keyCount * timbres + hums + noises
    private static let hopSeconds = 0.010
    private static let pitches = (0...binCount).map { 27.5 * pow(2, Double($0) / 12) }
    private static func hertz(_ key: Int) -> Double { pitches[key] }

    private static func timeConstant(_ key: Int, _ tuning: Tuning) -> Double {
        let half = hertz(key) * 0.0595 * Double(tuning.width)
        return min(Double(tuning.longest), 1 / (2 * .pi * half))
    }

    /// 每列一個樣板、每欄一個半音，總和為 1。順序：每個音四種音色、低音的純音（大鼓）、寬頻噪音。
    private static func makeTemplates(_ tuning: Tuning) -> [Float] {
        var table = [Float](repeating: 0, count: parts * binCount)
        let constants = (0..<binCount).map { 2 * .pi * timeConstant($0, tuning) }, tilts = (0..<binCount).map { tilt($0, tuning) }
        func add(_ row: Int, hz: Double, _ amount: Double) {
            var bin = 0
            while bin < binCount {
                let offset = (hz - pitches[bin]) * constants[bin]
                table[row * binCount + bin] += Float(amount / (1 + offset * offset) * tilts[bin])
                bin += 1
            }
        }
        var key = 0
        while key < keyCount {
            var partial = 1
            while partial <= 24 {
                // 鋼琴的粗弦有勁度，泛音比整數倍略高。
                let order = Double(partial - 1), stiff = (1 + 1.5e-4 * Double(partial * partial)).squareRoot()
                let hz = hertz(key) * Double(partial) * stiff
                if hz < hertz(binCount) {
                    // 越低的弦基音越弱、泛音越多；鋼琴低音的高次泛音幾乎不再往下掉。
                    let depth = min(1, Double(key) / 40), weak = partial == 1 ? 0.4 + 0.6 * depth : 1
                    add(key * timbres, hz: hz, exp(-1.6 * order))
                    add(key * timbres + 1, hz: hz, exp(-0.62 * order) * weak)
                    add(key * timbres + 2, hz: hz, weak / Double(partial))
                    add(key * timbres + 3, hz: hz, partial <= 2 ? weak : 0.36 * exp(-(0.03 + 0.17 * depth) * order))
                }
                partial += 1
            }
            key += 1
        }
        var row = keyCount * timbres
        while row < keyCount * timbres + hums {
            add(row, hz: hertz(row - keyCount * timbres), 1)
            row += 1
        }
        var band = 0
        while band < noises {
            var bin = 0
            while bin < binCount {
                let x = (Double(bin) - Double(band) * 7.7) / 6.5
                table[row * binCount + bin] = Float(exp(-x * x))
                bin += 1
            }
            band += 1
            row += 1
        }
        row = 0
        while row < parts {
            var sum: Float = 0, bin = 0
            while bin < binCount { sum += table[row * binCount + bin]; bin += 1 }
            bin = 0
            while bin < binCount { table[row * binCount + bin] /= max(1e-9, sum); bin += 1 }
            row += 1
        }
        return table
    }

    /// 高音天生比低音小聲，先拉平才能互相比較。
    private static func tilt(_ bin: Int, _ tuning: Tuning) -> Double { pow(2, (Double(bin) - 48) / 12 * tuning.tilt) }

    // MARK: - 濾波

    private struct LowPass: Sendable {
        // 六階 Butterworth：三級 biquad。
        var b = SIMD3<Float>(), a1 = SIMD3<Float>(), a2 = SIMD3<Float>(), z1 = SIMD3<Float>(), z2 = SIMD3<Float>()

        init(hz: Double, rate: Double) {
            let w = 2 * Double.pi * min(hz, rate * 0.45) / rate, quality = [0.5176, 0.7071, 1.9319]
            var i = 0
            while i < 3 {
                let alpha = sin(w) / (2 * quality[i]), a0 = 1 + alpha
                b[i] = Float((1 - cos(w)) / 2 / a0)
                a1[i] = Float(-2 * cos(w) / a0)
                a2[i] = Float((1 - alpha) / a0)
                i += 1
            }
        }

        mutating func process(_ input: Float) -> Float {
            var x = input, i = 0
            while i < 3 {
                let y = b[i] * x + z1[i]
                z1[i] = 2 * b[i] * x - a1[i] * y + z2[i]
                z2[i] = b[i] * x - a2[i] * y
                x = y
                i += 1
            }
            return x
        }
    }

    /// 同一個取樣率的一組共振器，八個一批。
    private struct Stage: Sendable {
        struct Cell: Sendable {
            var pr = SIMD8<Float>(), pi = SIMD8<Float>(), gain = SIMD8<Float>()
            var xr = SIMD8<Float>(), xi = SIMD8<Float>(), yr = SIMD8<Float>(), yi = SIMD8<Float>()
        }
        var filter: LowPass
        let factor: Int
        var skipped = 0
        let first: Int, count: Int
        var cells: [Cell]

        init(first: Int, count: Int, cut: Double, inputRate: Double, factor: Int, tuning: Tuning) {
            filter = LowPass(hz: cut, rate: inputRate)
            self.factor = factor
            self.first = first
            self.count = count
            cells = [Cell](repeating: Cell(), count: (count + 7) / 8)
            let rate = inputRate / Double(factor)
            var i = 0
            while i < count {
                let radius = exp(-1 / (NoteBank.timeConstant(first + i, tuning) * rate)), angle = 2 * Double.pi * NoteBank.hertz(first + i) / rate
                cells[i / 8].pr[i % 8] = Float(radius * cos(angle))
                cells[i / 8].pi[i % 8] = Float(radius * sin(angle))
                cells[i / 8].gain[i % 8] = Float((1 - radius) * (1 - radius) * 2 * NoteBank.tilt(first + i, tuning))
                i += 1
            }
        }

        /// 餵一個樣本；輪到降低取樣率後的一格時回傳低通後的值。
        mutating func push(_ x: Float) -> Float? {
            let low = filter.process(x)
            skipped += 1
            guard skipped >= factor else { return nil }
            skipped = 0
            var i = 0
            while i < cells.count {
                var c = cells[i]
                let r = c.xr * c.pr - c.xi * c.pi + low, m = c.xr * c.pi + c.xi * c.pr
                c.xr = r
                c.xi = m
                let s = c.yr * c.pr - c.yi * c.pi + r
                c.yi = c.yr * c.pi + c.yi * c.pr + m
                c.yr = s
                cells[i] = c
                i += 1
            }
            return low
        }

        func read(into values: inout [Float]) {
            var i = 0
            while i < count {
                let c = cells[i / 8], k = i % 8
                values[first + i] = (c.yr[k] * c.yr[k] + c.yi[k] * c.yi[k]).squareRoot() * c.gain[k]
                i += 1
            }
        }
    }

    // MARK: - 狀態

    private struct Voice: Sendable {
        var isOn = false
        var level: Float = NoteBank.bottom
        var peak: Float = NoteBank.bottom
        /// 開始持續超過門檻後幾格。
        var held = 0
        var quiet = 0
        /// 最近幾格的音量（dB），用來找起音。
        var past = SIMD8<Float>(repeating: NoteBank.bottom)
    }

    private static let bottom: Float = -160
    /// 振幅低於這裡（約 −76 dBFS）就是沒有聲音。
    private static let floor: Float = 1.6e-4
    private let tuning: Tuning
    private let templates: [Float]
    private var stages: [Stage] = []
    private var magnitude = [Float](repeating: 0, count: binCount)
    private var model = [Float](repeating: 0, count: binCount)
    private var activation = [Float](repeating: 0, count: parts)
    private var gradient = [Float](repeating: 0, count: parts)
    private var voices = [Voice](repeating: Voice(), count: keyCount)
    private var reference: Float = 0
    private var hopLength = 480
    private var filled = 0
    private var cursor = 0
    /// 每個琴鍵 0...1：0 沒有在響，否則是相對於目前最大聲的音的強度。
    public private(set) var notes = [Float](repeating: 0, count: keyCount)
    /// 上次 `clearStrikes()` 之後剛被按下的鍵：0 沒有，否則是 0...1 的力度。
    public private(set) var strikes = [Float](repeating: 0, count: keyCount)

    public init(sampleRate: Double = 48_000) { self.init(sampleRate: sampleRate, tuning: Tuning(), templates: Self.standardTemplates) }

    /// 樣板和取樣率無關，整個行程只算一次。
    private static let standardTemplates = makeTemplates(Tuning())

    /// 調整參數用。
    init(sampleRate: Double, tuning: Tuning, templates: [Float]? = nil) {
        self.tuning = tuning
        self.templates = templates ?? Self.makeTemplates(tuning)
        setSampleRate(sampleRate)
    }

    /// 取樣率（Hz）改變時重新計算濾波器並清空狀態；非正或非有限值忽略。
    public mutating func setSampleRate(_ rate: Double) {
        guard rate.isFinite, rate > 0 else { return }
        let first = max(1, Int((rate / 24_000).rounded())), high = rate / Double(first)
        // 24 kHz 給 1.4 kHz 以上、6 kHz 給 350 Hz 以上、1.5 kHz 給其餘的低音。
        stages = [
            Stage(first: 69, count: Self.binCount - 69, cut: 10_000, inputRate: rate, factor: first, tuning: tuning),
            Stage(first: 45, count: 24, cut: 1_900, inputRate: high, factor: 4, tuning: tuning),
            Stage(first: 0, count: 45, cut: 450, inputRate: high / 4, factor: 4, tuning: tuning),
        ]
        hopLength = max(1, Int((Self.hopSeconds * rate).rounded()))
        reset()
    }

    /// 回到剛開始聽的狀態。
    public mutating func reset() {
        var i = 0
        while i < stages.count {
            var k = 0
            while k < stages[i].cells.count {
                stages[i].cells[k].xr = .zero; stages[i].cells[k].xi = .zero
                stages[i].cells[k].yr = .zero; stages[i].cells[k].yi = .zero
                k += 1
            }
            stages[i].filter.z1 = .zero
            stages[i].filter.z2 = .zero
            stages[i].skipped = 0
            i += 1
        }
        i = 0
        while i < activation.count { activation[i] = 0; i += 1 }
        i = 0
        while i < Self.keyCount { voices[i] = Voice(); notes[i] = 0; strikes[i] = 0; i += 1 }
        reference = 0
        filled = 0
        cursor = 0
    }

    /// 宿主拿走 `strikes` 之後呼叫，下一段重新開始收集。
    public mutating func clearStrikes() {
        var key = 0
        while key < Self.keyCount { strikes[key] = 0; key += 1 }
    }

    /// 接著處理新的單聲道樣本；`notes` 會更新到這段樣本的結尾。
    public mutating func process(_ samples: UnsafeBufferPointer<Float>) {
        var index = 0
        while index < samples.count {
            let x = samples[index].isFinite ? min(8, max(-8, samples[index])) : 0
            if let a = stages[0].push(x), let b = stages[1].push(a) { _ = stages[2].push(b) }
            filled += 1
            if filled >= hopLength {
                filled = 0
                hop()
            }
            index += 1
        }
    }

    private mutating func hop() {
        var i = 0
        while i < stages.count { stages[i].read(into: &magnitude); i += 1 }
        var total: Float = 0
        vDSP_sve(magnitude, 1, &total, vDSP_Length(Self.binCount))
        guard total.isFinite else { reset(); return }
        decompose(total)
        track()
    }

    /// 把振幅拆成樣板的和（KL 散度的乘法更新），從上一格的答案接著做。
    private mutating func decompose(_ total: Float) {
        let parts = Self.parts, bins = Self.binCount
        // 上一格完全沒有的音也要長得出來。
        var seed = total / Float(parts) * 0.5 + 1e-9, i = 0
        while i < parts { activation[i] = max(activation[i], seed); i += 1 }
        seed = max(1e-9, total * 1e-5)
        let hum = 1 / (1 + tuning.hum), hiss = 1 / (1 + tuning.hiss)
        var loudest: Float = 0, pass = 0
        while pass < tuning.passes {
            vDSP_mmul(activation, 1, templates, 1, &model, 1, 1, vDSP_Length(bins), vDSP_Length(parts))
            i = 0
            while i < bins { model[i] = magnitude[i] / (model[i] + seed); i += 1 }
            vDSP_mmul(templates, 1, model, 1, &gradient, 1, vDSP_Length(parts), 1, vDSP_Length(bins))
            // 越小聲的音扣得越多：同一堆泛音寧可由一個音全部解釋，不要拆成好幾個小音。
            var key = 0, next: Float = 0
            while key < Self.keyCount {
                let amount = loudness(key), shrink = 1 / (1 + tuning.sparsity * min(6, (loudest / max(1e-9, amount)).squareRoot()))
                next = max(next, amount)
                var timbre = 0
                i = key * Self.timbres
                while timbre < Self.timbres { activation[i + timbre] *= gradient[i + timbre] * shrink; timbre += 1 }
                key += 1
            }
            loudest = next
            i = Self.keyCount * Self.timbres
            while i < Self.keyCount * Self.timbres + Self.hums { activation[i] *= gradient[i] * hum; i += 1 }
            while i < parts { activation[i] *= gradient[i] * hiss; i += 1 }
            pass += 1
        }
    }

    /// 某個琴鍵附近的寬頻噪音。
    private func noise(around key: Int) -> Float {
        let first = Self.keyCount * Self.timbres + Self.hums, position = Float(key) / 7.7
        let i = min(Self.noises - 2, Int(position)), t = position - Float(i)
        return activation[first + i] * (1 - t) + activation[first + i + 1] * t
    }

    /// 半音距離剛好是低音的第 2 個以上的泛音。
    private static let partials = [12, 19, 24, 28, 31, 34, 36, 38, 40, 42, 43, 45, 46, 47, 48, 50, 52]

    /// 只是某個正在響的低音的泛音。
    private func isShadowed(_ key: Int, _ level: Float) -> Bool {
        var i = 0
        while i < Self.partials.count {
            let lower = key - Self.partials[i]
            if lower >= 0, voices[lower].isOn, level < voices[lower].level - tuning.shadow - min(6, Float(i)) { return true }
            i += 1
        }
        return false
    }

    private func loudness(_ key: Int) -> Float {
        let i = key * Self.timbres
        return activation[i] + activation[i + 1] + activation[i + 2] + activation[i + 3]
    }

    private mutating func track() {
        var loudest: Float = 0, key = 0
        while key < Self.keyCount { loudest = max(loudest, loudness(key)); key += 1 }
        var drums: Float = 0
        key = Self.keyCount * Self.timbres
        while key < Self.parts { drums += activation[key]; key += 1 }
        // 參考音量：立刻跟上，之後每秒退 4 dB 左右。
        reference = max(loudest, drums * tuning.masking, reference * 0.9955)
        let top = Self.decibel(max(Self.floor, reference))
        cursor = (cursor + 1) & 7
        var sounding = 0
        key = 0
        while key < Self.keyCount {
            var voice = voices[key]
            let amount = loudness(key)
            let level = amount < Self.floor * 0.12 ? Self.bottom : Self.decibel(amount)
            let below = key > 0 ? loudness(key - 1) : 0, above = key < Self.keyCount - 1 ? loudness(key + 1) : 0
            let lowest = voice.past.min()
            voice.past[cursor] = level
            let gap = top - level
            if voice.isOn {
                voice.peak = max(level, voice.peak - 0.02)
                let gone = gap > tuning.stop || level < voice.peak - tuning.fall || amount < max(below, above) * 0.5 || isShadowed(key, level + 8)
                voice.quiet = gone ? voice.quiet + 1 : 0
                voice.held += 1
                // 大鼓蓋過去的那一下不算放開，光才不會碎成一段一段。
                // 剛按下就站不住的多半是噪音，早點放掉。
                if voice.quiet >= (voice.held < 12 ? 3 : 7) { voice.isOn = false; voice.held = 0 }
            } else {
                let clear = gap < tuning.start && amount > max(below, above) && amount > noise(around: key) * tuning.noise
                    && !isShadowed(key, level)
                voice.held = clear ? voice.held + 1 : 0
                let wait = 1 + Int(min(8, drums / max(1e-9, amount) * tuning.crash))
                if clear && voice.held >= wait && (level - lowest > tuning.rise || voice.held >= tuning.patience) {
                    voice.isOn = true
                    voice.peak = level
                    voice.quiet = 0
                }
            }
            voice.level = level
            voices[key] = voice
            if voice.isOn { sounding += 1 }
            key += 1
        }
        while sounding > tuning.voices {
            var weakest = -1
            key = 0
            while key < Self.keyCount {
                if voices[key].isOn && (weakest < 0 || voices[key].level < voices[weakest].level) { weakest = key }
                key += 1
            }
            guard weakest >= 0 else { break }
            voices[weakest].isOn = false
            voices[weakest].held = 0
            sounding -= 1
        }
        key = 0
        while key < Self.keyCount {
            let before = notes[key]
            notes[key] = voices[key].isOn ? min(1, max(0.08, 1 - (top - voices[key].level) / (tuning.stop + 3))) : 0
            if before == 0, notes[key] > 0 { strikes[key] = max(strikes[key], notes[key]) }
            key += 1
        }
    }

    private static func decibel(_ value: Float) -> Float { 20 * log10f(max(1e-8, value)) }
}
