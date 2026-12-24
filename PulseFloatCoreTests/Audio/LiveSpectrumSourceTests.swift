import Foundation
import PulseFloatCore
import XCTest

@MainActor
final class LiveSpectrumSourceTests: XCTestCase {
    private let sampleRate = 48_000.0
    private let frameDt = 1.0 / 60

    /// 寫入一段 1171.875 Hz（48 kHz/4096 的 bin 100，落在預設 band 37）的正弦。
    private func writeSine(_ ring: SampleRingBuffer, seconds: Double, amplitude: Float, phase: inout Int) {
        let count = Int(seconds * sampleRate)
        var chunk = [Float](repeating: 0, count: count)
        for index in 0..<count {
            chunk[index] = amplitude * Float(sin(2 * Double.pi * 1171.875 * Double(phase + index) / sampleRate))
        }
        phase += count
        chunk.withUnsafeBufferPointer { ring.write($0.baseAddress!, count: count) }
    }

    private func writeSilence(_ ring: SampleRingBuffer, seconds: Double) {
        let chunk = [Float](repeating: 0, count: Int(seconds * sampleRate))
        chunk.withUnsafeBufferPointer { ring.write($0.baseAddress!, count: chunk.count) }
    }

    private func maxValue(_ frame: SpectrumFrame) -> Float { frame.values.max() ?? 0 }

    func testStartsSilentAndStaysFlatWithoutAudio() {
        let source = LiveSpectrumSource(ring: SampleRingBuffer(), sampleRate: sampleRate)
        XCTAssertEqual(source.mode, .silent)
        var frame = source.nextFrame(dt: 0)
        for _ in 0..<120 { frame = source.nextFrame(dt: frameDt) }
        XCTAssertEqual(source.mode, .silent)
        XCTAssertEqual(frame.bandCount, 64)
        XCTAssertEqual(maxValue(frame), 0, "沒有聲音時不能有任何跳動")
        XCTAssertEqual(frame.peaks.max() ?? 0, 0)
    }

    func testAudibleInputSwitchesToLiveAndPeaksAtTheSineBand() {
        let ring = SampleRingBuffer()
        let source = LiveSpectrumSource(ring: ring, sampleRate: sampleRate)
        var phase = 0
        var frame = source.nextFrame(dt: 0)
        for _ in 0..<40 {
            writeSine(ring, seconds: frameDt, amplitude: 0.5, phase: &phase)
            frame = source.nextFrame(dt: frameDt)
        }
        XCTAssertEqual(source.mode, .live)
        let loudest = frame.values.indices.max { frame.values[$0] < frame.values[$1] }
        XCTAssertNotNil(loudest)
        // 空間平滑會把能量帶到鄰近頻帶；最高點必須在 band 37 附近。
        XCTAssertTrue((36...38).contains(loudest ?? -1), "loudest band = \(String(describing: loudest))")
        XCTAssertGreaterThan(frame.values[37], frame.values[10] + 0.3)
    }

    func testDigitalSilenceDropsBarsToZeroAndReportsSilentAfterTwoSeconds() {
        let ring = SampleRingBuffer()
        let source = LiveSpectrumSource(ring: ring, sampleRate: sampleRate)
        var phase = 0
        for _ in 0..<20 {
            writeSine(ring, seconds: frameDt, amplitude: 0.5, phase: &phase)
            _ = source.nextFrame(dt: frameDt)
        }
        XCTAssertEqual(source.mode, .live)
        var frame = source.nextFrame(dt: 0)
        // 1.9 秒的靜音：柱子已經落下，但狀態仍是 live（歌曲之間的短暫停頓不改選單文字）。
        for _ in 0..<114 {
            writeSilence(ring, seconds: frameDt)
            frame = source.nextFrame(dt: frameDt)
        }
        XCTAssertEqual(source.mode, .live)
        XCTAssertLessThan(maxValue(frame), 0.01, "靜音後柱子要落下")
        for _ in 0..<12 {
            writeSilence(ring, seconds: frameDt)
            frame = source.nextFrame(dt: frameDt)
        }
        XCTAssertEqual(source.mode, .silent)
        XCTAssertLessThan(maxValue(frame), 0.001)
        // 有聲音後立即恢復。
        writeSine(ring, seconds: 0.1, amplitude: 0.5, phase: &phase)
        frame = source.nextFrame(dt: frameDt)
        XCTAssertEqual(source.mode, .live)
        XCTAssertGreaterThan(maxValue(frame), 0.05)
    }

