import Foundation
import PulseFloatCore
import XCTest

/// 爆點與張力：用合成的鼓、貝斯與鋪底排成段落，檢查只有整個節奏回來（或第一次進場）的那一拍會觸發。
final class DropDetectorTests: XCTestCase {
    /// 一首歌：每一段的秒數與內容。
    private enum Part { case beat, pad, riser, light, silence, loud, speech }

    private struct Found {
        var drops: [Double] = []
        /// 每 0.1 秒一筆。
        var tension: [Float] = []
        /// 爆點都和大鼓在同一批樣本。
        var isOnKick = true
        func tension(at time: Double) -> Float { tension[min(tension.count - 1, max(0, Int(time * 10)))] }
    }

    private func kick(_ t: Double) -> Double {
        t < 0 ? 0 : 0.6 * sin(2 * .pi * (45 * t + 2.5 * (1 - exp(-30 * t)))) * exp(-9 * t)
    }

    private func hat(_ t: Double) -> Double {
        t < 0 ? 0 : 0.08 * (sin(47_123 * t) + sin(53_741 * t) + sin(61_357 * t)) * exp(-60 * t)
    }

    private func pad(_ t: Double) -> Double { 0.05 * (sin(2 * .pi * 220 * t) + sin(2 * .pi * 277 * t) + sin(2 * .pi * 330 * t)) }

    /// 像說話的聲音：120 Hz 的嗓音一個音節一個音節地出來，每句之後停頓，句首有一點噴麥的低頻。
    private func speech(_ t: Double) -> Double {
        let sentence = t.truncatingRemainder(dividingBy: 3.7), syllable = t.truncatingRemainder(dividingBy: 0.23) / 0.23
        guard sentence < 2.9 else { return 0 }
        let voice = 0.25 * (sin(2 * .pi * 120 * t) + 0.7 * sin(2 * .pi * 240 * t) + 0.5 * sin(2 * .pi * 720 * t)) + hat(syllable * 0.1)
        let pop = 0.4 * sin(2 * .pi * 55 * sentence) * exp(-20 * sentence)
        return voice * pow(max(0, sin(.pi * syllable * 1.3)), 2) * (0.6 + 0.4 * sin(1.7 * t)) + pop
    }

    /// 120 BPM；local 是段落開始後的秒數。
    private func sample(_ part: Part, _ t: Double, local: Double, length: Double) -> Double {
        let beat = local.truncatingRemainder(dividingBy: 0.5), half = local.truncatingRemainder(dividingBy: 0.25)
        switch part {
        case .beat: return kick(beat) + hat(half) + pad(t) + 0.12 * sin(2 * .pi * 55 * t) * min(1, beat * 5)
        case .pad: return pad(t)
        case .light: return pad(t) + hat(half)
        case .riser: return pad(t) + hat(local.truncatingRemainder(dividingBy: 0.125)) * pow(local / length, 2) * 2
        case .silence: return 0
        case .loud:
            // 和副歌一樣大聲的鋪陳：帶著低頻的小鼓滾奏越來越大聲，和弦的根音也在大鼓的頻段裡；最後半拍停下來。
            guard local < length - 0.25 else { return 0 }
            let hit = local.truncatingRemainder(dividingBy: 0.125), swell = 0.25 + 0.75 * local / length
            return pad(t) * 2 + 0.2 * sin(2 * .pi * 98 * t) + swell * (0.35 * sin(2 * .pi * 170 * hit) * exp(-18 * hit) + 5 * hat(hit))
        case .speech: return speech(t)
        }
    }

    private func listen(_ song: [(Part, Double)], gain: Double = 1, fade: (at: Double, to: Double)? = nil, block: Int = 800, rate: Double = 48_000) -> Found {
        var drums = DrumDetector(sampleRate: rate), detector = DropDetector(sampleRate: rate), found = Found()
        var samples: [Float] = []
        for (part, length) in song {
            let offset = samples.count
            samples += (0..<Int(length * rate)).map { Float(gain * sample(part, Double(offset + $0) / rate, local: Double($0) / rate, length: length)) }
        }
        if let fade {
            // 半秒內把音量調到 fade.to 倍。
            for i in samples.indices { samples[i] *= Float(pow(fade.to, min(1, max(0, (Double(i) / rate - fade.at) * 2)))) }
        }
        var start = 0
        samples.withUnsafeBufferPointer { all in
            while start + block <= all.count {
                let chunk = UnsafeBufferPointer(rebasing: all[start..<(start + block)])
                start += block
                let kick = drums.process(chunk).kick
                let arc = detector.process(chunk, kick: kick)
                let time = Double(start) / rate
                if arc.drop > 0 {
                    found.drops.append(time)
                    if kick <= 0 { found.isOnKick = false }
                }
                while Double(found.tension.count) * 0.1 < time { found.tension.append(arc.tension) }
            }
        }
        return found
    }

    func testReturnAfterABreakFiresOnTheFirstKick() throws {
        let found = listen([(.beat, 14), (.riser, 8), (.beat, 10)])
        XCTAssertEqual(found.drops.count, 1, "\(found.drops)")
        XCTAssertEqual(try XCTUnwrap(found.drops.first), 22.03, accuracy: 0.05)
        XCTAssertTrue(found.isOnKick)
        // 平常是 0，間奏裡越來越緊，爆點之後立刻放開。
        XCTAssertEqual(found.tension(at: 13), 0, accuracy: 0.05)
        XCTAssertGreaterThan(found.tension(at: 21.8), 0.7)
        XCTAssertGreaterThan(found.tension(at: 21.8), found.tension(at: 17) + 0.2)
        XCTAssertEqual(found.tension(at: 22.3), 0, accuracy: 0.01)
    }

