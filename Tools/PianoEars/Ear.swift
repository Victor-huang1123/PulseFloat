import Foundation

/// 訓練 `PianoEar`：網路已經練好、不再改，只教最後那個小分類器分辨「鋼琴或電鋼琴自己在彈」與其他聲音。
struct EarLesson {
    /// 一種練習：場景、是不是鋼琴、占多少份、答錯時多痛。
    private struct Kind {
        let name: String, scene: Studio.Scene, isPiano: Bool, share: Double, weight: Float
    }
    private struct Sample {
        let x: [Float], kind: Int, song: Int
    }

    private static let kinds = [
        Kind(name: "鋼琴", scene: .solo(nil), isPiano: true, share: 5, weight: 1),
        Kind(name: "電鋼琴", scene: .only(.electric), isPiano: true, share: 1.6, weight: 1),
        Kind(name: "樂團", scene: .crowd, isPiano: false, share: 2, weight: 1.5),
        Kind(name: "鼓與噪音", scene: .empty, isPiano: false, share: 1, weight: 1.5),
        Kind(name: "說話", scene: .talk, isPiano: false, share: 1, weight: 1.5),
        Kind(name: "合成器", scene: .only(.synth), isPiano: false, share: 1, weight: 1),
        Kind(name: "弦樂管樂", scene: .only(.sustained), isPiano: false, share: 1, weight: 1.5),
        Kind(name: "歌聲", scene: .only(.voice), isPiano: false, share: 0.7, weight: 1.5),
        Kind(name: "撥弦", scene: .only(.plucked), isPiano: false, share: 1, weight: 0.6),
        Kind(name: "貝斯", scene: .only(.bass), isPiano: false, share: 0.4, weight: 0.6),
        Kind(name: "木琴鐵琴", scene: .only(.mallet), isPiano: false, share: 0.6, weight: 0.6),
        Kind(name: "大鍵琴", scene: .only(.harpsichord), isPiano: false, share: 0.4, weight: 0.4),
    ]

    let net: NoteNet

    /// songs 首練習曲；回傳 `PianoEar` 的權重。
    func run(songs: Int) -> [Float] {
        let samples = listen(songs)
        // 每七首留一首考試。
        let study = samples.filter { $0.song % 7 != 0 }, exam = samples.filter { $0.song % 7 == 0 }
        print("練習 \(study.count) 段，考試 \(exam.count) 段")
        let weights = train(study)
        if let ear = PianoEar(weights: weights) { report(ear, exam) }
        return weights
    }

    /// 四個執行緒各自寫曲子、讓網路聽、記下平均值。
    private func listen(_ count: Int) -> [Sample] {
        let lock = NSLock(), total = Self.kinds.reduce(0) { $0 + $1.share }
        nonisolated(unsafe) var all: [Sample] = [], next = 0
        DispatchQueue.concurrentPerform(iterations: 4) { _ in
            let studio = Studio()
            while true {
                let number = lock.withLock { next += 1; return next - 1 }
                if number >= count { return }
                var place = (Double(number) * 0.618_034).truncatingRemainder(dividingBy: 1) * total, kind = 0
                while kind < Self.kinds.count - 1, place >= Self.kinds[kind].share { place -= Self.kinds[kind].share; kind += 1 }
                let found = autoreleasepool { collect(studio.record(seed: 1 << 50 &+ UInt64(number), scene: Self.kinds[kind].scene, keepsAudio: true), kind, number) }
                lock.withLock { all += found }
            }
        }
        return all
    }

    /// 每隔一到五秒從頭聽起：App 平常也是聽一下、停一下。
    private func collect(_ song: Song, _ kind: Int, _ number: Int) -> [Sample] {
        guard let ear = PianoEar(weights: [Float](repeating: 0, count: PianoEar.weightCount)) else { return [] }
        var bank = NoteBank(sampleRate: NoteSpectrum.rate, net: net, ear: ear)
        var dice = Dice(UInt64(number) &+ 77), age = 0, until = dice.int(60, 500), idle = 1_000, found: [Sample] = []
        song.audio.withUnsafeBufferPointer { audio in
            for frame in 0..<min(Song.frames, audio.count / NoteSpectrum.hop) {
                let start = frame * NoteSpectrum.hop
                bank.process(UnsafeBufferPointer(rebasing: audio[start..<start + NoteSpectrum.hop]))
                age += 1
                let answers = (frame * 3 + 1) * 88..<(frame * 3 + 2) * 88
                // 沒有音符的場景一直有聲音；有音符的，安靜的地方不算。
                idle = song.strikes.isEmpty && song.optional.isEmpty || song.answers[answers].contains(where: { $0 > 0 }) ? 0 : idle + 1
                if age % 19 == 0, idle < 40, let ear = bank.ear, ear.isReady { found.append(Sample(x: ear.average, kind: kind, song: number)) }
                if age >= until { bank.reset(); age = 0; until = dice.int(60, 500) }
            }
        }
        return found
    }

