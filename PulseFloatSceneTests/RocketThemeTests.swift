import PulseFloatCore
@testable import PulseFloatScene
import simd
import XCTest

/// 火箭發射：影片的每一段都接得上、鏡頭裡看得到主角、打擊當下就看得到，靜止畫面不受音樂時鐘影響。
@MainActor
final class RocketThemeTests: XCTestCase {
    private typealias Film = RocketFilm
    private let x: Float = -2.6, sun: Float = 5.7
    private let dt = 1.0 / 60

    /// 頭尾和平常的姿勢完全相同，中間沒有任何一段是瞬間移動。
    func testTheFlightLeavesThePadAndLandsExactlyWhereItStood() {
        let home = SIMD3<Float>(x, Film.standing + Film.pivot, 0)
        for t: Float in [0, 2.2, Film.length] {
            XCTAssertLessThan(simd_distance(Film.booster(t, x: x).position, home), 1e-4, "\(t) 秒")
        }
        XCTAssertLessThan(simd_distance(Film.booster(Film.length, x: x).direction, SIMD3(0, 1, 0)), 1e-4)
        for value in [Film.climb(Film.length), Film.legs(Film.length), Film.fins(Film.length), Film.arm(2, Film.length), Film.steam(Film.length),
                      Film.landingSmoke(Film.length).y, Film.launchSmoke(Film.length).y, Film.engine(Film.length).power, Film.zoom(Film.length) - 1] {
            XCTAssertEqual(value, 0, accuracy: 1e-5)
        }
        XCTAssertGreaterThan(Film.engine(0).power, 0.99, "爆點那一幀就要點火")

        // 任何一刻都沒有瞬間移動：相鄰兩步（1/240 秒）的位移幾乎相同。
        // 上面級留在軌道上、鏡頭自己俯衝回來，所以量的是世界座標，鏡頭另外量。
        let step: Float = 1 / 240
        let tracks: [(String, (Float) -> SIMD3<Float>)] = [
            ("推進器", { Film.booster($0, x: self.x).position }), ("上面級", { Film.upper($0, x: self.x, sun: self.sun).position }),
            ("鏡頭", { SIMD3(0, Film.climb($0), 0) }),
        ]
        for (name, track) in tracks {
            var t: Float = step
            while t < Film.length {
                let jolt = simd_length(track(t + step) - 2 * track(t) + track(t - step))
                // 返航那段平滑曲線的加速度最大約 0.094；4 px 的瞬間移動就會超過 0.12。
                XCTAssertLessThan(jolt, 0.12, "\(name)在 \(t) 秒跳了一下")
                t += step
            }
        }
        // 分離前兩節是同一枚火箭；軌道上兩節都在畫面裡。
        XCTAssertLessThan(simd_distance(Film.booster(0.8, x: x).position, Film.upper(0.8, x: x, sun: sun).position), 1e-5)
        for pose in [Film.booster(1.1, x: x), Film.upper(1.1, x: x, sun: sun)] {
            XCTAssertLessThan(abs(pose.position.x), 9)
            XCTAssertLessThan(abs(pose.position.y - Film.climb(1.1) - 2.2), 3.3)
        }
        // 上面級只在蒸氣最濃的時候換回原位。
        XCTAssertEqual(Film.upperFade(2.10), 0)
        XCTAssertGreaterThan(Film.steam(2.16), 0.95)
    }

    private func image(_ renderer: SceneRenderer, _ frame: SpectrumFrame) throws -> SceneImage {
        try XCTUnwrap(renderer.renderOffscreen(frame: frame, dt: dt, width: 402, height: 155))
    }

    private func renderer() throws -> SceneRenderer {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.setTheme(.rocket, settings: SceneSettings())
        return renderer
    }

    /// 霧、海浪與光柱都跟著時鐘漂；停下來之後必須回到和直接打開時一樣的畫面。
    func testRestLooksTheSameAfterMusicAsWhenOpenedInSilence() throws {
        let played = try renderer(), opened = try renderer(), audio = DemoAudio(seed: 11), silence = SpectrumFrame.silent(bandCount: 64)
        for index in 0..<200 {
            var frame = audio.next(dt: dt)
            (frame.features.drop, frame.features.tension) = (index == 150 ? 1 : 0, 0)
            played.advance(frame: frame, dt: dt)
        }
        for _ in 0..<180 { played.advance(frame: silence, dt: dt) }
        XCTAssertTrue(played.isAtRest)
        opened.advance(frame: silence, dt: dt)
        XCTAssertTrue(try image(played, silence).pixels == image(opened, silence).pixels)
    }

    /// 兩張圖 10×10 像素的格子裡平均差最多的一格（每個通道的階數）。
    private func worstCell(_ a: SceneImage, _ b: SceneImage) -> Double {
        var sums = [Int](repeating: 0, count: 41 * 16)
        for i in a.pixels.indices { sums[i / 4 / 402 / 10 * 41 + i / 4 % 402 / 10] += abs(Int(a.pixels[i]) - Int(b.pixels[i])) }
        return Double(sums.max() ?? 0) / 400
    }

    /// 大團的煙散盡、交還給平常的霧時，畫面不能在一幀裡換一個樣子；倒數又開始時也一樣。
    func testTheSceneHandsBackWithoutAJump() throws {
        for tension: Float in [0, 0.5] {
            let theme = try renderer(), count = 64
            var last: SceneImage?, steps: [Double] = []
            for index in 0..<162 {
                var features = AudioFeatures()
                (features.activity, features.time) = (1, Double(index) * dt)
                (features.kick, features.drop) = index == 6 ? (1, 1) : (0, 0)
                features.tension = index > 90 ? min(tension, Float(index - 90) / 60) : 0
                let frame = SpectrumFrame(values: [Float](repeating: 0.4, count: count), peaks: [], bass: 0, features: features)
                guard index >= 146 else { theme.advance(frame: frame, dt: dt); continue }
                let next = try image(theme, frame)
                if let last { steps.append(worstCell(next, last)) }
                last = next
            }
            for k in 1..<steps.count - 1 {
                XCTAssertLessThan(steps[k], 2 * max(steps[k - 1], steps[k + 1]) + 1, "張力 \(tension)，第 \(147 + k) 幀")
            }
        }
    }

    func testAKickChangesThePictureOnItsOwnFrameAndScalesWithStrength() throws {
        func change(_ strength: Float) throws -> Int {
            let hit = try renderer(), plain = try renderer(), audio = DemoAudio(seed: 5)
            for _ in 0..<90 {
                var frame = audio.next(dt: dt)
                (frame.features.kick, frame.features.snap, frame.features.drop, frame.features.tension) = (0, 0, 0, 0)
                hit.advance(frame: frame, dt: dt)
                plain.advance(frame: frame, dt: dt)
            }
            var frame = audio.next(dt: dt)
            (frame.features.kick, frame.features.snap, frame.features.drop, frame.features.tension) = (0, 0, 0, 0)
            let b = try image(plain, frame)
            frame.features.kick = strength
            let a = try image(hit, frame)
            return zip(a.pixels, b.pixels).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) } / 1000
        }
        let strong = try change(1), weak = try change(0.35)
        XCTAssertGreaterThan(weak, 0)
        XCTAssertGreaterThan(strong, weak * 2)
        XCTAssertGreaterThan(strong, 402 * 155 * 4 / 1000, "平均每個通道至少差一階")
    }
}
