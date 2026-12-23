import PulseFloatCore
import XCTest

/// 音高偵測：按對鍵、和弦分得開、噪音與靜音不按鍵、結果和音量與切塊無關。
final class NoteBankTests: XCTestCase {
    private let rate = 48_000.0

    private func hertz(_ key: Int) -> Double { 27.5 * pow(2, Double(key) / 12) }

    /// 帶泛音、慢慢變弱的撥弦聲。
    private func tones(_ keys: [Int], seconds: Double, gain: Double = 0.1) -> [Float] {
        (0..<Int(seconds * rate)).map { i in
            let t = Double(i) / rate
            var sum = 0.0
            for key in keys {
                for (partial, weight) in [1.0, 0.5, 0.3, 0.2, 0.12].enumerated() {
                    let hz = hertz(key) * Double(partial + 1)
                    if hz < 16_000 { sum += weight * sin(2 * .pi * hz * t + Double(key)) }
                }
            }
            return Float(sum * gain * exp(-1.5 * t) * min(1, t / 0.004))
        }
    }

    private func listen(_ samples: [Float], chunk: Int = 800) -> NoteBank {
        var bank = NoteBank(sampleRate: rate)
        feed(&bank, samples, chunk: chunk)
        return bank
    }

    private func feed(_ bank: inout NoteBank, _ samples: [Float], chunk: Int) {
        samples.withUnsafeBufferPointer { buffer in
            var start = 0
            while start < buffer.count {
                let end = min(buffer.count, start + chunk)
                bank.process(UnsafeBufferPointer(rebasing: buffer[start..<end]))
                start = end
            }
        }
    }

    private func pressed(_ bank: NoteBank) -> [Int] { bank.notes.indices.filter { bank.notes[$0] > 0 } }

    func testSingleNotesAcrossTheKeyboardPressOnlyTheirOwnKeyWithin80Milliseconds() {
        for key in [16, 24, 31, 39, 48, 55, 62, 70, 79, 87] {
            XCTAssertEqual(pressed(listen(tones([key], seconds: 0.35))), [key], "琴鍵 \(key)")
            if key >= 27 { XCTAssertTrue(pressed(listen(tones([key], seconds: 0.08))).contains(key), "琴鍵 \(key) 太慢") }
        }
    }

    func testChordPressesItsThreeKeysAndReleasesThemAfterwards() {
        let chord = [39, 43, 46]
        var bank = listen(tones(chord, seconds: 0.4))
        XCTAssertEqual(pressed(bank), chord)
        feed(&bank, [Float](repeating: 0, count: 24_000), chunk: 800)
        XCTAssertEqual(pressed(bank), [])
    }

    func testSilenceNoiseAndInvalidSamplesPressAlmostNothing() {
        XCTAssertEqual(pressed(listen([Float](repeating: 0, count: 20_000))), [])
        var seed: UInt32 = 7
        let noise = (0..<48_000).map { i -> Float in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            // 每 0.25 秒一下的小鼓。
            return Float(Int32(bitPattern: seed)) / Float(Int32.max) * 0.5 * exp(-Float(i % 12_000) / 2_400)
        }
        var bank = NoteBank(sampleRate: rate), total = 0, start = 0
        while start < noise.count {
            feed(&bank, Array(noise[start..<start + 800]), chunk: 800)
            total += pressed(bank).count
            start += 800
        }
        XCTAssertLessThan(Double(total) / 60, 2, "鼓聲不能一直亂按鍵")
        let broken = listen([Float](repeating: .nan, count: 5_000) + [Float](repeating: .infinity, count: 5_000))
        XCTAssertTrue(broken.notes.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 })
    }

    func testResultDoesNotDependOnVolumeOrChunkSize() {
        let loud = listen(tones([27, 51, 58], seconds: 0.5, gain: 0.2))
        XCTAssertEqual(loud.notes, listen(tones([27, 51, 58], seconds: 0.5, gain: 0.2), chunk: 113).notes)
        let quiet = listen(tones([27, 51, 58], seconds: 0.5, gain: 0.01))
        XCTAssertEqual(pressed(loud), pressed(quiet))
        for (a, b) in zip(loud.notes, quiet.notes) { XCTAssertEqual(a, b, accuracy: 0.02) }
    }
}
