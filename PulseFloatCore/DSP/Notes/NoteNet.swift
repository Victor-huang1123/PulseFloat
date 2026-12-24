import Accelerate
import Foundation

/// 聽音網路：每格吃一張 `NoteSpectrum`，吐出 88 個琴鍵各自「剛被按下」「正在響」「多大聲」的分數。
///
/// 所有琴鍵共用同一組權重；每一層只看固定的幾個位置：往回幾格、往旁邊幾個半音（泛音剛好落在那裡）。
/// 只看過去，所以可以逐格算；過去的中間結果留在環狀記憶裡。權重由 `Tools/PianoEars` 訓練。
struct NoteNet: Sendable {
    static let keys = NoteBank.keyCount
    /// 輸出的三列：剛被按下、正在響、多大聲。
    static let heads = 3

    /// 看哪裡：往回幾格、往高音幾個半音；channel 為 nil 表示那個位置的所有通道。
    struct Reach: Sendable {
        let back: Int, shift: Int
        var channel: Int?
    }

    struct Layer: Sendable {
        let inputs: Int, outputs: Int
        let reach: [Reach]
        /// 加回自己的輸入。
        var isResidual = false
        /// 每個琴鍵有自己的偏移量，否則每個通道一個。
        var hasKeyBias = false

        /// 每個琴鍵的輸入個數。
        var columns: Int { reach.reduce(0) { $0 + ($1.channel == nil ? inputs : 1) } }
        var depth: Int { (reach.map(\.back).max() ?? 0) + 1 }
        var margin: Int { reach.map { abs($0.shift) }.max() ?? 0 }
        var biases: Int { hasKeyBias ? outputs * NoteNet.keys : outputs }
    }

    /// 網路的形狀；訓練工具照著它建圖。
    static let layers: [Layer] = {
        func across(_ shifts: [Int]) -> [Reach] { shifts.map { Reach(back: 0, shift: $0) } }
        func along(_ step: Int, _ count: Int) -> [Reach] { (0..<count).map { Reach(back: $0 * step, shift: 0) } }
        return [
            Layer(inputs: NoteSpectrum.views * NoteSpectrum.phases, outputs: 56, reach: partials, hasKeyBias: true),
            Layer(inputs: 56, outputs: 48, reach: across([-31, -28, -24, -19, -12, -2, -1, 0, 1, 2, 12, 19, 24, 28, 31])),
            Layer(inputs: 48, outputs: 48, reach: along(1, 4), isResidual: true),
            Layer(inputs: 48, outputs: 48, reach: along(3, 3), isResidual: true),
            Layer(inputs: 48, outputs: 48, reach: across([-24, -19, -12, -1, 0, 1, 12, 19, 24]), isResidual: true),
            Layer(inputs: 48, outputs: 48, reach: along(6, 3), isResidual: true),
            Layer(inputs: 48, outputs: 48, reach: along(11, 3), isResidual: true),
            Layer(inputs: 48, outputs: 48, reach: across([-19, -12, -1, 0, 1, 12, 19]), isResidual: true),
            Layer(inputs: 48, outputs: 48, reach: along(2, 3), isResidual: true),
            Layer(inputs: 48, outputs: 48, reach: across([-28, -24, -19, -12, -1, 0, 1, 12, 19, 24, 28]), isResidual: true),
            Layer(inputs: 48, outputs: heads, reach: across([0])),
        ]
    }()

    /// 第一層：每個琴鍵從頻譜上取自己的泛音，以及半倍頻（用來認出低八度的音）附近的格子。
    private static let partials: [Reach] = {
        // 倍數、往下幾格、往上幾格；弦有勁度，越高的泛音越往上偏。
        let ranges: [(Double, Int, Int)] = [
            (0.5, 1, 1), (1, 4, 4), (1.5, 1, 1), (2, 1, 2), (2.5, 0, 1), (3, 1, 2), (3.5, 0, 1), (4, 1, 2), (5, 1, 2),
            (6, 1, 3), (7, 0, 3), (8, 0, 3), (9, 0, 2), (10, 0, 3), (12, 0, 3),
        ]
        var reach: [Reach] = []
        for (view, back) in [(0, 0), (0, 3), (1, 0), (1, 1), (1, 2), (1, 4)] {
            for (multiple, below, above) in ranges {
                let center = Int((36 * log2(multiple)).rounded())
                for bin in center - below...center + above {
                    // 琴鍵 k 的中心在第 3k + 1 格。
                    let place = bin + 1, shift = Int((Double(place) / 3).rounded(.down))
                    reach.append(Reach(back: back, shift: shift, channel: view * NoteSpectrum.phases + place - shift * 3))
                }
            }
        }
        return reach
    }()

