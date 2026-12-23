import PulseFloatCore
@testable import PulseFloatScene
import XCTest

/// 雪夜專屬的測試：大鼓在同一幀點亮樹頂、張力讓燈由外往內熄掉而爆點由星星往外點亮、
/// 靜音打開與聽完音樂再停下（中途縮放、爆點被打斷）是同一張圖。
@MainActor
final class SnowThemeTests: XCTestCase {
    private let dt = 1.0 / 60

    private func frame(_ index: Int, kick: Float = 0, drop: Float = 0, tension: Float = 0) -> SpectrumFrame {
        var f = AudioFeatures()
        f.activity = 1
        f.time = Double(index) * dt
        f.bass = 0.5
        f.energy = 0.5
        f.level = 0.5
        f.kick = kick
        f.drop = drop
        f.tension = tension
        let values = [Float](repeating: 0.5, count: 64)
        return SpectrumFrame(values: values, peaks: values, bass: 0.5, features: f)
    }

    private func renderer(_ settings: SceneSettings = SceneSettings(palette: .glacier)) throws -> SceneRenderer {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.setTheme(.snow, settings: settings)
        return renderer
    }

    func testKickLightsTheTreetopOnTheSameFrameAndScalesWithStrength() throws {
        let width = 402, height = 155
        func top(_ kick: Float) throws -> Int {
            let renderer = try renderer()
            var i = 0
            while i < 40 { _ = renderer.renderOffscreen(frame: frame(i), dt: dt, width: width, height: height); i += 1 }
            let shot = try XCTUnwrap(renderer.renderOffscreen(frame: frame(i, kick: kick), dt: dt, width: width, height: height))
            var sum = 0, y = 5
            while y < 50 {
                var x = 224
                while x < 284 { sum += Int(shot.pixels[(y * width + x) * 4 + 1]); x += 1 }
                y += 1
            }
            return sum
        }
        let still = try top(0), weak = try top(0.35), strong = try top(1)
        XCTAssertGreaterThan(strong, still * 13 / 10, "重的一下當幀就看得到")
        XCTAssertGreaterThan(weak, still)
        XCTAssertGreaterThan(strong - still, (weak - still) * 3, "輕的一下只是小小一閃")
    }

    func testTensionPutsTheLampsOutFromTheFarEndAndTheDropLightsThemFromTheStar() {
        let layout = SnowLayout(width: 402), far: Float = 230, near: Float = 20
        var beat = BeatField(), motion = SnowMotion()
        func order(_ distance: Float) -> Float { 1 - distance / (layout.width * 0.62) }
        func gate(_ distance: Float) -> Float { motion.gate(order: order(distance), distance: distance, ring: SnowMotion.ring(beat)) }
        func step(_ frame: SpectrumFrame) { beat.update(frame: frame, dt: dt); motion.update(frame: frame, beat: beat) }
        var i = 0
        while i < 120 { step(frame(i, tension: 0.5)); i += 1 }
        XCTAssertEqual(gate(far), 0, "離星星最遠的先熄")
        XCTAssertEqual(gate(near), 1)
        while i < 240 { step(frame(i, tension: 1)); i += 1 }
        XCTAssertEqual(gate(near), 0, accuracy: 0.01)
        step(frame(i, kick: 1, drop: 1))
        XCTAssertEqual(gate(far), 0, "爆點那一幀光環還沒到")
        var lit: [Int] = []
        for distance in [near, far] {
            while gate(distance) < 0.99, i < 400 { i += 1; step(frame(i)) }
            lit.append(i)
        }
        XCTAssertLessThan(lit[0], lit[1], "由近而遠點亮")
        XCTAssertLessThan(lit[1], 240 + 60, "一秒內整座森林都亮了")
    }

    func testSilenceAlwaysEndsOnTheSamePicture() throws {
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
