import Foundation
import Metal
import MetalPerformanceShaders
import MetalPerformanceShadersGraph

/// 照 `NoteNet.layers` 建圖、用 Adam 訓練。一步拆成好幾小段，每段只占用 GPU 十毫秒左右就休息，電腦才不會變慢。
final class Trainer {
    private let graph = MPSGraph(), device: MTLDevice, queue: MTLCommandQueue
    private let batch: Int, length: Int, scored: Int
    private let features: MPSGraphTensor, answers: MPSGraphTensor, rate: MPSGraphTensor
    private var weights: [MPSGraphTensor] = [], averages: [MPSGraphTensor] = []
    private var losses: [MPSGraphTensor] = [], collects: [MPSGraphOperation] = [], updates: [MPSGraphOperation] = [], logits: MPSGraphTensor?
    private var step = 0
    /// 上一個 GPU 命令從送出到做完的秒數；之後要休息多久由它決定。
    private(set) var burst = 0.0

    /// initial：從這組權重接著練；nil 就隨機開始。
    init?(batch: Int, scored: Int, initial: [Float]?, seed: UInt64) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        self.batch = batch
        self.scored = scored
        length = scored + NoteNet.memory
        features = graph.placeholder(shape: [batch, length, NoteSpectrum.frameCount + 1] as [NSNumber], dataType: .uInt8, name: "features")
        answers = graph.placeholder(shape: [batch, scored, 3, 88] as [NSNumber], dataType: .uInt8, name: "answers")
        rate = graph.placeholder(shape: [1], dataType: .float32, name: "rate")
        var dice = Dice(seed)
        makeVariables(initial, &dice)
        makeLoss(makeNetwork())
        makeUpdates()
    }

    // MARK: - 建圖

    private func constant(_ x: Double) -> MPSGraphTensor { graph.constant(x, dataType: .float32) }
    private func add(_ a: MPSGraphTensor, _ b: MPSGraphTensor) -> MPSGraphTensor { graph.addition(a, b, name: nil) }
    private func multiply(_ a: MPSGraphTensor, _ b: MPSGraphTensor) -> MPSGraphTensor { graph.multiplication(a, b, name: nil) }
    private func shape(_ x: MPSGraphTensor, _ s: [Int]) -> MPSGraphTensor { graph.reshape(x, shape: s as [NSNumber], name: nil) }
    private func variable(_ x: [Float], _ s: [Int]) -> MPSGraphTensor {
        graph.variable(with: x.withUnsafeBytes { Data($0) }, shape: s as [NSNumber], dataType: .float32, name: nil)
    }

    /// 每層兩個變數：輸入 × 輸出的矩陣、偏移量（每鍵一組時是 88 × 輸出）。
    private func makeVariables(_ initial: [Float]?, _ dice: inout Dice) {
        var at = 0
        for (index, layer) in NoteNet.layers.enumerated() {
            let columns = layer.columns, outputs = layer.outputs, rows = layer.hasKeyBias ? 88 : 1
            var matrix = [Float](repeating: 0, count: columns * outputs), bias = [Float](repeating: 0, count: rows * outputs)
            let isLast = index == NoteNet.layers.count - 1
            if let initial {
                for o in 0..<outputs { for c in 0..<columns { matrix[c * outputs + o] = initial[at + o * columns + c] } }
                at += columns * outputs
                for o in 0..<outputs { for k in 0..<rows { bias[k * outputs + o] = initial[at + o * rows + k] } }
                at += rows * outputs
            } else {
                let spread = sqrt(2 / Double(columns)) * (layer.isResidual ? 0.4 : isLast ? 0.3 : 1)
                for i in matrix.indices { matrix[i] = Float(dice.gauss() * spread) }
                // 絕大多數的鍵在絕大多數時刻都沒有被按下。
                if isLast { bias = [-5, -3, 0] }
            }
            weights += [variable(matrix, [columns, outputs]), variable(bias, [rows, outputs])]
            averages += [variable(matrix, [columns, outputs]), variable(bias, [rows, outputs])]
        }
    }

    private func makeNetwork() -> MPSGraphTensor {
        var x = multiply(graph.cast(features, to: .float32, name: "x"), constant(1 / 255.0)), frames = length
        for (index, layer) in NoteNet.layers.enumerated() {
            let after = frames - layer.depth + 1, margin = layer.margin
            let padded = margin > 0 && index > 0
                ? graph.padTensor(x, with: .constant, leftPadding: [0, 0, margin, 0] as [NSNumber], rightPadding: [0, 0, margin, 0] as [NSNumber], constantValue: 0, name: nil) : x
            var parts: [MPSGraphTensor] = [], i = 0
            while i < layer.reach.count {
                // 往回一樣多格的放在一起取。
                let back = layer.reach[i].back, group = layer.reach[i...].prefix { $0.back == back }
                i += group.count
                let slice = graph.sliceTensor(padded, dimension: 1, start: layer.depth - 1 - back, length: after, name: nil)
                guard index == 0 else {
                    parts += group.map { margin == 0 ? slice : graph.sliceTensor(slice, dimension: 2, start: $0.shift + margin, length: 88, name: nil) }
                    continue
                }
                let table = (0..<88).flatMap { key in group.map { reach -> Int32 in
                    let semitone = key + reach.shift
                    guard let channel = reach.channel, semitone >= 0, semitone < NoteSpectrum.semitones else { return Int32(NoteSpectrum.frameCount) }
                    return Int32(channel * NoteSpectrum.semitones + semitone)
                } }
                let places = graph.constant(table.withUnsafeBytes { Data($0) }, shape: [table.count as NSNumber], dataType: .int32)
                parts.append(shape(graph.gather(withUpdatesTensor: slice, indicesTensor: places, axis: 2, batchDimensions: 0, name: nil), [batch, after, 88, group.count]))
            }
            let joined = parts.count == 1 ? parts[0] : graph.concatTensors(parts, dimension: 3, name: nil)
            let product = graph.matrixMultiplication(primary: shape(joined, [batch * after * 88, layer.columns]), secondary: weights[index * 2], name: nil)
            var y = add(shape(product, [batch, after, 88, layer.outputs]), shape(weights[index * 2 + 1], [1, 1, layer.hasKeyBias ? 88 : 1, layer.outputs]))
            if layer.isResidual { y = add(y, graph.sliceTensor(x, dimension: 1, start: layer.depth - 1, length: after, name: nil)) }
            x = index + 1 < NoteNet.layers.count ? graph.reLU(with: y, name: nil) : y
            frames = after
        }
        logits = x
        return x
    }

    private func makeLoss(_ output: MPSGraphTensor) {
        func head(_ i: Int) -> (MPSGraphTensor, MPSGraphTensor) {
            (shape(graph.sliceTensor(output, dimension: 3, start: i, length: 1, name: nil), [batch, scored, 88]),
             shape(graph.sliceTensor(answers, dimension: 2, start: i, length: 1, name: nil), [batch, scored, 88]))
        }
        func equals(_ a: MPSGraphTensor, _ value: Double) -> MPSGraphTensor {
            graph.cast(graph.equal(a, graph.constant(value, dataType: .uInt8), name: nil), to: .float32, name: "equal")
        }
        /// 交叉熵；2 的地方不計分，正確答案是「有」的地方乘上 weight。
        func entropy(_ i: Int, weight: Double) -> (MPSGraphTensor, MPSGraphTensor) {
            let (x, a) = head(i), yes = equals(a, 1), counted = graph.subtraction(constant(1), equals(a, 2), name: nil)
            let size = graph.absolute(with: x, name: nil), soft = graph.logarithm(with: add(constant(1), graph.exponent(with: graph.negative(with: size, name: nil), name: nil)), name: nil)
            let each = add(graph.subtraction(graph.reLU(with: x, name: nil), multiply(x, yes), name: nil), soft)
            return (multiply(multiply(each, counted), add(constant(1), multiply(yes, constant(weight - 1)))), yes)
        }
        let (onset, _) = entropy(0, weight: 1.5), (sounding, on) = entropy(1, weight: 1), (level, target) = head(2)
        let gap = graph.subtraction(graph.sigmoid(with: level, name: nil), multiply(graph.cast(target, to: .float32, name: "level"), constant(1 / 255.0)), name: nil)
        let scale = constant(1 / Double(batch * scored))
        func total(_ x: MPSGraphTensor) -> MPSGraphTensor { multiply(graph.reductionSum(with: x, axes: [0, 1, 2], name: nil), scale) }
        losses = [total(onset), total(sounding), total(multiply(multiply(gap, gap), on))]
    }

    private func makeUpdates() {
        let total = add(add(multiply(losses[0], constant(3)), multiply(losses[1], constant(0.2))), multiply(losses[2], constant(1)))
        let gradients = graph.gradients(of: total, with: weights, name: nil), sizes = weights.map { $0.shape?.map(\.intValue) ?? [] }
        let sums = sizes.map { variable([Float](repeating: 0, count: $0.reduce(1, *)), $0) }
        for (i, sum) in sums.enumerated() { if let slope = gradients[weights[i]] { collects.append(graph.assign(sum, tensor: add(sum, slope), name: nil)) } }
        // 幾小段的梯度取平均；整體太大時縮到 2 以內，一段怪聲音不會把權重帶走。
        let slopes = sums.map { multiply($0, constant(1 / Double(Self.pieces))) }
        var square = constant(0)
        for slope in slopes { square = add(square, graph.reductionSum(with: graph.square(with: slope, name: nil), axes: nil, name: nil)) }
        let clip = graph.minimum(constant(1), graph.division(constant(2), add(graph.squareRoot(with: square, name: nil), constant(1e-6)), name: nil), name: nil)
        for (i, slope) in slopes.enumerated() {
            let zeros = [Float](repeating: 0, count: sizes[i].reduce(1, *)), momentum = variable(zeros, sizes[i]), velocity = variable(zeros, sizes[i])
            let next = graph.adam(currentLearningRate: rate, beta1: constant(0.9), beta2: constant(0.999), epsilon: constant(1e-7),
                                  values: weights[i], momentum: momentum, velocity: velocity, maximumVelocity: nil, gradient: multiply(slope, clip), name: nil)
            let average = add(multiply(averages[i], constant(0.998)), multiply(next[0], constant(0.002)))
            updates += [graph.assign(weights[i], tensor: next[0], name: nil), graph.assign(momentum, tensor: next[1], name: nil), graph.assign(velocity, tensor: next[2], name: nil),
                        graph.assign(averages[i], tensor: average, name: nil), graph.assign(sums[i], tensor: multiply(sums[i], constant(0)), name: nil)]
        }
    }

    // MARK: - 執行

    private func data(_ bytes: UnsafeRawBufferPointer, _ s: [Int], _ type: MPSDataType) -> MPSGraphTensorData {
        MPSGraphTensorData(device: MPSGraphDevice(mtlDevice: device), data: Data(bytes), shape: s as [NSNumber], dataType: type)
    }

    private func run(_ feeds: [MPSGraphTensor: MPSGraphTensorData], _ wanted: [MPSGraphTensor], _ operations: [MPSGraphOperation]) -> [[Float]] {
        guard let raw = queue.makeCommandBuffer() else { return [] }
        let buffer = MPSCommandBuffer(commandBuffer: raw)
        let result = graph.encode(to: buffer, feeds: feeds, targetTensors: wanted, targetOperations: operations, executionDescriptor: nil)
        let last = buffer.rootCommandBuffer, start = Date()
        buffer.commit()
        last.waitUntilCompleted()
        burst = -start.timeIntervalSinceNow
        return wanted.map { tensor in
            var out = [Float](repeating: 0, count: tensor.shape?.reduce(1) { $0 * $1.intValue } ?? 1)
            result[tensor]?.mpsndarray().readBytes(&out, strideBytes: nil)
            return out
        }
    }

    private var inputs: [UInt8] = [], labels: [UInt8] = []

    /// 幾小段合成一步。
    static let pieces = 4

    /// 練一小段，回傳三項誤差（剛按下、正在響、多大聲）；湊滿一步就更新權重。
    func advance(_ shelf: Shelf, learningRate: Double, _ dice: inout Dice) -> [Float] {
        if inputs.isEmpty {
            inputs = [UInt8](repeating: 0, count: batch * length * (NoteSpectrum.frameCount + 1))
            labels = [UInt8](repeating: 0, count: batch * scored * 264)
        }
        shelf.draw(batch, length: length, scored: scored, &dice, features: &inputs, answers: &labels)
        let feeds = [features: inputs.withUnsafeBytes { data($0, [batch, length, NoteSpectrum.frameCount + 1], .uInt8) },
                     answers: labels.withUnsafeBytes { data($0, [batch, scored, 3, 88], .uInt8) }]
        let result = run(feeds, losses, collects).map { $0.first ?? .nan }
        step += 1
        if step % Self.pieces == 0 {
            let n = Double(step / Self.pieces), now = [Float(learningRate * sqrt(1 - pow(0.999, n)) / (1 - pow(0.9, n)))], time = burst
            _ = run([rate: now.withUnsafeBytes { data($0, [1], .float32) }], [], updates)
            burst += time
        }
        return result
    }

    /// 最近幾百步的平均權重，排成 `NoteNet` 要的順序。
    func export() -> [Float] {
        let values = run([:], averages.map { graph.read($0, name: nil) }, [])
        var out: [Float] = []
        for (index, layer) in NoteNet.layers.enumerated() {
            for (part, rows) in [(0, layer.columns), (1, layer.hasKeyBias ? 88 : 1)] {
                for o in 0..<layer.outputs { for r in 0..<rows { out.append(values[index * 2 + part][r * layer.outputs + o]) } }
            }
        }
        return out
    }

    /// 同一段聲音，圖算出來的與 App 逐格算出來的最多差多少。
    func mismatch(_ shelf: Shelf, _ dice: inout Dice) -> Float {
        guard let logits, var net = NoteNet(weights: readWeights()) else { return .infinity }
        shelf.draw(batch, length: length, scored: scored, &dice, features: &inputs, answers: &labels)
        let feeds = [features: inputs.withUnsafeBytes { data($0, [batch, length, NoteSpectrum.frameCount + 1], .uInt8) }]
        let expected = run(feeds, [logits], [])[0], wide = NoteSpectrum.frameCount
        var worst: Float = 0
        for t in 0..<length {
            net.step((0..<wide).map { Float(inputs[t * (wide + 1) + $0]) / 255 })
            guard t >= NoteNet.memory else { continue }
            for key in 0..<88 { for head in 0..<3 { worst = max(worst, abs(net.result[head * 88 + key] - expected[((t - NoteNet.memory) * 88 + key) * 3 + head])) } }
        }
        return worst
    }

    private func readWeights() -> [Float] {
        let kept = averages
        averages = weights
        defer { averages = kept }
        return export()
    }
}
