import PulseFloatCore
@testable import PulseFloatScene
import simd
import XCTest

/// 立體書：每次爆點翻到下一章而且靜音後留在那一章、大場面準時落回平常的構圖、大鼓在同一幀讓紙片跳起來。
@MainActor
final class PopupThemeTests: XCTestCase {
    private let dt = 1.0 / 60

    private func frame(level: Float = 0.5, kick: Float = 0, drop: Float = 0, tension: Float = 0) -> SpectrumFrame {
        var features = AudioFeatures()
        features.activity = 1
        features.level = level
        features.kick = kick
        features.drop = drop
        features.tension = tension
        let values = [Float](repeating: level, count: 64)
        return SpectrumFrame(values: values, peaks: values, bass: level, features: features)
    }

    private func cards(_ motion: PopupMotion, _ beat: BeatField) -> [PopupCard] {
        var list: [PopupCard] = []
        PopupStage(motion: motion, beat: beat, amount: 1, isThumbnail: false).build(into: &list)
        return list
    }

    func testEveryDropTurnsToTheNextChapterWhichSurvivesSilence() {
        var beat = BeatField(), motion = PopupMotion()
        func run(_ frame: SpectrumFrame) {
            beat.update(frame: frame, dt: dt)
            motion.update(frame: frame, beat: beat)
        }
        for expected in [PopupChapter.forest, .sea, .space, .city] {
            for _ in 0..<60 { run(frame(tension: 1)) }
            XCTAssertGreaterThan(motion.fold, 0.95, "張力要把世界摺下去")
            run(frame(kick: 1, drop: 1))
            XCTAssertEqual(motion.chapter, expected)
            XCTAssertEqual(motion.fold, 0, "新的一章由翻頁的時間軸展開，不再受張力影響")
            // 演到一半就靜音。
            for _ in 0..<20 { run(frame()) }
            for _ in 0..<180 { run(.silent(bandCount: 64)) }
            XCTAssertTrue(beat.isAtRest && motion.isSettled)
            XCTAssertEqual(motion.chapter, expected)
        }
    }

    func testDropLandsOnTheEverydayPictureWithoutAJump() {
        let last = BeatField.dropLifetime - 1e-3
        for layer in 0..<PopupLayout.layers {
            for x in [-4.8, 0, 4.8] as [Float] {
                XCTAssertEqual(PopupDrop.rise(0, layer: layer, x: x).x, 1, "爆點那一幀新的一章還平躺在書裡")
                XCTAssertLessThan(simd_length(PopupDrop.rise(last, layer: layer, x: x)), 1e-3)
            }
            XCTAssertEqual(PopupStage.sink(1, layer: layer), 1, accuracy: 1e-5, "張力最滿時每一層都摺平")
            XCTAssertEqual(PopupStage.sink(0, layer: layer), 0)
        }
        XCTAssertEqual(PopupDrop.approach(last), 0, accuracy: 1e-4)
        XCTAssertEqual(PopupDrop.spin(last), 2 * .pi, accuracy: 1e-4)
        XCTAssertEqual(PopupDrop.settle(last), 0, accuracy: 1e-3)
        XCTAssertGreaterThan(PopupDrop.turn(0).y, 0.7, "爆點的那一幀紙已經掀到半空中")
        let landed = PopupDrop.turn(PopupDrop.turned)
        XCTAssertEqual(landed.x, .pi, accuracy: 1e-4)
        XCTAssertEqual(landed.y, .pi, accuracy: 1e-4)
    }

    /// 新的一章立起來之前打的小鼓不會留下看不見的彈簧片，之後突然整隻冒出來。
    func testSnaresBeforeTheNewChapterStandsUpLaunchNothing() {
        var beat = BeatField(), motion = PopupMotion()
        for i in 0..<60 {
            var now = frame(kick: i == 0 ? 1 : 0, drop: i == 0 ? 1 : 0)
            if i % 6 == 0 { now.features.snap = 1 }
            beat.update(frame: now, dt: dt)
            motion.update(frame: now, beat: beat)
            if beat.drop.age <= 0.7 { XCTAssertTrue(motion.jacks.allSatisfy { $0.reach == 0 }) }
        }
        XCTAssertTrue(motion.jacks.contains { $0.reach > 0 }, "站好之後照常彈出來")
    }

    /// 主角的機關在收回書裡之前收好，支撐的紙條由書頁長上去，不會憑空出現。
    func testGestureFoldsAwayAndTheStrutGrows() {
        XCTAssertEqual(PopupDrop.gesture(0.9), 0)
        XCTAssertGreaterThan(PopupDrop.gesture(1.4), 0.95)
        XCTAssertEqual(PopupDrop.gesture(2.0), 0)
        var beat = BeatField(), motion = PopupMotion(), last: Float = 0, tallest: Float = 0
        for i in 0..<142 {
            let now = frame(kick: i == 0 ? 1 : 0, drop: i == 0 ? 1 : 0)
            beat.update(frame: now, dt: dt)
            motion.update(frame: now, beat: beat)
            guard beat.drop.age > 1.5 else { continue }
            // 森林的主角站在 x = 1.45，z = -0.33。
            let strut = cards(motion, beat).first { $0.right.w == 0.045 && abs($0.origin.z + 0.33) < 1e-3 }?.up.w ?? 0
            XCTAssertLessThan(abs(strut - last), 0.35, "\(beat.drop.age) 秒")
            (last, tallest) = (strut, max(tallest, strut))
        }
        XCTAssertGreaterThan(tallest, 1.5)
    }

    func testKickLiftsTheSpectrumOnTheHitFrameAndScalesWithStrength() {
        /// 頻譜紙片露出來的總高度。
        func height(kick: Float) -> Float {
            var beat = BeatField(), motion = PopupMotion()
            for index in 0...60 {
                let frame = frame(kick: index == 60 ? kick : 0)
                beat.update(frame: frame, dt: dt)
                motion.update(frame: frame, beat: beat)
            }
            return cards(motion, beat).reduce(0) { $0 + ($1.origin.w > 0 ? $1.up.w - $1.origin.w : 0) }
        }
        let still = height(kick: 0), soft = height(kick: 0.4), hard = height(kick: 1)
        XCTAssertGreaterThan(hard - still, 44 * 0.15, "強的大鼓在同一幀讓每一片平均跳起一大截")
        XCTAssertGreaterThan(soft, still)
        XCTAssertGreaterThan(hard - still, (soft - still) * 4)
    }
}