    static let weightCount = layers.reduce(0) { $0 + $1.columns * $1.outputs + $1.biases }
    /// 所有層往回看的格數總和：安靜這麼久之後，記憶裡就只剩安靜。
    static let memory = layers.reduce(0) { $0 + $1.depth - 1 }

    // MARK: - 執行

    /// 一層執行時要的數字：大小、在 `past` 與 `weights` 裡的位置，以及每個輸入往回幾格、在那一格的哪裡。
    private struct Plan: Sendable {
        let inputs: Int, outputs: Int, depth: Int, margin: Int, width: Int
        let past: Int, matrix: Int, bias: Int
        let isResidual: Bool, hasKeyBias: Bool
        let back: [Int], offset: [Int]
    }

    /// 矩陣轉成「輸入 × 輸出」：這樣排，`cblas_sgemm` 不必另外配置記憶體重排。
    private let weights: [Float]
    private let plans: [Plan]
    private let cycle: Int
    private var past: [Float]
    /// 長時間沒有聲音時的 `past`：每一格都一樣，所以和 `now` 走到哪裡無關。
    private var quiet: [Float] = []
    private var gathered: [Float]
    /// 最後一格的分數（尚未經過 sigmoid）在最前面：`heads` 列，每列 88 個；後面是暫存空間。
    private(set) var result: [Float]
    private var now = 0

    /// weights 每層依序是「輸出 × 輸入」的矩陣與偏移量；總數不是 `weightCount` 時回傳 nil。
    init?(weights: [Float]) {
        guard weights.count == Self.weightCount else { return nil }
        var turned = weights
        var plans: [Plan] = [], place = 0, at = 0, cycle = 1
        for (index, layer) in Self.layers.enumerated() {
            let width = (index == 0 ? NoteSpectrum.semitones : Self.keys) + 2 * layer.margin
            var back: [Int] = [], offset: [Int] = []
            for reach in layer.reach {
                for channel in reach.channel.map({ $0...$0 }) ?? 0...layer.inputs - 1 {
                    back.append(reach.back)
                    offset.append(channel * width + layer.margin + reach.shift)
                }
            }
            let matrix = layer.columns * layer.outputs
            weights.withUnsafeBufferPointer { source in
                turned.withUnsafeMutableBufferPointer { target in
                    guard let a = source.baseAddress, let b = target.baseAddress else { return }
                    vDSP_mtrans(a + at, 1, b + at, 1, vDSP_Length(layer.columns), vDSP_Length(layer.outputs))
                }
            }
            plans.append(Plan(inputs: layer.inputs, outputs: layer.outputs, depth: layer.depth, margin: layer.margin, width: width,
                              past: place, matrix: at, bias: at + matrix, isResidual: layer.isResidual, hasKeyBias: layer.hasKeyBias,
                              back: back, offset: offset))
            place += width * layer.inputs * layer.depth
            at += matrix + layer.biases
            // 每一層的環長度都要整除整個週期。
            var a = cycle, b = layer.depth
            while b != 0 { (a, b) = (b, a % b) }
            cycle *= layer.depth / a
        }
        self.weights = turned
        self.plans = plans
        self.cycle = cycle
        past = [Float](repeating: 0, count: place)
        gathered = [Float](repeating: 0, count: (Self.layers.map(\.columns).max() ?? 0) * Self.keys)
        result = [Float](repeating: 0, count: (Self.layers.map(\.outputs).max() ?? 0) * Self.keys)
        // 先聽一段安靜，記憶才會和長時間沒聲音時一樣。
        let nothing = [Float](repeating: 0, count: NoteSpectrum.frameCount)
        for _ in 0...Self.memory { step(nothing) }
        quiet = past
    }

