import PulseFloatCore
@testable import PulseFloatScene
import simd
import XCTest

/// 合成波公路專屬的測試：大鼓當幀點亮車尾而且幅度跟著強度、音樂停了車只會越來越慢、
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

    func testTheCarOnlySlowsDownWhenTheMusicStops() {
        let silence = SpectrumFrame.silent(bandCount: 64)
        // 停在一圈裡的任何位置、平常或張力最高時，放開油門之後都不能再加速。
        for tension: Float in [0, 0.9] {
            for (length, step) in [(37, dt), (71, 0.05), (101, dt), (173, dt)] {
                var beat = BeatField(), motion = OutrunMotion()
                func advance(_ frame: SpectrumFrame, _ dt: Double) { beat.update(frame: frame, dt: dt); motion.update(frame: frame, beat: beat, amount: 1) }
                var i = 0
                while i < length { advance(frame(i, tension: tension), dt); i += 1 }
                var speed = motion.speed, t = 0.0
                while t < 3 {
                    advance(silence, step)
                    XCTAssertLessThanOrEqual(motion.speed, speed, "只會越來越慢")
                    speed = motion.speed
                    t += step
                }
                XCTAssertTrue(motion.isAtRest, "三秒內停好車")
            }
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