    func testFirstEntranceAfterAnIntroFires() throws {
        let found = listen([(.light, 8), (.beat, 12)])
        XCTAssertEqual(found.drops.count, 1, "\(found.drops)")
        XCTAssertEqual(try XCTUnwrap(found.drops.first), 8.03, accuracy: 0.05)
    }

    func testSteadyBeatShortStopsAndLightReturnsStayQuiet() {
        XCTAssertEqual(listen([(.beat, 40)]).drops, [])
        XCTAssertEqual(listen([(.beat, 12), (.silence, 0.5), (.beat, 9.5), (.pad, 2), (.beat, 14)]).drops, [])
        let light = listen([(.beat, 14), (.pad, 6), (.light, 14)])
        XCTAssertEqual(light.drops, [])
        // 一開始就有節奏的新歌也不算。
        XCTAssertEqual(listen([(.beat, 14), (.silence, 2), (.beat, 12)]).drops, [])
    }

    func testLoudBuildUpWithLowEndFiresWhenTheKickReturns() throws {
        for length in [4.0, 8] {
            let found = listen([(.beat, 14), (.loud, length), (.beat, 10)])
            XCTAssertEqual(found.drops.count, 1, "\(length) 秒：\(found.drops)")
            XCTAssertEqual(try XCTUnwrap(found.drops.first), 14.03 + length, accuracy: 0.05)
            XCTAssertGreaterThan(found.tension(at: 13.6 + length), 0.8)
            XCTAssertEqual(found.tension(at: 14.4 + length), 0, accuracy: 0.01)
        }
    }

    func testAShortStopOnlyCountsAfterALongTimeWithoutADrop() throws {
        // 剛聽不久或剛有過爆點：一小節的停頓不算。
        XCTAssertEqual(listen([(.beat, 16), (.pad, 2), (.beat, 12)]).drops, [])
        XCTAssertEqual(listen([(.beat, 14), (.riser, 8), (.beat, 12), (.pad, 2), (.beat, 8)]).drops.count, 1)
        // 很久沒有爆點：同樣的停頓就是眼前最值得的一刻。
        let late = listen([(.beat, 80), (.pad, 2), (.beat, 12)])
        XCTAssertEqual(late.drops.count, 1, "\(late.drops)")
        XCTAssertEqual(try XCTUnwrap(late.drops.first), 82.03, accuracy: 0.05)
    }

    func testARepeatingLoopNeverFires() {
        let found = listen([(.beat, 150)])
        XCTAssertEqual(found.drops, [])
        XCTAssertEqual(found.tension.dropFirst(50).max() ?? 1, 0, accuracy: 0.05)
    }

    func testSpeechNeverFires() {
        let found = listen([(.speech, 100)])
        XCTAssertEqual(found.drops, [])
        XCTAssertEqual(found.tension.dropFirst(50).max() ?? 1, 0, accuracy: 0.2)
    }

    func testVolumeDoesNotMatter() {
        let song: [(Part, Double)] = [(.pad, 7), (.beat, 12), (.pad, 7), (.beat, 8)]
        let loud = listen(song), quiet = listen(song, gain: 0.032)
        XCTAssertEqual(loud.drops.count, 2, "\(loud.drops)")
        XCTAssertEqual(loud.drops, quiet.drops)
    }

    func testTurningTheVolumeDownIsNotABreak() throws {
        for gain in [0.4, 0.32] {
            let found = listen([(.beat, 24), (.riser, 8), (.beat, 6)], fade: (at: 14, to: gain))
            XCTAssertLessThan(found.tension[140..<240].max() ?? 1, 0.35, "音量 \(gain) 倍")
            XCTAssertEqual(found.drops.count, 1, "\(found.drops)")
            XCTAssertEqual(try XCTUnwrap(found.drops.first), 32.03, accuracy: 0.05)
        }
    }

    func testBlockSizeAndSampleRateDoNotChangeWhatIsFound() {
        let song: [(Part, Double)] = [(.pad, 7), (.beat, 12), (.riser, 7), (.beat, 8)]
        let base = listen(song)
        XCTAssertEqual(base.drops.count, 2)
        for other in [listen(song, block: 256), listen(song, block: 1_600), listen(song, block: 735, rate: 44_100)] {
            XCTAssertEqual(other.drops.count, base.drops.count)
            for (a, b) in zip(base.drops, other.drops) { XCTAssertEqual(a, b, accuracy: 0.05) }
        }
    }

    func testResetForgetsTheSongAndBadSamplesNeverStick() {
        var detector = DropDetector(sampleRate: 48_000)
        let beat = (0..<48_000).map { Float(sample(.beat, Double($0) / 48_000, local: Double($0) / 48_000, length: 1)) }
        for _ in 0..<8 { beat.withUnsafeBufferPointer { _ = detector.process($0, kick: 1) } }
        let quiet = [Float](repeating: 0.001, count: 4_800)
        for _ in 0..<50 { quiet.withUnsafeBufferPointer { _ = detector.process($0, kick: 0) } }
        detector.reset()
        // 忘了節奏，所以安靜不再累積張力，一開始的鼓也不是爆點。
        for _ in 0..<40 { XCTAssertEqual(quiet.withUnsafeBufferPointer { detector.process($0, kick: 0) }, DropDetector.Arc()) }
        XCTAssertEqual(beat.withUnsafeBufferPointer { detector.process($0, kick: 1) }.drop, 0)
        let bad = [Float](repeating: .nan, count: 4_800)
        let arc = bad.withUnsafeBufferPointer { detector.process($0, kick: .nan) }
        XCTAssertTrue(arc.drop.isFinite && arc.tension.isFinite)
        detector.setSampleRate(.nan)
        XCTAssertTrue(beat.withUnsafeBufferPointer { detector.process($0, kick: 1) }.tension.isFinite)
    }
}
