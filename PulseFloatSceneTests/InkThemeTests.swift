import PulseFloatCore
@testable import PulseFloatScene
import XCTest

/// 水墨山水專屬的測試：強弱不同的大鼓留下不同的東西、音樂往遠山退去，以及停止後 3 秒內歸於靜止。
@MainActor
final class InkThemeTests: XCTestCase {
    private let dt = 1.0 / 60

    private func frame(level: Float, kick: Float = 0, snap: Float = 0, activity: Float = 1) -> SpectrumFrame {
        var f = AudioFeatures()
        f.bass = level
        f.energy = level
        f.activity = activity
        f.kick = kick
        f.snap = snap
        let values = [Float](repeating: level, count: 32)
        return SpectrumFrame(values: values, peaks: values, bass: level, features: f)
    }

    func testStrongKicksLeaveInkAndWeakOnesOnlyMoveTheMist() {
        var beat = BeatField(), marks = InkMarks()
        let ridges = InkRidges()
        func step(_ frame: SpectrumFrame) {
            beat.update(frame: frame, dt: dt)
            marks.update(beat: beat, ridges: ridges, amount: 1)
        }
        step(frame(level: 0.5, kick: 0.3))
        XCTAssertTrue(marks.blooms.allSatisfy { $0.look.x == 0 }, "弱的一下不落墨")
        XCTAssertEqual(marks.gusts.filter { $0.w > 0 }.count, 1, "但會推開霧")
        step(frame(level: 0.5, kick: 1))
        let blooms = marks.blooms.filter { $0.look.x > 0 }
        XCTAssertEqual(blooms.count, 1, "強的一下在同一幀就落墨")
        XCTAssertEqual(blooms.first?.spot.w, 0)
        step(frame(level: 0.5, snap: 1))
        XCTAssertTrue(marks.sprites.contains { $0.look.x == 0 }, "小鼓驚起飛鳥")
        XCTAssertEqual(marks.rings.filter { $0.w > 0 }.count, 1)
    }

    func testMusicReachesTheFrontRidgeFirstAndFadesIntoTheDistance() {
        var beat = BeatField(), ridges = InkRidges()
        let calm = (0..<InkRidges.layers).map { ridges.height(layer: $0, at: 0.2) }
        for _ in 0..<9 {
            beat.update(frame: frame(level: 0.8), dt: dt)
            ridges.update(beat: beat, values: [Float](repeating: 0.8, count: 32), amount: 1)
        }
        XCTAssertGreaterThan(ridges.height(layer: 0, at: 0.2), calm[0] * 1.3)
        XCTAssertEqual(ridges.height(layer: 4, at: 0.2), calm[4], accuracy: 1e-5, "最遠的山還沒聽到")
        for _ in 0..<60 {
            beat.update(frame: frame(level: 0.8), dt: dt)
            ridges.update(beat: beat, values: [Float](repeating: 0.8, count: 32), amount: 1)
        }
        XCTAssertGreaterThan(ridges.height(layer: 4, at: 0.2), calm[4] * 1.05)
    }

    func testPictureSettlesWithinThreeSecondsEvenRightAfterAHit() throws {
        let context = try XCTUnwrap(GPUContext.shared)
        let theme = InkTheme(context: context)
        theme.apply(SceneSettings(effects: .vivid))
        for i in 0..<120 { theme.update(frame: frame(level: 0.9, kick: i % 20 == 19 ? 1 : 0, snap: i % 10 == 9 ? 1 : 0), dt: dt) }
        XCTAssertFalse(theme.isAtRest)
        // 真實頻譜的尾巴停在極小的正值。
        var settled = 0.0
        while !theme.isAtRest, settled < 5 {
            theme.update(frame: frame(level: 0.000_005, activity: 0), dt: dt)
            settled += dt
        }
        XCTAssertLessThan(settled, 3)
    }
}