    // MARK: - 練習

    private func train(_ samples: [Sample]) -> [Float] {
        let inputs = PianoEar.inputs, hidden = PianoEar.hidden
        var mean = [Float](repeating: 0, count: inputs), square = mean
        for s in samples { for k in 0..<inputs { mean[k] += s.x[k]; square[k] += s.x[k] * s.x[k] } }
        for k in 0..<inputs { mean[k] /= Float(samples.count); square[k] = square[k] / Float(samples.count) - mean[k] * mean[k] }
        // 幾乎不動的通道不放大。
        let typical = square.sorted()[inputs / 2], scale = square.map { 1 / sqrt(max($0, typical * 0.02)) }
        let rows = samples.map { s in (0..<inputs).map { (s.x[$0] - mean[$0]) * scale[$0] } }
        var dice = Dice(5), w = (0..<inputs * hidden + hidden + hidden + 1).map { _ in Float(dice.gauss() * 0.05) }
        var first = [Float](repeating: 0, count: w.count), second = first, order = Array(samples.indices), step = 0
        let epochs = 24, batch = 128, matrix = inputs * hidden
        for epoch in 0..<epochs {
            for i in order.indices.reversed() { order.swapAt(i, dice.int(0, i)) }
            var loss: Float = 0
            for start in stride(from: 0, to: order.count - batch, by: batch) {
                var slope = [Float](repeating: 0, count: w.count)
                for n in order[start..<start + batch] {
                    let x = rows[n], kind = Self.kinds[samples[n].kind], wanted: Float = kind.isPiano ? 0.98 : 0.02
                    var middle = [Float](repeating: 0, count: hidden), out = w[matrix + 2 * hidden]
                    for h in 0..<hidden {
                        var sum = w[matrix + h]
                        for k in 0..<inputs { sum += w[h * inputs + k] * x[k] }
                        middle[h] = tanhf(sum)
                        out += middle[h] * w[matrix + hidden + h]
                    }
                    let guess = 1 / (1 + expf(-out)), error = (guess - wanted) * kind.weight
                    loss -= kind.weight * (wanted * logf(max(1e-6, guess)) + (1 - wanted) * logf(max(1e-6, 1 - guess)))
                    slope[matrix + 2 * hidden] += error
                    for h in 0..<hidden {
                        slope[matrix + hidden + h] += error * middle[h]
                        let back = error * w[matrix + hidden + h] * (1 - middle[h] * middle[h])
                        slope[matrix + h] += back
                        for k in 0..<inputs { slope[h * inputs + k] += back * x[k] }
                    }
                }
                step += 1
                let rate = 2e-3 * 0.5 * (1 + cosf(.pi * Float(epoch) / Float(epochs))) + 2e-5
                let a = 1 - powf(0.9, Float(step)), b = 1 - powf(0.999, Float(step))
                for i in w.indices {
                    let g = slope[i] / Float(batch) + (i < matrix ? 2e-4 * w[i] : 0)
                    first[i] = 0.9 * first[i] + 0.1 * g
                    second[i] = 0.999 * second[i] + 0.001 * g * g
                    w[i] -= rate * (first[i] / a) / (sqrtf(second[i] / b) + 1e-8)
                }
            }
            if epoch % 6 == 5 { print(String(format: "  第 %d 輪，誤差 %.4f", epoch + 1, loss / Float(order.count))) }
        }
        return mean + scale + w
    }

    private func report(_ ear: PianoEar, _ samples: [Sample]) {
        for (index, kind) in Self.kinds.enumerated() {
            let mine = samples.filter { $0.kind == index }.map { ear.judge($0.x) }.sorted()
            guard !mine.isEmpty else { continue }
            let above = Double(mine.filter { $0 > 0.5 }.count) / Double(mine.count) * 100
            print(String(format: "  說是鋼琴 %5.1f%%  中位 %.2f  ", above, mine[mine.count / 2]) + kind.name)
        }
    }
}
