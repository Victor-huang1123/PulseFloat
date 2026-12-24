import PulseFloatCore
@testable import PulseFloatScene
import XCTest

/// 水舞專屬的測試：大鼓當幀就看得到而且隨強度縮放、張力由外往內關掉噴嘴、
/// 水照彈道落完才靜止，而且靜音打開與聽完音樂再停下是同一張圖。
@MainActor
final class FountainThemeTests: XCTestCase {
    private let dt = 1.0 / 60, width = 402, height = 155

    private func frame(_ index: Int, level: Float = 0.5, kick: Float = 0, drop: Float = 0, tension: Float = 0) -> SpectrumFrame {
        var f = AudioFeatures()
        f.activity = 1
        f.time = Double(index) * dt
        f.bass = level
        f.energy = level
        f.level = level
        f.kick = kick
        f.drop = drop
        f.tension = tension
        let values = [Float](repeating: level, count: 64)
        return SpectrumFrame(values: values, peaks: values, bass: level, features: f)
    }

    private func renderer() throws -> SceneRenderer {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.setTheme(.fountain, settings: SceneSettings(palette: .glacier))
        return renderer
    }

    func testKickFiresTheCentreCannonOnTheSameFrameAndScalesWithStrength() throws {
        func base(_ kick: Float) throws -> Int {
            let renderer = try renderer()
            var i = 0
            while i < 40 { renderer.advance(frame: frame(i, level: 0.1), dt: dt); i += 1 }
            let shot = try XCTUnwrap(renderer.renderOffscreen(frame: frame(i, level: 0.1, kick: kick), dt: dt, width: width, height: height))
            var sum = 0, y = 112
            while y < 140 {
                var x = 181
                while x < 221 { sum += Int(shot.pixels[(y * width + x) * 4 + 1]); x += 1 }
                y += 1
            }
            return sum
        }
        let still = try base(0), weak = try base(0.35), strong = try base(1)
        XCTAssertGreaterThan(weak, still)
        XCTAssertGreaterThan(strong - still, (weak - still) * 2, "輕的一下只是小小的湧泉")
    }

    func testTensionClosesTheNozzlesFromTheEndsAndTheDropReopensThemAfterTheCurtain() {
        var beat = BeatField(), motion = FountainMotion()
        func step(_ frame: SpectrumFrame, _ dt: Double) { beat.update(frame: frame, dt: dt); motion.update(frame: frame, beat: beat, amount: 1) }
        let centre = FountainMotion.jetCount / 2 + 4
        var i = 0
        while i < 60 { step(frame(i), dt); i += 1 }
        let open = motion.levels[centre]
        while i < 180 { step(frame(i, tension: 0.4), dt); i += 1 }
        XCTAssertEqual(motion.levels[0], 0, "最外側先關")
        XCTAssertGreaterThan(motion.levels[centre], open * 0.8)
        while i < 300 { step(frame(i, tension: 1), dt); i += 1 }
        XCTAssertEqual(motion.levels[centre], 0)
        step(frame(i, kick: 1, drop: 1), dt)
        while beat.drop.strength > 0 { i += 1; step(frame(i), dt) }
        XCTAssertEqual(motion.levels[0], open, accuracy: 0.06, "大場面結束時整排都回來了")
        XCTAssertEqual(FountainMotion.dropClock(0), 0)
        // 場景時間在最高點變慢，但永遠不會倒退。
        var age: Float = 0
        while age < 2.4 { XCTAssertGreaterThan(FountainMotion.dropClock(age + 0.01), FountainMotion.dropClock(age)); age += 0.01 }
    }

    /// 爆點結束、交回平常畫面的那一幀，變化量和前後幾幀差不多（光柱曾經在這裡一次全部變亮）。
    func testTheDropHandsBackToNormalPlayWithoutAJump() throws {
        let renderer = try renderer()
        var i = 0, last: [UInt8] = [], changes: [Double] = []
        while i < 200 {
            let image = try XCTUnwrap(renderer.renderOffscreen(frame: frame(i, kick: i == 30 ? 1 : 0, drop: i == 30 ? 1 : 0), dt: dt, width: width, height: height))
            if i > 30 + 130 {
                var sum = 0, k = 0
                while k < last.count { sum += abs(Int(last[k]) - Int(image.pixels[k])); k += 1 }
                changes.append(Double(sum) / Double(last.count))
            }
            last = image.pixels
            i += 1
        }
        let typical = changes.sorted()[changes.count / 2]
        XCTAssertLessThan(try XCTUnwrap(changes.max()), typical * 1.8)
    }

    func testSilenceAfterMusicLeavesTheSamePictureAsOpeningInSilence() throws {
        let silent = SpectrumFrame.silent(bandCount: 64), fresh = try renderer()
        let opened = try XCTUnwrap(fresh.renderOffscreen(frame: silent, dt: dt, width: width, height: height))
        XCTAssertGreaterThan(opened.visibleRatio, 0.1, "靜止時是一座完整的水池")
        for (coarse, dropped) in [(1.0 / 60, true), (0.05, false)] {
            let used = try renderer()
            var i = 0
            while i < 90 { used.advance(frame: frame(i, kick: i % 20 == 0 ? 1 : 0, drop: dropped && i == 80 ? 1 : 0), dt: coarse); i += 1 }
            var t = 0.0
            while t < 3 { used.advance(frame: silent, dt: coarse); t += coarse }
            XCTAssertTrue(used.isAtRest)
            let rested = try XCTUnwrap(used.renderOffscreen(frame: silent, dt: coarse, width: width, height: height))
            XCTAssertTrue(rested.pixels == opened.pixels)
        }
    }
}
