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