    func testSettledFrameStaysIdleUntilFirstNewAudioBuffer() {
        let ring = SampleRingBuffer()
        let source = LiveSpectrumSource(ring: ring, sampleRate: sampleRate)
        var phase = 0
        XCTAssertTrue(source.nextFrame(dt: frameDt).isVisuallySilent)
        writeSine(ring, seconds: 0.1, amplitude: 0.5, phase: &phase)
        XCTAssertFalse(source.nextFrame(dt: frameDt).isVisuallySilent)
        for _ in 0..<300 { _ = source.nextFrame(dt: frameDt) }
        for _ in 0..<60 {
            XCTAssertTrue(source.nextFrame(dt: frameDt).isVisuallySilent)
        }
        writeSine(ring, seconds: frameDt, amplitude: 0.5, phase: &phase)
        XCTAssertFalse(source.nextFrame(dt: frameDt).isVisuallySilent)
    }

    func testStalledInputFeedsSilenceInsteadOfFreezingOnOldAudio() {
        // tap 停止（沒有新樣本）時，即使緩衝裡留著有聲音的資料，柱子也要落下。
        let ring = SampleRingBuffer()
        let source = LiveSpectrumSource(ring: ring, sampleRate: sampleRate)
        var phase = 0
        writeSine(ring, seconds: 0.2, amplitude: 0.5, phase: &phase)
        var frame = source.nextFrame(dt: frameDt)
        XCTAssertEqual(source.mode, .live)
        for _ in 0..<160 { frame = source.nextFrame(dt: frameDt) }
        XCTAssertEqual(source.mode, .silent)
        XCTAssertLessThan(maxValue(frame), 0.001)
    }

    /// 每秒 fps 幀地播一段聲音，回傳每一幀的特徵。
    private func play(_ source: LiveSpectrumSource, _ ring: SampleRingBuffer, seconds: Double, fps: Double = 60, sound: (Double) -> Double) -> [AudioFeatures] {
        let count = Int(source.sampleRate / fps)
        return (0..<Int(seconds * fps)).map { frame in
            let chunk = (0..<count).map { Float(sound(Double(frame * count + $0) / source.sampleRate)) }
            chunk.withUnsafeBufferPointer { ring.write($0.baseAddress!, count: count) }
            return source.nextFrame(dt: 1 / fps).features
        }
    }

    private func pad(_ t: Double) -> Double { 0.05 * (sin(2 * .pi * 220 * t) + sin(2 * .pi * 330 * t)) }

    private func beat(_ t: Double) -> Double {
        let local = t.truncatingRemainder(dividingBy: 0.5)
        return pad(t) + 0.6 * sin(2 * .pi * (45 * local + 2.5 * (1 - exp(-30 * local)))) * exp(-9 * local)
    }

    func testTensionHoldsThroughASilentBeatAndRelaxesWhenTheAudioStops() throws {
        let ring = SampleRingBuffer(), source = LiveSpectrumSource(ring: ring, sampleRate: sampleRate)
        _ = play(source, ring, seconds: 10, sound: beat)
        let tense = try XCTUnwrap(play(source, ring, seconds: 5, sound: pad).last?.tension)
        XCTAssertGreaterThan(tense, 0.5)
        // 爆點前全停一拍：屏住呼吸，不能先放鬆。
        for features in play(source, ring, seconds: 0.5, sound: { _ in 0 }) { XCTAssertEqual(features.tension, tense, accuracy: 0.02) }
        // 完全沒有新樣本：一點一點放鬆到 0，不會一幀跳掉。
        var last = tense
        for _ in 0..<150 {
            let next = source.nextFrame(dt: frameDt).features.tension
            XCTAssertLessThan(last - next, 0.1)
            last = next
        }
        XCTAssertEqual(last, 0)
    }

    func testHighSampleRatesAtThirtyFramesHearEveryKick() {
        let ring = SampleRingBuffer(), source = LiveSpectrumSource(ring: ring, sampleRate: 192_000)
        XCTAssertEqual(play(source, ring, seconds: 6, fps: 30, sound: beat).filter { $0.kick > 0.5 }.count, 12, accuracy: 1)
    }

    func testVeryQuietInputBelowMinus90DbfsIsSilence() {
        let ring = SampleRingBuffer()
        let source = LiveSpectrumSource(ring: ring, sampleRate: sampleRate)
        var phase = 0
        var frame = source.nextFrame(dt: 0)
        for _ in 0..<150 {
            writeSine(ring, seconds: frameDt, amplitude: 2e-5, phase: &phase) // ≈ −94 dBFS
            frame = source.nextFrame(dt: frameDt)
        }
        XCTAssertEqual(source.mode, .silent)
        XCTAssertEqual(maxValue(frame), 0, "低於 gate 的訊號不顯示")
    }

