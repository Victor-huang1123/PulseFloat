import PulseFloatCore
@testable import PulseFloatScene
import XCTest

/// 霓虹光暈專屬的測試：電弧沿中線由低音端跑到高音端、餘暉留在原地再熄滅、大聲時管子仍一支一支分得開。
@MainActor
final class NeonThemeTests: XCTestCase {
    private let dt = 1.0 / 60
    private let width = 520, height = 200

    private func frame(_ value: Float, low: Float? = nil, onset: Float = 0) -> SpectrumFrame {
        var values = [Float](repeating: value, count: 64)
        if let low {
            var i = 0
            while i < 12 { values[i] = low; i += 1 }
        }
        var f = AudioFeatures()
        f.activity = 1
        f.onsetEnvelope = onset
        f.kick = onset
        return SpectrumFrame(values: values, peaks: values, bass: 0, features: f)
    }

    private func makeRenderer() throws -> SceneRenderer {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.setTheme(.neon, settings: SceneSettings())
        return renderer
    }

    /// 一個像素的 R + G + B。
    private func light(_ image: SceneImage, _ x: Int, _ y: Int) -> Int {
        let i = (y * image.width + x) * 4
        return Int(image.pixels[i]) + Int(image.pixels[i + 1]) + Int(image.pixels[i + 2])
    }

    func testKickRunsACurrentAlongTheCentreLine() throws {
        /// 打鼓後第 frames 幀，中線附近比靜止時多出來的光集中在哪裡（0 左端...1 右端）。
        func arcPosition(after frames: Int) throws -> Double {
            let renderer = try makeRenderer(), steady = try makeRenderer()
            var i = 0
            while i < 40 {
                renderer.advance(frame: frame(0.1), dt: dt)
                steady.advance(frame: frame(0.1), dt: dt)
                i += 1
            }
            renderer.advance(frame: frame(0.1, low: 0.6, onset: 1), dt: dt)
            i = 0
            while i < frames {
                renderer.advance(frame: frame(0.1), dt: dt)
                i += 1
            }
            let a = try XCTUnwrap(renderer.renderOffscreen(frame: frame(0.1), dt: dt, width: width, height: height))
            let b = try XCTUnwrap(steady.renderOffscreen(frame: frame(0.1), dt: dt, width: width, height: height))
            var total = 0.0, weighted = 0.0
            var x = 0
            while x < width {
                var y = height / 2 - 6
                while y < height / 2 + 6 {
                    let delta = Double(max(0, light(a, x, y) - light(b, x, y)))
                    total += delta
                    weighted += delta * Double(x) / Double(width)
                    y += 1
                }
                x += 1
            }
            XCTAssertGreaterThan(total, 2000, "放電要看得到")
            return weighted / max(1, total)
        }
        let early = try arcPosition(after: 2), late = try arcPosition(after: 20)
        XCTAssertLessThan(early, 0.35, "由低音端出發")
        XCTAssertGreaterThan(late, early + 0.2, "往高音端移動")
    }

    func testGhostStaysInPlaceThenFadesToNothing() {
        var tubes = NeonTubes(), beat = BeatField()
        tubes.resize(10)
        func step(_ value: Float, _ count: Int) {
            var i = 0
            while i < count {
                let next = frame(value)
                beat.update(frame: next, dt: dt)
                tubes.update(frame: next, beat: beat, amount: 1)
                i += 1
            }
        }
        let top = 3 * NeonTubes.ghostRows + NeonTubes.ghostRows - 3
        step(1, 5)
        XCTAssertEqual(tubes.ghosts[top], 1, accuracy: 0.01)
        step(0, 4)
        XCTAssertEqual(tubes.tubes[3].x, 0, "管子已經落下")
        XCTAssertGreaterThan(tubes.ghosts[top], 0.4, "餘暉還留在原來的高度")
        step(0, 90)
        XCTAssertEqual(tubes.ghosts.max(), 0, "餘暉要完全熄滅")
        XCTAssertTrue(tubes.isSettled)
    }

    func testResizingKeepsTheTubesWithoutASurge() {
        var tubes = NeonTubes(), beat = BeatField()
        tubes.resize(41)
        let steady = frame(0.6, low: 0.9)
        func step() {
            beat.update(frame: steady, dt: dt)
            tubes.update(frame: steady, beat: beat, amount: 1)
        }
        for _ in 0..<60 { step() }
        tubes.resize(44)
        XCTAssertEqual(tubes.tubes[2].x, tubes.tubes[3].x, accuracy: 0.05)
        XCTAssertGreaterThan(tubes.tubes[30].x, 0.4, "換管數的那一幀不能變暗")
        XCTAssertGreaterThan(tubes.ghosts[30 * NeonTubes.ghostRows + 5], 0.9)
        step()
        XCTAssertLessThan(tubes.tubes[30].z, 0.05, "音量沒變，不能誤判成往上衝")
    }

    func testTubesStaySeparateAtFullVolume() throws {
        let renderer = try makeRenderer()
        var i = 0
        while i < 30 { renderer.advance(frame: frame(1), dt: dt); i += 1 }
        let image = try XCTUnwrap(renderer.renderOffscreen(frame: frame(1), dt: dt, width: 1040, height: 400))
        // 中段一條水平線上，沿線亮度的起伏：管芯至少比管間亮一半，而且數得出每一支。
        var bright: [Int] = []
        var x = 200
        while x < 840 { bright.append(light(image, x, 120)); x += 1 }
        let high = bright.max() ?? 0, low = bright.min() ?? 0
        XCTAssertGreaterThan(Double(high), Double(low) * 1.5)
        let middle = (high + low) / 2
        var crossings = 0
        i = 1
        while i < bright.count {
            if bright[i - 1] <= middle && bright[i] > middle { crossings += 1 }
            i += 1
        }
        XCTAssertGreaterThan(crossings, 20, "管子不能糊成一塊")
    }

    func testDropLandsOnTheOrdinaryPicture() throws {
        // 張力退掉、爆點演完之後，都要和從來沒發生過逐像素相同。
        let plain = try makeRenderer(), relaxed = try makeRenderer(), dropped = try makeRenderer()
        var step = 0
        while step < 420 {
            var tense = frame(0.5), burst = frame(0.5)
            if step < 60 { (tense.features.tension, burst.features.tension) = (1, 1) }
            if step == 60 { burst.features.drop = 1 }
            plain.advance(frame: frame(0.5), dt: dt)
            relaxed.advance(frame: tense, dt: dt)
            dropped.advance(frame: burst, dt: dt)
            step += 1
        }
        let images = try [plain, relaxed, dropped].map {
            try XCTUnwrap($0.renderOffscreen(frame: frame(0.5), dt: dt, width: width, height: height)).pixels
        }
        XCTAssertTrue(images[0] == images[1], "張力退掉之後")
        XCTAssertTrue(images[0] == images[2], "爆點落地之後")
    }
}
