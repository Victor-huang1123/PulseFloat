import PulseFloatCore
@testable import PulseFloatScene
import XCTest

/// 時空隧道專屬的測試：大鼓的光環在打下的那一幀就看得見、由深處往外衝；低音推動地板、高音推動天花板；音樂停止後飛行也停止。
@MainActor
final class TunnelThemeTests: XCTestCase {
    private let dt = 1.0 / 60
    private let width = 520, height = 200

    private func frame(low: Float, high: Float, kick: Float = 0, activity: Float = 1) -> SpectrumFrame {
        var values = [Float](repeating: high, count: 64)
        var i = 0
        while i < 16 { values[i] = low; i += 1 }
        var f = AudioFeatures()
        f.activity = activity
        f.kick = kick
        return SpectrumFrame(values: values, peaks: values, bass: 0, features: f)
    }

    /// 一次大鼓後第 frames 幀，比沒有大鼓時多出來的光：總量，以及離畫面中央的平均距離（0...1）。
    private func ring(after frames: Int) throws -> (total: Double, radius: Double) {
        func image(kick: Float) throws -> SceneImage {
            let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
            // 柔和模式的視野推近最小，兩張圖的差異幾乎只有光。
            renderer.setTheme(.tunnel, settings: SceneSettings(effects: .calm))
            let quiet = frame(low: 0.2, high: 0.2)
            var i = 0
            while i < 30 { renderer.advance(frame: quiet, dt: dt); i += 1 }
            var next = frame(low: 0.2, high: 0.2, kick: kick)
            i = 0
            while i < frames { renderer.advance(frame: next, dt: dt); next = quiet; i += 1 }
            return try XCTUnwrap(renderer.renderOffscreen(frame: next, dt: dt, width: width, height: height))
        }
        let a = try image(kick: 1), b = try image(kick: 0)
        var total = 0.0, weighted = 0.0, y = 0
        while y < height {
            var x = 0
            while x < width {
                let i = (y * width + x) * 4
                let delta = Double(max(0, Int(a.pixels[i + 1]) - Int(b.pixels[i + 1]) - 24))
                let radius = max(abs(Double(x) / Double(width) - 0.5), abs(Double(y) / Double(height) - 0.5)) * 2
                total += delta
                weighted += delta * radius
                x += 1
            }
            y += 1
        }
        return (total, total > 0 ? weighted / total : 0)
    }

    func testKickIsVisibleAtOnceAndItsRingRushesOutward() throws {
        let hit = try ring(after: 0), deep = try ring(after: 11), near = try ring(after: 18)
        XCTAssertGreaterThan(hit.total, 20_000, "打下的那一幀就要看到最近的一環與出口變亮")
        XCTAssertGreaterThan(deep.total, 20_000)
        XCTAssertGreaterThan(near.radius, deep.radius + 0.15, "光環要由深處衝向鏡頭：\(deep.radius) → \(near.radius)")
    }

    func testBassRaisesTheFloorAndTrebleRaisesTheCeiling() {
        func heights(low: Float, high: Float) -> (floor: Float, ceiling: Float) {
            var motion = TunnelMotion(), beat = BeatField()
            let input = frame(low: low, high: high)
            var i = 0
            while i < 60 {
                beat.update(frame: input, dt: dt)
                motion.update(values: input.values, beat: beat, amount: 1)
                i += 1
            }
            // 第三環（眼前）左右兩側的平均。
            var floor: Float = 0, ceiling: Float = 0, side = 0
            while side < 2 {
                let base = (3 * 2 + side) * TunnelMotion.lanes
                floor += motion.cells[base].x + motion.cells[base + 1].x
                ceiling += motion.cells[base + TunnelMotion.lanes - 1].x + motion.cells[base + TunnelMotion.lanes - 2].x
                side += 1
            }
            return (floor, ceiling)
        }
        let bass = heights(low: 0.9, high: 0.1), treble = heights(low: 0.1, high: 0.9)
        XCTAssertGreaterThan(bass.floor, bass.ceiling * 1.5)
        XCTAssertGreaterThan(treble.ceiling, treble.floor * 1.5)
    }

    func testFlightStopsWithinThreeSecondsAndKeepsTheLandscape() {
        var motion = TunnelMotion(), beat = BeatField()
        let start = motion.travel
        var i = 0
        while i < 120 {
            let input = frame(low: 0.8, high: 0.5, kick: i % 30 == 0 ? 1 : 0)
            beat.update(frame: input, dt: dt)
            motion.update(values: input.values, beat: beat, amount: 1.6)
            i += 1
        }
        XCTAssertGreaterThan(motion.travel, start + 1, "有音樂時要往前飛")
        i = 0
        while i < 180 {
            beat.update(frame: .silent(bandCount: 64), dt: dt)
            motion.update(values: [], beat: beat, amount: 1.6)
            i += 1
        }
        XCTAssertTrue(motion.isAtRest)
        let stopped = motion.travel
        beat.update(frame: .silent(bandCount: 64), dt: dt)
        motion.update(values: [], beat: beat, amount: 1.6)
        XCTAssertEqual(motion.travel, stopped)
        XCTAssertGreaterThan(motion.cells.map(\.x).max() ?? 0, 0.05, "靜止時牆面仍有起伏")
    }
}
