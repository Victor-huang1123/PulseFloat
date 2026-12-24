import Foundation
@testable import PulseFloatCore
import XCTest

/// 爆點筆記：記下的起伏要能把當時的判斷原樣重做一次，存檔再讀回來也一樣；記再久都不會變大。
final class DropTapeTests: XCTestCase {
    /// 120 BPM 的大鼓與鋪底；`isBeat` 決定這一秒有沒有鼓。
    private func song(seconds: Int, isBeat: (Int) -> Bool) -> [Float] {
        (0..<(seconds * 48_000)).map { i in
            let t = Double(i) / 48_000, beat = t.truncatingRemainder(dividingBy: 0.5)
            let kick = isBeat(Int(t)) ? 0.6 * sin(2 * .pi * (45 * beat + 2.5 * (1 - exp(-30 * beat)))) * exp(-9 * beat) : 0
            return Float(kick + 0.05 * (sin(2 * .pi * 220 * t) + sin(2 * .pi * 330 * t)))
        }
    }

    private func play(_ samples: [Float], into detector: inout DropDetector, drums: inout DrumDetector) -> Int {
        var start = 0, drops = 0
        samples.withUnsafeBufferPointer { all in
            while start + 800 <= all.count {
                let chunk = UnsafeBufferPointer(rebasing: all[start..<(start + 800)])
                if detector.process(chunk, kick: drums.process(chunk).kick).drop > 0 { drops += 1 }
                start += 800
            }
        }
        return drops
    }

    func testReplayRepeatsEveryVerdict() throws {
        var detector = DropDetector(), drums = DrumDetector()
        detector.startTape()
        // 節奏、間奏、節奏回來；聲音中斷一下，再聽另一首。
        XCTAssertEqual(play(song(seconds: 34) { !(14..<24).contains($0) }, into: &detector, drums: &drums), 1)
        for _ in 0..<60 { detector.reset() }
        _ = play(song(seconds: 12) { $0 > 6 }, into: &detector, drums: &drums)
        let tape = try XCTUnwrap(detector.tape)
        XCTAssertEqual(tape.seconds, 46, accuracy: 0.1)
        XCTAssertEqual(tape.events.filter { $0.kick == 0 }.count, 1, "中斷很久也只記一次")
        XCTAssertGreaterThan(tape.events.count, 50)
        XCTAssertEqual(DropDetector.replay(tape), tape.events.map(\.verdict))
    }

    func testNoteSurvivesTheFile() throws {
        var detector = DropDetector(), drums = DrumDetector()
        detector.startTape()
        XCTAssertEqual(play(song(seconds: 34) { !(14..<24).contains($0) }, into: &detector, drums: &drums), 1)
        let note = DropNote(kind: .missed, date: Date(timeIntervalSince1970: 1_000), version: "1", song: "歌", tape: try XCTUnwrap(detector.tape))
        let file = try JSONEncoder().encode(note), copy = try JSONDecoder().decode(DropNote.self, from: file)
        XCTAssertLessThan(file.count, 34 * 200 * 8 * 2, "一格八個位元組，加上 base64 與大鼓")
        XCTAssertEqual(copy.kind, .missed)
        XCTAssertEqual(copy.song, "歌")
        XCTAssertEqual(copy.tape.events, note.tape.events)
        for (old, new) in zip(note.tape.events, DropDetector.replay(copy.tape)) {
            XCTAssertEqual(new.score, old.verdict.score, accuracy: 0.02)
            XCTAssertEqual(new.drop > 0, old.verdict.drop > 0)
        }
    }

    func testKeepsOnlyTheLastMinutes() {
        var tape = DropTape(sampleRate: 48_000)
        for i in 0..<100_000 {
            if i % 100 == 0 { tape.mark(kick: 1, part: .zero, filled: 0, verdict: DropTape.Verdict(score: Float(i))) }
            tape.add(SIMD4(repeating: Float(i)))
        }
        XCTAssertLessThanOrEqual(tape.seconds, 180)
        XCTAssertGreaterThanOrEqual(tape.seconds, 120)
        XCTAssertEqual(tape.blocks.last, SIMD4(repeating: 99_999))
        for event in tape.events { XCTAssertEqual(tape.blocks[event.block].x, event.verdict.score, "大鼓仍然對著原來的那一格") }
        XCTAssertEqual(tape.events.count, tape.blocks.count / 100)
    }
}
