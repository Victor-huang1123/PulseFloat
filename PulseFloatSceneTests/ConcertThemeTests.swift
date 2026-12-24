import PulseFloatCore
@testable import PulseFloatScene
import simd
import XCTest

/// 演唱會專屬的測試：大鼓在同一幀讓燈頭彈開並亮起、張力由外往內關燈而爆點那一幀全部打開、
/// 靜音打開與聽完音樂再停下（中途縮放、爆點被打斷）是同一張圖。
@MainActor
final class ConcertThemeTests: XCTestCase {
    private let dt = 1.0 / 60

    private func frame(_ index: Int, kick: Float = 0, drop: Float = 0, tension: Float = 0) -> SpectrumFrame {
        var f = AudioFeatures()
        f.activity = 1
        f.time = Double(index) * dt
        f.energy = 0.5
        f.kick = kick
        f.drop = drop
        f.tension = tension
        let values = [Float](repeating: 0.5, count: 64)
        return SpectrumFrame(values: values, peaks: values, bass: 0.5, features: f)
    }

    /// 只跑燈光控台，不需要 GPU。
    private struct Rig {
        var beat = BeatField(), motion = ConcertMotion(), desk = ConcertDesk()
        let colors = ConcertColors(.glacier)

        mutating func step(_ frame: SpectrumFrame, dt: Double = 1.0 / 60) {
            beat.update(frame: frame, dt: dt)
            motion.update(frame: frame, beat: beat)
            desk.fill(motion: motion, beat: beat, colors: colors, amount: 1)
        }

        func power(_ index: Int) -> Float { SIMD3(desk.beams[index].color.x, desk.beams[index].color.y, desk.beams[index].color.z).max() }
        var total: Float { ConcertStage.fixtures.indices.reduce(0) { $0 + power($1) } }
    }

    func testKickSplaysAndLightsTheBeamsOnTheSameFrameAndScalesWithStrength() {
        func hit(_ kick: Float) -> (total: Float, lean: Float) {
            var rig = Rig()
            var i = 0
            while i < 60 { rig.step(frame(i)); i += 1 }
            rig.step(frame(i, kick: kick))
            let ray = rig.desk.beams[13].direction
            return (rig.total, atan2(ray.x, -ray.y))
        }
        let still = hit(0), weak = hit(0.35), strong = hit(1)
        XCTAssertGreaterThan(strong.total, still.total * 1.4, "重的一下當幀就全部亮起")
        XCTAssertGreaterThan(strong.lean, still.lean + 0.05, "最右邊的燈往外彈開")
        XCTAssertGreaterThan(weak.total, still.total)
        XCTAssertGreaterThan(strong.total - still.total, (weak.total - still.total) * 3, "輕的一下只是小小一亮")
    }

    func testTensionPutsTheLampsOutFromTheOutsideAndTheDropOpensThemAll() {
        var rig = Rig()
        var i = 0
        while i < 90 { rig.step(frame(i, tension: 0.35)); i += 1 }
        XCTAssertLessThan(rig.power(0), 0.01, "最外側的先關")
        XCTAssertGreaterThan(rig.power(6), 0.05, "中間的還亮著")
        while i < 180 { rig.step(frame(i, tension: 1)); i += 1 }
        XCTAssertLessThan(rig.total, 0.01)
        XCTAssertGreaterThan(rig.power(ConcertDesk.soloIndex), 1, "只剩中央一道光")
        rig.step(frame(i, kick: 1, drop: 1))
        for index in ConcertStage.fixtures.indices { XCTAssertGreaterThan(rig.power(index), 0.5, "爆點那一幀每一盞都打開") }
        XCTAssertLessThan(rig.power(ConcertDesk.soloIndex), 0.01)
    }

    /// 沒有封面時大螢幕的光柵一直在轉：要先淡掉，不能在靜止的那一幀才跳回原位。
    func testNothingJumpsOnTheFrameItComesToRest() throws {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.setTheme(.concert, settings: SceneSettings(palette: .glacier))
        var i = 0
        while i < 200 { renderer.advance(frame: frame(i, kick: i % 24 == 0 ? 1 : 0), dt: dt); i += 1 }
        var silence = SpectrumFrame.silent(bandCount: 64), before: [UInt8] = [], last: [UInt8] = []
        silence.features.time = Double(i) * dt
        while !renderer.isAtRest, i < 400 {
            before = last
            last = try XCTUnwrap(renderer.renderOffscreen(frame: silence, dt: dt, width: 804, height: 310)).pixels
            i += 1
        }
        XCTAssertTrue(renderer.isAtRest)
        guard before.count == last.count, last.count == 804 * 310 * 4 else { return XCTFail("沒有畫面可以比較") }
        var worst = 0
        for y in 60..<180 {
            for k in (y * 804 + 270) * 4..<(y * 804 + 535) * 4 { worst = max(worst, abs(Int(before[k]) - Int(last[k]))) }
        }
        XCTAssertLessThan(worst, 4, "大螢幕上的圖形在最後一幀轉了一下")
    }

    func testSilenceAlwaysEndsOnTheSamePicture() throws {
        func renderer() throws -> SceneRenderer {
            let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
            renderer.setTheme(.concert, settings: SceneSettings(palette: .glacier))
            return renderer
        }
        let played = try renderer(), fresh = try renderer(), silence = SpectrumFrame.silent(bandCount: 64)
        var i = 0
        while i < 90 { _ = played.renderOffscreen(frame: frame(i, kick: i % 20 == 0 ? 1 : 0, tension: Float(i) / 90), dt: dt, width: 520, height: 200); i += 1 }
        played.advance(frame: frame(i, kick: 1, drop: 1), dt: dt)
        i = 0
        while i < 60 { played.advance(frame: silence, dt: 0.05); i += 1 }
        XCTAssertTrue(played.isAtRest, "爆點中途靜音，三秒內也要停下來")
        played.apply(SceneSettings(palette: .ember))
        _ = played.renderOffscreen(frame: silence, dt: dt, width: 300, height: 200)
        played.apply(SceneSettings(palette: .glacier))
        let a = try XCTUnwrap(played.renderOffscreen(frame: silence, dt: dt, width: 402, height: 155))
        let b = try XCTUnwrap(fresh.renderOffscreen(frame: silence, dt: dt, width: 402, height: 155))
        XCTAssertTrue(a.pixels == b.pixels, "靜止的畫面只由尺寸與設定決定")
        XCTAssertGreaterThan(a.visibleRatio, 0.5)
    }
}
