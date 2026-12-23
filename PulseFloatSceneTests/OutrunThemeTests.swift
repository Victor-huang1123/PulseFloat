import PulseFloatCore
@testable import PulseFloatScene
import simd
import XCTest

/// 合成波公路專屬的測試：大鼓當幀點亮車尾而且幅度跟著強度、停車的位置與先前的音樂無關、
/// 爆點結束時的鏡頭與夕陽剛好接回平常的畫面。
@MainActor
final class OutrunThemeTests: XCTestCase {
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

    private func renderer() throws -> SceneRenderer {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.setTheme(.outrun, settings: SceneSettings(palette: .glacier))
        return renderer
    }

    func testKickLightsTheTailOnTheSameFrameAndScalesWithStrength() throws {
        let width = 402, height = 155
        func red(_ kick: Float) throws -> Int {
            let renderer = try renderer()
            var i = 0
            while i < 60 { renderer.advance(frame: frame(i), dt: dt); i += 1 }
            let shot = try XCTUnwrap(renderer.renderOffscreen(frame: frame(i, kick: kick), dt: dt, width: width, height: height))
            var sum = 0, y = 105
            while y < 150 {
                var x = 110
                while x < 230 {
                    let p = (y * width + x) * 4
                    sum += abs(Int(shot.pixels[p]) - Int(shot.pixels[p + 2]))
                    x += 1
                }
                y += 1
            }
            return sum
        }
        let still = try red(0), weak = try red(0.35), strong = try red(1)
        XCTAssertGreaterThan(strong, still * 11 / 10, "重的一下當幀就看得到")
        XCTAssertGreaterThan(strong - still, (weak - still) * 2, "輕的一下只是小小一閃")
    }

    func testTheCarAlwaysParksInTheSamePlace() throws {
        let silence = SpectrumFrame.silent(bandCount: 64)
        let fresh = try renderer(), rest = try XCTUnwrap(fresh.renderOffscreen(frame: silence, dt: dt, width: 520, height: 200))
        for (length, step) in [(37, dt), (101, 0.05), (173, dt)] {
            let played = try renderer()
            var i = 0
            while i < length { played.advance(frame: frame(i, kick: i % 20 == 0 ? 1 : 0, tension: Float(i) / 173), dt: dt); i += 1 }
            played.advance(frame: frame(i, kick: 1, drop: 1), dt: dt)
            var t = 0.0
            while t < 3 { played.advance(frame: silence, dt: step); t += step }
            XCTAssertTrue(played.isAtRest, "三秒內停好車")
            let parked = try XCTUnwrap(played.renderOffscreen(frame: silence, dt: dt, width: 520, height: 200))
            XCTAssertTrue(parked.pixels == rest.pixels, "停下來的畫面與一開始在靜音中打開的相同")
        }
    }

    func testTheDropLandsOnTheOrdinaryViewWithoutAJump() {
        var beat = BeatField(), motion = OutrunMotion()
        func view(dropped: BeatField) -> OutrunScene {
            OutrunScene(width: 804, height: 310, motion: motion, beat: dropped, tones: OutrunTones(.glacier), amount: 1, detail: 2)
        }
        func step(_ frame: SpectrumFrame) { beat.update(frame: frame, dt: dt); motion.update(frame: frame, beat: beat, amount: 1) }
        var i = 0
        while i < 150 { step(frame(i, tension: Float(i) / 150)); i += 1 }
        step(frame(i, kick: 1, drop: 1))
        while beat.drop.strength > 0, beat.drop.age < BeatField.dropLifetime - 0.03 { i += 1; step(frame(i)) }
        let last = view(dropped: beat)
        while beat.drop.strength > 0 { i += 1; step(frame(i)) }
        let plain = view(dropped: beat)
        XCTAssertLessThan(simd_distance(last.camera, plain.camera), 0.01)
        XCTAssertLessThan(simd_distance(last.forward, plain.forward), 0.002)
        XCTAssertLessThan(abs(last.sun.y - plain.sun.y) + abs(last.sun.z - plain.sun.z), 0.004)
        XCTAssertEqual(last.drop.z, 0, "路已經攤平")
        XCTAssertEqual(last.drop.w, 0, "光帶已經散去")
        XCTAssertEqual(last.body.y, plain.body.y, accuracy: 0.02)
    }
}