    /// 爆點前全停一拍：張力要屏住；一直沒有回來就放掉。
    func testTensionHoldsThroughAFullStopAndThenLetsGo() {
        let ring = SampleRingBuffer(), source = LiveSpectrumSource(ring: ring, sampleRate: 48_000), block = 800
        var index = 0
        func play(until end: Double, kicks: Bool, pad: Float) -> Float {
            var tension: Float = 0
            while Double(index * block) / 48_000 < end {
                let samples = (0..<block).map { offset -> Float in
                    let t = Double(index * block + offset) / 48_000, u = t.truncatingRemainder(dividingBy: 0.5)
                    let kick = kicks ? 0.6 * exp(-u / 0.09) * sin(2 * .pi * (50 * u + 4 * (1 - exp(-u / 0.02)))) : 0
                    return pad * Float(sin(2 * .pi * 220 * t)) + Float(kick)
                }
                ring.write(samples, count: block)
                tension = source.nextFrame(dt: 1.0 / 60).features.tension
                index += 1
            }
            return tension
        }
        XCTAssertEqual(play(until: 10, kicks: true, pad: 0.1), 0)
        let built = play(until: 16, kicks: false, pad: 0.1)
        XCTAssertGreaterThan(built, 0.5)
        XCTAssertGreaterThan(play(until: 16.8, kicks: false, pad: 0), built * 0.95)
        XCTAssertEqual(play(until: 18.2, kicks: false, pad: 0), 0)
    }

    func testSampleRateAndBandConfigurationUpdates() {
        let ring = SampleRingBuffer()
        let source = LiveSpectrumSource(ring: ring, sampleRate: sampleRate)
        source.setSampleRate(44_100)
        XCTAssertEqual(source.sampleRate, 44_100)
        source.setSampleRate(-1)
        source.setSampleRate(.nan)
        XCTAssertEqual(source.sampleRate, 44_100)

        var config = VisualizerConfig.default
        config.bands.count = 32
        source.setConfig(config)
        var phase = 0
        writeSine(ring, seconds: 0.2, amplitude: 0.5, phase: &phase)
        let frame = source.nextFrame(dt: frameDt)
        XCTAssertEqual(frame.bandCount, 32)
        XCTAssertEqual(frame.peaks.count, 32)
    }

    func testNotesAreHeardOnlyWhileTheyAreNeeded() {
        let ring = SampleRingBuffer(), source = LiveSpectrumSource(ring: ring, sampleRate: sampleRate)
        /// 彈一下 A4，回傳這 0.6 秒裡報了哪些鍵。
        func pluck() -> Set<Int> {
            var clock = 0, heard: Set<Int> = []
            for _ in 0..<36 {
                let chunk = (0..<800).map { i -> Float in
                    let t = Double(clock + i) / sampleRate
                    let tone = [1, 0.5, 0.3, 0.2, 0.12].enumerated().reduce(0.0) { $0 + $1.element * sin(2 * .pi * 440 * Double($1.offset + 1) * t) }
                    return Float(tone * 0.1 * exp(-6 * t) * min(1, t / 0.003))
                }
                clock += chunk.count
                chunk.withUnsafeBufferPointer { ring.write($0.baseAddress!, count: chunk.count) }
                let frame = source.nextFrame(dt: frameDt)
                XCTAssertEqual(frame.notes.count, source.listensForNotes ? 88 : 0)
                heard.formUnion(frame.strikes.indices.filter { frame.strikes[$0] > 0 })
            }
            return heard
        }
        source.listensForNotes = false
        XCTAssertEqual(pluck(), [])
        source.listensForNotes = true
        XCTAssertEqual(pluck(), [48])
    }

    func testFramesStayFiniteAndInRange() {
        let ring = SampleRingBuffer()
        let source = LiveSpectrumSource(ring: ring, sampleRate: sampleRate)
        var phase = 0
        for step in 0..<200 {
            if step % 3 == 0 { writeSine(ring, seconds: frameDt, amplitude: 1, phase: &phase) }
            let frame = source.nextFrame(dt: step % 7 == 0 ? 0 : frameDt)
            for value in frame.values + frame.peaks + [frame.bass] {
                XCTAssertTrue(value.isFinite && value >= 0 && value <= 1.0001, "out of range: \(value)")
            }
        }
    }
}
