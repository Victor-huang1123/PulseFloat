import Accelerate
import Foundation

/// 聽得出現在是不是有人在彈鋼琴或電鋼琴：把 `NoteNet` 最後一層看到的東西平均一小段時間，再交給一個小分類器。
///
/// 要的是鋼琴自己在彈；整個樂團、其他樂器、說話、噪音都不算。權重和網路放在同一個檔案，由同一套工具接著訓練。
struct PianoEar: Sendable {
    /// 每一格看什麼：網路每個通道的平均與最大、八個音域各有多像「剛按下」「正在響」、同時有幾個音、長短兩種窗的頻譜輪廓，
    /// 以及按下之後的音：有幾個、總共變大了幾分貝、有幾個在變大。
    private static let registers = 8, contour = 12
    private static let features = NoteNet.ear * 2 + registers * 2 + 2 + contour * NoteSpectrum.views + 3
    /// 輸入：這些東西在長短兩段時間裡的平均，再加上兩段時間裡每個音平均變大幾分貝、變大的佔幾成。
    static let inputs = features * 2 + 4
    static let hidden = 12
    /// 每個輸入的平均與倍率、第一層的矩陣與偏移量、第二層。
    static let weightCount = inputs * 2 + inputs * hidden + hidden + hidden + 1
    /// 長短兩種平均各多久（格，每格 10 毫秒）。
    private static let spans: (Float, Float) = (120, 25)

    private let weights: [Float]
    private var summary = [Float](repeating: 0, count: features)
    private(set) var average = [Float](repeating: 0, count: inputs)
    /// 每個鍵按下之後過了幾格。
    private var ages = [Int](repeating: 0, count: NoteBank.keyCount)
    /// 聽了幾格；剛開始聽時平均值要按實際聽到的長度算。
    private var heard: Float = 0
    /// 聽滿半秒才說得出來。
    var isReady: Bool { heard >= 50 }
    /// 有多確定是鋼琴 0...1；聽滿半秒之前是 0。
    private(set) var certainty: Float = 0

    /// 權重個數不對時回傳 nil。
    init?(weights: [Float]) {
        guard weights.count == Self.weightCount else { return nil }
        self.weights = weights
    }

    mutating func reset() {
        vDSP_vclr(&average, 1, vDSP_Length(average.count))
        var key = 0
        while key < ages.count { ages[key] = 0; key += 1 }
        (heard, certainty) = (0, 0)
    }

    /// 接著聽一格：`net` 剛走完的那一步，以及餵給它的頻譜。
    mutating func listen(_ net: NoteNet, _ spectrum: NoteSpectrum) {
        net.summarize(into: &summary)
        look(net.result, spectrum.frame)
        follow(net.result, spectrum)
        heard += 1
        let count = vDSP_Length(summary.count)
        average.withUnsafeMutableBufferPointer { average in
            guard let slow = average.baseAddress else { return }
            var share = 1 / min(heard, Self.spans.0)
            vDSP_vintb(slow, 1, summary, 1, &share, slow, 1, count)
            share = 1 / min(heard, Self.spans.1)
            vDSP_vintb(slow + summary.count, 1, summary, 1, &share, slow + summary.count, 1, count)
        }
        // 每個音平均變大多少，要用兩段時間各自的總數去除。
        var span = 0
        while span < 2 {
            let end = (span + 1) * Self.features, count = average[end - 3] + 0.05
            average[Self.features * 2 + span * 2] = average[end - 2] / count
            average[Self.features * 2 + span * 2 + 1] = average[end - 1] / count
            span += 1
        }
        if isReady { certainty = judge(average) }
    }

    /// 按下 0.15 秒之後還在響的音是變大還是變小：鋼琴只會越來越小聲，弦樂、管樂、風琴、歌聲會維持或變大。
    private mutating func follow(_ scores: [Float], _ spectrum: NoteSpectrum) {
        var held: Float = 0, change: Float = 0, rising: Float = 0, key = 0
        while key < ages.count {
            ages[key] = scores[key] > -1 ? 0 : ages[key] + 1
            if ages[key] >= 15, scores[ages.count + key] > 0 {
                let drift = min(6, max(-6, spectrum.drift(of: key)))
                held += 1
                change += drift
                if drift > 0.5 { rising += 1 }
            }
            key += 1
        }
        (summary[Self.features - 3], summary[Self.features - 2], summary[Self.features - 1]) = (held, change, rising)
    }

    /// 彈在哪個音域、同時幾個音、聲音亮不亮。
    private mutating func look(_ scores: [Float], _ spectrum: [Float]) {
        let keys = NoteBank.keyCount, band = keys / Self.registers, place = NoteNet.ear * 2, totals = place + Self.registers * 2
        var head = 0
        while head < 2 {
            var register = 0, sum: Float = 0
            while register < Self.registers {
                var most: Float = 0, key = register * band
                while key < (register + 1) * band {
                    let likely = 1 / (1 + expf(-scores[head * keys + key]))
                    most = max(most, likely)
                    sum += likely
                    key += 1
                }
                summary[place + head * Self.registers + register] = most
                register += 1
            }
            summary[totals + head] = sum
            head += 1
        }
        let wide = NoteSpectrum.semitones / Self.contour, row = NoteSpectrum.phases * NoteSpectrum.semitones
        spectrum.withUnsafeBufferPointer { spectrum in
            guard let x = spectrum.baseAddress else { return }
            var i = 0
            while i < Self.contour * NoteSpectrum.views {
                // 每個半音三格裡正中間的那一格。
                let start = i / Self.contour * row + NoteSpectrum.semitones + i % Self.contour * wide
                vDSP_meanv(x + start, 1, &summary[totals + 2 + i], vDSP_Length(wide))
                i += 1
            }
        }
    }

    /// 平均值像不像鋼琴。
    func judge(_ average: [Float]) -> Float {
        weights.withUnsafeBufferPointer { weights in
            average.withUnsafeBufferPointer { average in
                guard let w = weights.baseAddress, let x = average.baseAddress else { return 0 }
                let scale = w + Self.inputs, matrix = scale + Self.inputs, bias = matrix + Self.inputs * Self.hidden, last = bias + Self.hidden
                var out = last[Self.hidden], i = 0
                while i < Self.hidden {
                    var sum = bias[i], k = 0
                    let row = matrix + i * Self.inputs
                    while k < Self.inputs { sum += row[k] * (x[k] - w[k]) * scale[k]; k += 1 }
                    out += last[i] * tanhf(sum)
                    i += 1
                }
                return 1 / (1 + expf(-out))
            }
        }
    }
}