    /// 回到剛開始聽的狀態。
    mutating func reset() {
        quiet.withUnsafeBufferPointer { quiet in
            past.withUnsafeMutableBufferPointer { past in
                guard let from = quiet.baseAddress, let to = past.baseAddress else { return }
                to.update(from: from, count: past.count)
            }
        }
    }

    /// 最後一層看到的東西：`ear` 個通道，每個 88 鍵。
    static let ear = layers[layers.count - 1].inputs

    /// 每個通道在 88 鍵上的平均與最大值：聽得出是什麼樣的聲音，和彈了哪些音無關。target 要有 `ear * 2` 個。
    func summarize(into target: inout [Float]) {
        past.withUnsafeBufferPointer { past in
            target.withUnsafeMutableBufferPointer { target in
                guard let x = past.baseAddress, let y = target.baseAddress, let last = plans.last else { return }
                var i = 0
                while i < Self.ear {
                    let row = x + last.past + i * last.width
                    vDSP_meanv(row, 1, y + i, vDSP_Length(Self.keys))
                    vDSP_maxv(row, 1, y + Self.ear + i, vDSP_Length(Self.keys))
                    i += 1
                }
            }
        }
    }

    /// 接著聽一格（`NoteSpectrum.frame`）。
    mutating func step(_ spectrum: [Float]) {
        let now = now
        spectrum.withUnsafeBufferPointer { input in
            weights.withUnsafeBufferPointer { weights in
                past.withUnsafeMutableBufferPointer { past in
                    gathered.withUnsafeMutableBufferPointer { gathered in
                        result.withUnsafeMutableBufferPointer { result in
                            guard let x = input.baseAddress, let w = weights.baseAddress, let p = past.baseAddress,
                                  let g = gathered.baseAddress, let y = result.baseAddress else { return }
                            Self.put(x, NoteSpectrum.semitones, plans[0], now, p)
                            var index = 0, zero: Float = 0
                            while index < plans.count {
                                Self.run(plans[index], now, p, w, g, y)
                                if index + 1 < plans.count {
                                    vDSP_vthres(y, 1, &zero, y, 1, vDSP_Length(plans[index].outputs * Self.keys))
                                    Self.put(y, Self.keys, plans[index + 1], now, p)
                                }
                                index += 1
                            }
                        }
                    }
                }
            }
        }
        self.now = now + 1 == cycle ? 0 : now + 1
    }

    /// 把一格結果（每個通道 count 個）存進下一層的記憶。
    private static func put(_ x: UnsafePointer<Float>, _ count: Int, _ plan: Plan, _ now: Int, _ past: UnsafeMutablePointer<Float>) {
        let slot = past + plan.past + (now % plan.depth) * plan.inputs * plan.width + plan.margin
        var channel = 0
        while channel < plan.inputs {
            (slot + channel * plan.width).update(from: x + channel * count, count: count)
            channel += 1
        }
    }

    private static func run(_ plan: Plan, _ now: Int, _ past: UnsafePointer<Float>, _ weights: UnsafePointer<Float>,
                            _ gathered: UnsafeMutablePointer<Float>, _ result: UnsafeMutablePointer<Float>) {
        let columns = plan.offset.count, frame = plan.inputs * plan.width, here = now % plan.depth, bias = weights + plan.bias
        var i = 0
        while i < columns {
            let slot = (here - plan.back[i] + plan.depth) % plan.depth
            (gathered + i * keys).update(from: past + plan.past + slot * frame + plan.offset[i], count: keys)
            i += 1
        }
        cblas_sgemm(CblasRowMajor, CblasTrans, CblasNoTrans, Int32(plan.outputs), Int32(keys), Int32(columns), 1,
                    weights + plan.matrix, Int32(plan.outputs), gathered, Int32(keys), 0, result, Int32(keys))
        if plan.hasKeyBias { vDSP_vadd(result, 1, bias, 1, result, 1, vDSP_Length(plan.outputs * keys)) }
        let own = past + plan.past + here * frame + plan.margin
        i = 0
        while i < plan.outputs {
            let row = result + i * keys
            if !plan.hasKeyBias { vDSP_vsadd(row, 1, bias + i, row, 1, vDSP_Length(keys)) }
            if plan.isResidual { vDSP_vadd(row, 1, own + i * plan.width, 1, row, 1, vDSP_Length(keys)) }
            i += 1
        }
    }
}
