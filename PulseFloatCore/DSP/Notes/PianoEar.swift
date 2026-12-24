import Accelerate
import Foundation

/// 聽得出現在是不是有人在彈鋼琴或電鋼琴：把 `NoteNet` 最後一層看到的東西平均一小段時間，再交給一個小分類器。
///
/// 要的是鋼琴自己在彈；整個樂團、其他樂器、說話、噪音都不算。權重和網路放在同一個檔案，由同一套工具接著訓練。
struct PianoEar: Sendable {
    /// 輸入：每個通道的平均、最大值，各看長短兩種時間。
    static let inputs = NoteNet.ear * 4
    static let hidden = 12
    /// 每個輸入的平均與倍率、第一層的矩陣與偏移量、第二層。
    static let weightCount = inputs * 2 + inputs * hidden + hidden + hidden + 1
    /// 長短兩種平均各多久（格，每格 10 毫秒）。
    private static let spans: (Float, Float) = (120, 25)

    private let weights: [Float]
    private var summary = [Float](repeating: 0, count: NoteNet.ear * 2)
    private(set) var average = [Float](repeating: 0, count: inputs)
    /// 聽了幾格；剛開始聽時平均值要按實際聽到的長度算。
    private var heard: Float = 0
    /// 有多確定是鋼琴 0...1；聽不到半秒之前是 0。
    private(set) var certainty: Float = 0

    /// 權重個數不對時回傳 nil。
    init?(weights: [Float]) {
        guard weights.count == Self.weightCount else { return nil }
        self.weights = weights
    }

    mutating func reset() {
        vDSP_vclr(&average, 1, vDSP_Length(average.count))
        (heard, certainty) = (0, 0)
    }

    /// 接著聽一格：`net` 剛走完的那一步。
    mutating func listen(_ net: NoteNet) {
        net.summarize(into: &summary)
        heard += 1
        let count = vDSP_Length(summary.count)
        average.withUnsafeMutableBufferPointer { average in
            guard let slow = average.baseAddress else { return }
            var share = 1 / min(heard, Self.spans.0)
            vDSP_vintb(slow, 1, summary, 1, &share, slow, 1, count)
            share = 1 / min(heard, Self.spans.1)
            vDSP_vintb(slow + summary.count, 1, summary, 1, &share, slow + summary.count, 1, count)
        }
        if heard >= 50 { certainty = judge(average) }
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
