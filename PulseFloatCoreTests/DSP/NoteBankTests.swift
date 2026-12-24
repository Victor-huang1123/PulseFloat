@testable import PulseFloatCore
import XCTest

/// 音高偵測：按對鍵、每一下都算到而且只算一次、和弦與八度分得開、鼓聲噪音與靜音不按鍵、結果和音量、取樣率、切塊無關。
final class NoteBankTests: XCTestCase {
    private struct Press { var key: Int, time: Double, length = 0.3 }

    private func hertz(_ key: Int) -> Double { 27.5 * pow(2, Double(key) / 12) }

    /// 帶泛音、慢慢變弱的撥弦聲；放開後 30 毫秒內消失。
    private func play(_ presses: [Press], seconds: Double, gain: Double = 0.1, rate: Double = 48_000) -> [Float] {
        var out = [Float](repeating: 0, count: Int(seconds * rate))
        for press in presses {
            let first = Int(press.time * rate)
            for i in first..<min(out.count, first + Int((press.length + 0.15) * rate)) {
                let t = Double(i - first) / rate
                var sum = 0.0
                for (partial, weight) in [1.0, 0.5, 0.3, 0.2, 0.12, 0.08].enumerated() {
                    let hz = hertz(press.key) * Double(partial + 1)
                    if hz < min(16_000, rate * 0.45) { sum += weight * sin(2 * .pi * hz * t) * exp(-Double(partial) * t) }
                }
                out[i] += Float(sum * gain * exp(-2 * t) * min(1, t / 0.003) * (t > press.length ? exp(-(t - press.length) / 0.03) : 1))
            }
        }
        return out
    }

    /// 每 10 毫秒拿一次 `strikes`，和 App 每幀拿一次一樣。
    private func listen(_ samples: [Float], rate: Double = 48_000, chunk: Int = 480) -> (strikes: [Press], bank: NoteBank) {
        var bank = NoteBank(sampleRate: rate), strikes: [Press] = []
        samples.withUnsafeBufferPointer { buffer in
            var start = 0
            while start < buffer.count {
                let end = min(buffer.count, start + chunk)
                bank.process(UnsafeBufferPointer(rebasing: buffer[start..<end]))
                for key in bank.strikes.indices where bank.strikes[key] > 0 { strikes.append(Press(key: key, time: Double(end) / rate)) }
                bank.clearStrikes()
                start = end
            }
        }
        return (strikes, bank)
    }

    private func pressed(_ bank: NoteBank) -> [Int] { bank.notes.indices.filter { bank.notes[$0] > 0 } }

    func testSingleNotesAcrossTheKeyboardStrikeOnlyTheirOwnKeyWithin90Milliseconds() {
        for key in [16, 24, 31, 39, 48, 55, 62, 70, 79] {
            let (strikes, bank) = listen(play([Press(key: key, time: 0.2, length: 1)], seconds: 0.6))
            XCTAssertEqual(strikes.map(\.key), [key], "琴鍵 \(key)")
            XCTAssertLessThan(strikes.first?.time ?? 1, 0.29, "琴鍵 \(key) 太慢")
            XCTAssertEqual(pressed(bank), [key], "琴鍵 \(key)")
        }
    }

    func testChordStrikesItsThreeKeysOnceAndReleasesThemAfterwards() {
        let chord = [39, 43, 46], samples = play(chord.map { Press(key: $0, time: 0.2, length: 0.4) }, seconds: 1.2)
        XCTAssertEqual(pressed(listen(Array(samples[..<24_000])).bank), chord)
        let (strikes, bank) = listen(samples)
        XCTAssertEqual(strikes.map(\.key).sorted(), chord)
        XCTAssertEqual(pressed(bank), [])
    }

    func testRealOctaveIsTwoKeysButOneLowNoteIsOnlyItself() {
        XCTAssertEqual(listen(play([Press(key: 34, time: 0.2)], seconds: 0.6)).strikes.map(\.key), [34])
        let both = play([Press(key: 34, time: 0.2), Press(key: 46, time: 0.2)], seconds: 0.6)
        XCTAssertEqual(listen(both).strikes.map(\.key).sorted(), [34, 46])
    }

    func testFastRepeatsOfOneKeyAreCountedExactly() {
        // 停下來之後也不能順著節奏多算一下。
        for (key, step) in [(26, 0.1), (32, 0.125), (38, 0.125), (44, 0.125), (56, 0.16)] {
            let presses = (0..<8).map { Press(key: key, time: 0.2 + Double($0) * step, length: step * 0.92) }
            XCTAssertEqual(listen(play(presses, seconds: 0.6 + step * 8)).strikes.map(\.key), Array(repeating: key, count: 8), "琴鍵 \(key)")
        }
    }

