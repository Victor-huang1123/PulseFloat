import Foundation
import PulseFloatCore
import XCTest

/// 鼓點偵測：直接餵合成波形，檢查大鼓與高頻打擊各自觸發、貝斯與長音不會誤觸。
final class DrumDetectorTests: XCTestCase {
    private let rate = 48_000.0

    private struct Found {
        var kicks: [(time: Double, strength: Float)] = []
        var snaps: [(time: Double, strength: Float)] = []
    }

    /// 以 block 個樣本為一批送進偵測器；時間是該批結尾。
    private func detect(seconds: Double, block: Int = 800, rate: Double = 48_000, _ wave: (Double) -> Double) -> Found {
        var detector = DrumDetector(sampleRate: rate), found = Found()
        var samples = [Float](repeating: 0, count: block)
        var start = 0
        while Double(start) / rate < seconds {
            for i in 0..<block { samples[i] = Float(wave(Double(start + i) / rate)) }
            start += block
            let hits = samples.withUnsafeBufferPointer { detector.process($0) }
            if hits.kick > 0 { found.kicks.append((Double(start) / rate, hits.kick)) }
            if hits.snap > 0 { found.snaps.append((Double(start) / rate, hits.snap)) }
        }
        return found
    }

    /// 120 → 45 Hz 下滑的大鼓，t 是打下後的秒數。
    private func kick(_ t: Double) -> Double {
        t < 0 ? 0 : 0.7 * sin(2 * .pi * (45 * t + 2.5 * (1 - exp(-30 * t)))) * exp(-9 * t)
    }

    /// 高頻短促的鈸（多個高頻正弦的疊加，不用亂數）。
    private func hat(_ t: Double) -> Double {
        t < 0 ? 0 : 0.12 * (sin(47_123 * t) + sin(53_741 * t) + sin(61_357 * t)) * exp(-60 * t)
    }

    private func bass(_ t: Double) -> Double { 0.25 * (sin(2 * .pi * 55 * t) + 0.45 * sin(2 * .pi * 110 * t)) }

    func testKickAndHatAreToldApartOverASustainedBass() {
        // 每 0.5 秒一下大鼓、中間的反拍是 hi-hat，貝斯一直響。
        let found = detect(seconds: 6) { t in
            self.bass(t) + self.kick(t.truncatingRemainder(dividingBy: 0.5)) + self.hat(t.truncatingRemainder(dividingBy: 0.5) - 0.25)
        }
        let kicks = found.kicks.filter { $0.time > 1 }, snaps = found.snaps.filter { $0.time > 1 }
        XCTAssertEqual(kicks.count, 10, "每一下大鼓剛好一次：\(kicks.map(\.time))")
        for hit in kicks {
            let phase = hit.time.truncatingRemainder(dividingBy: 0.5)
            XCTAssertLessThan(phase, 0.05, "大鼓要在 50 ms 內反應，而且 hi-hat 不能被當成大鼓")
        }
        let offbeat = snaps.filter { abs($0.time.truncatingRemainder(dividingBy: 0.5) - 0.27) < 0.03 }
        XCTAssertEqual(offbeat.count, 10, "每一下 hi-hat 剛好一次")
    }

    func testSteadyToneAndSlowSwellNeverTrigger() {
        let tone = detect(seconds: 5, bass)
        XCTAssertTrue(tone.kicks.filter { $0.time > 0.3 }.isEmpty, "長音只在開頭算一次")
        XCTAssertTrue(tone.snaps.filter { $0.time > 0.3 }.isEmpty)
        let swell = detect(seconds: 5) { t in self.bass(t) * (0.2 + 0.8 * min(1, t / 4)) }
        XCTAssertTrue(swell.kicks.filter { $0.time > 0.3 }.isEmpty, "慢慢變大不是鼓點")
    }

    func testStrengthFollowsTheLoudestRecentKick() {
        // 一重一輕交替。
        let found = detect(seconds: 6) { t in
            self.kick(t.truncatingRemainder(dividingBy: 1)) + 0.4 * self.kick(t.truncatingRemainder(dividingBy: 1) - 0.5)
        }
        let heavy = found.kicks.filter { $0.time > 1.2 && $0.time.truncatingRemainder(dividingBy: 1) < 0.3 }
        let light = found.kicks.filter { $0.time > 1.2 && $0.time.truncatingRemainder(dividingBy: 1) > 0.4 }
        XCTAssertEqual(heavy.count, 4)
        XCTAssertGreaterThan(heavy.map(\.strength).min() ?? 0, 0.85)
        XCTAssertGreaterThan(light.count, 2)
        XCTAssertLessThan(light.map(\.strength).max() ?? 1, 0.5)
    }

    func testEqualKicksReportEqualStrengthEvenWhenTheBodyArrivesLate() {
        // 128 BPM、一樣重的低沉大鼓；槌頭先到，鼓身晚 0、10、20 ms 才衝上來。
        let beat = 60.0 / 128
        let found = detect(seconds: 8) { time in
            let index = Int(time / beat), t = time - Double(index) * beat, b = t - Double(index % 3) * 0.01
            let body = b < 0 ? 0 : 0.8 * sin(2 * .pi * 48 * b) * min(1, b / 0.02) * (b < 0.28 ? 1 : exp(-60 * (b - 0.28)))
            return body + 0.06 * sin(2 * .pi * 60 * t) * exp(-20 * t) + self.hat(t)
        }
        let later = found.kicks.filter { $0.time > 1.2 }
        XCTAssertEqual(later.count, 14)
        XCTAssertGreaterThan(later.map(\.strength).min() ?? 0, 0.8, "一樣重的大鼓不能忽重忽輕：\(later.map(\.strength))")
    }

    func testBlockSizeAndSampleRateDoNotChangeWhatIsFound() {
        let wave: (Double) -> Double = { t in self.bass(t) + self.kick(t.truncatingRemainder(dividingBy: 0.5)) }
        let reference = detect(seconds: 4, wave).kicks.count
        for block in [64, 511, 2_400] { XCTAssertEqual(detect(seconds: 4, block: block, wave).kicks.count, reference, "一批 \(block) 個樣本") }
        for rate in [44_100.0, 96_000] { XCTAssertEqual(detect(seconds: 4, rate: rate, wave).kicks.count, reference, "\(rate) Hz") }
    }

    func testNonFiniteSamplesNeverStick() {
        var detector = DrumDetector(sampleRate: rate)
        let bad = [Float](repeating: .nan, count: 960) + [Float](repeating: .infinity, count: 960)
        _ = bad.withUnsafeBufferPointer { detector.process($0) }
        detector.setSampleRate(.nan)
        var count = 0
        for frame in 0..<120 {
            let samples = (0..<800).map { i in Float(self.kick((Double(frame * 800 + i) / self.rate).truncatingRemainder(dividingBy: 0.5))) }
            let hits = samples.withUnsafeBufferPointer { detector.process($0) }
            XCTAssertTrue(hits.kick >= 0 && hits.kick <= 1 && hits.snap >= 0 && hits.snap <= 1)
            if hits.kick > 0 { count += 1 }
        }
        XCTAssertEqual(count, 4)
    }
}