    func testDrumsNoiseAndSilenceStrikeAlmostNothing() {
        XCTAssertEqual(listen([Float](repeating: 0, count: 48_000)).strikes.count, 0)
        var seed: UInt32 = 7
        func noise() -> Double {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return Double(Int32(bitPattern: seed)) / Double(Int32.max)
        }
        let hiss = listen((0..<96_000).map { _ in Float(noise() * 0.05) })
        XCTAssertLessThanOrEqual(hiss.strikes.count, 1, "平穩的噪音")
        // 每 0.5 秒一下大鼓，中間一下小鼓，共八秒。
        var phase = 0.0
        let drums = (0..<384_000).map { i -> Float in
            let t = Double(i % 24_000) / 48_000, snare = Double((i + 12_000) % 24_000) / 48_000
            phase = i % 24_000 == 0 ? 0 : phase + 2 * .pi * (50 + 130 * exp(-t / 0.025)) / 48_000
            return Float(0.6 * sin(phase) * exp(-t / 0.12) + 0.3 * noise() * exp(-snare / 0.07))
        }
        XCTAssertLessThanOrEqual(listen(drums).strikes.count, 4, "三十二下鼓聲不能一直亂按鍵")
    }

    func testResultDoesNotDependOnVolumeOrChunkSize() {
        let presses = [Press(key: 27, time: 0.1, length: 1), Press(key: 51, time: 0.1, length: 1), Press(key: 58, time: 0.1, length: 1)]
        let samples = play(presses, seconds: 0.6, gain: 0.2), loud = listen(samples).bank
        XCTAssertEqual(loud.notes, listen(samples, chunk: 113).bank.notes)
        XCTAssertEqual(loud.notes, listen(samples, chunk: samples.count).bank.notes)
        let quiet = listen(play(presses, seconds: 0.6, gain: 0.01)).bank
        XCTAssertEqual(pressed(loud), pressed(quiet))
        for (a, b) in zip(loud.notes, quiet.notes) { XCTAssertEqual(a, b, accuracy: 0.03) }
    }

    func testOtherSampleRatesHearTheSameKeys() {
        let presses = [Press(key: 39, time: 0.1), Press(key: 51, time: 0.4), Press(key: 46, time: 0.7)]
        for rate in [16_000.0, 22_050, 44_100, 96_000, 192_000] {
            let strikes = listen(play(presses, seconds: 1.1, rate: rate), rate: rate, chunk: Int(rate / 100)).strikes
            XCTAssertEqual(strikes.map(\.key), presses.map(\.key), "\(rate) Hz")
        }
    }

    func testResetStartsOverAndInvalidSamplesAreHarmless() {
        let samples = play([Press(key: 44, time: 0.05)], seconds: 0.3)
        let fresh = listen(samples).bank
        var used = listen(play([Press(key: 20, time: 0), Press(key: 63, time: 0.1)], seconds: 0.4)).bank
        used.reset()
        XCTAssertEqual(pressed(used), [])
        samples.withUnsafeBufferPointer { used.process($0) }
        XCTAssertEqual(used.notes, fresh.notes)
        let broken = listen([Float](repeating: .nan, count: 5_000) + [Float](repeating: .infinity, count: 5_000)).bank
        XCTAssertTrue(broken.notes.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 })
    }

    func testDamagedOrMissingWeightsMeanNoNotesInsteadOfACrash() {
        let weights = (0..<NoteNet.weightCount).map { Float($0 % 7) / 8 }, good = NoteWeights.encode(weights)
        XCTAssertEqual(NoteWeights.decode(good), weights)
        XCTAssertLessThanOrEqual(good.count, 600 * 1_024)
        var flipped = good
        flipped[good.count / 2] ^= 0x40
        XCTAssertNil(NoteWeights.decode(flipped))
        XCTAssertNil(NoteWeights.decode(good.dropLast(2)))
        XCTAssertNil(NoteWeights.decode(Data()))
        XCTAssertNil(NoteNet(weights: Array(weights.dropLast())))
        var deaf = NoteBank(sampleRate: 48_000, net: nil)
        play([Press(key: 44, time: 0)], seconds: 0.3).withUnsafeBufferPointer { deaf.process($0) }
        XCTAssertEqual(pressed(deaf), [])
        XCTAssertNotNil(NoteWeights.bundled, "框架裡要有完好的權重檔")
        XCTAssertNil(NoteWeights.split(weights), "少了辨認鋼琴的那一段")
    }

    func testPianoIsToldApartFromNoiseAndDrums() {
        // 左手分散和弦、右手旋律，三秒。
        let left = [15, 22, 27, 31, 12, 19, 24, 27, 8, 15, 20, 24], right = [51, 55, 58, 56, 55, 51]
        let presses = left.enumerated().map { Press(key: $1, time: 0.1 + Double($0) * 0.25, length: 0.5) } + right.enumerated().map { Press(key: $1, time: 0.1 + Double($0) * 0.5, length: 0.45) }
        let piano = listen(play(presses, seconds: 3)).bank
        XCTAssertGreaterThan(piano.piano, 0.6)
        // 每 0.25 秒一下的鼓：一小段漸弱的噪音。
        var seed: UInt64 = 9
        let drums = (0..<144_000).map { i -> Float in
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (Float(seed >> 40) / Float(1 << 23) - 1) * 0.5 * exp(-Float(i % 12_000) / 2_400)
        }
        XCTAssertLessThan(listen(drums).bank.piano, 0.3)
        var bank = piano
        bank.reset()
        XCTAssertEqual(bank.piano, 0)
    }
}
