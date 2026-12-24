import PulseFloatCore
import PulseFloatScene
import XCTest

/// 雨窗：大鼓在那一幀就有反應、強度決定幅度；爆點把霧洗掉；爆點中途靜音也能在 3 秒內停下，停下後的畫面完整。
@MainActor
final class RainThemeTests: XCTestCase {
    private let width = 402, height = 155
    private let dt = 1.0 / 60

    private func makeRenderer() throws -> SceneRenderer {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.setTheme(.rain, settings: SceneSettings(palette: .glacier, quality: .low))
        return renderer
    }

    private func draw(_ renderer: SceneRenderer, _ frame: SpectrumFrame, dt: Double? = nil) throws -> SceneImage {
        try XCTUnwrap(renderer.renderOffscreen(frame: frame, dt: dt ?? self.dt, width: width, height: height))
    }

    private func music(_ index: Int, kick: Float = 0, tension: Float = 0, drop: Float = 0) -> SpectrumFrame {
        var features = AudioFeatures()
        features.activity = 1
        features.time = Double(index) * dt
        features.level = 0.4
        features.kick = kick
        features.tension = tension
        features.drop = drop
        let values = [Float](repeating: 0.5, count: 64)
        return SpectrumFrame(values: values, peaks: values, bass: 0.4, features: features)
    }

    private func silence(_ index: Int) -> SpectrumFrame {
        var features = AudioFeatures()
        features.time = Double(index) * dt
        let values = [Float](repeating: 0, count: 64)
        return SpectrumFrame(values: values, peaks: values, bass: 0, features: features)
    }

    private func difference(_ a: SceneImage, _ b: SceneImage) -> Double {
        var total = 0.0, i = 0
        while i < a.pixels.count {
            total += Double(abs(Int(a.pixels[i]) - Int(b.pixels[i])))
            i += 1
        }
        return total / Double(max(1, a.pixels.count))
    }

    /// 相鄰像素的平均亮度差：霧裡低、清楚的城市高。
    private func sharpness(_ image: SceneImage) -> Double {
        var total = 0.0, count = 0.0, y = image.height / 5
        while y < image.height * 7 / 10 {
            var x = image.width / 10
            while x < image.width * 9 / 10 {
                let i = (y * image.width + x) * 4
                total += Double(abs(Int(image.pixels[i + 1]) - Int(image.pixels[i + 5])))
                count += 1
                x += 1
            }
            y += 1
        }
        return total / max(1, count)
    }

    func testKickShowsOnItsOwnFrameAndScalesWithStrength() throws {
        func after(_ kick: Float) throws -> SceneImage {
            let renderer = try makeRenderer()
            var i = 0
            while i < 30 {
                renderer.advance(frame: music(i), dt: dt)
                i += 1
            }
            return try draw(renderer, music(30, kick: kick))
        }
        let calm = try after(0)
        let strong = difference(try after(1), calm), weak = difference(try after(0.3), calm)
        XCTAssertGreaterThan(strong, 2, "打下的那一幀街燈就要亮起來")
        XCTAssertGreaterThan(strong, 3 * weak, "輕的一下反應要小得多")
        XCTAssertGreaterThan(weak, 0)
    }

    func testDropWashesTheFogAwayAndStillSettlesWhenInterrupted() throws {
        let renderer = try makeRenderer()
        var i = 0
        while i < 60 {
            renderer.advance(frame: music(i, tension: Float(i) / 60), dt: dt)
            i += 1
        }
        let foggy = try draw(renderer, music(i, tension: 1))
        renderer.advance(frame: music(i + 1, kick: 1, drop: 1), dt: dt)
        i = 62
        while i < 122 {
            renderer.advance(frame: music(i), dt: dt)
            i += 1
        }
        let clear = try draw(renderer, music(i))
        XCTAssertGreaterThan(sharpness(clear), 2 * sharpness(foggy), "霧洗掉之後城市要清楚")

        // 大場面演到一半音樂停了：3 秒（每幀 0.05 秒）之內要停住，而且玻璃上仍有水滴與霧。
        var k = 0
        while k < 60 {
            renderer.advance(frame: silence(i), dt: 0.05)
            k += 1
        }
        let still = try draw(renderer, silence(i), dt: 0.05)
        XCTAssertTrue(renderer.isAtRest)
        XCTAssertEqual(still.pixels, try draw(renderer, silence(i), dt: 0.05).pixels)
        XCTAssertLessThan(sharpness(still), 0.8 * sharpness(clear), "靜止時霧已經回來")
    }

    func testSilenceRightAfterTheDropStillSettlesWithinThreeSeconds() throws {
        let renderer = try makeRenderer()
        var i = 0
        while i < 60 {
            renderer.advance(frame: music(i), dt: dt)
            i += 1
        }
        renderer.advance(frame: music(i, kick: 1, drop: 1), dt: dt)
        var k = 0
        while k < 180 {
            renderer.advance(frame: silence(i), dt: dt)
            k += 1
        }
        XCTAssertTrue(renderer.isAtRest, "最後補上的水滴也要在 3 秒內落定")
    }

    func testResizingInSilenceGivesTheSamePictureAsOpeningAtThatSize() throws {
        let resized = try makeRenderer(), fresh = try makeRenderer()
        var i = 0
        while i < 240 {
            let frame = i < 90 ? music(i, kick: i % 30 == 0 ? 1 : 0) : silence(90)
            resized.advance(frame: frame, dt: dt)
            fresh.advance(frame: frame, dt: dt)
            i += 1
        }
        for (w, h) in [(402, 155), (640, 180), (300, 200), (517, 171), (402, 155)] {
            _ = resized.renderOffscreen(frame: silence(90), dt: dt, width: w, height: h)
        }
        let direct = try draw(fresh, silence(90))
        XCTAssertEqual(try draw(resized, silence(90)).pixels, direct.pixels)
        XCTAssertTrue(resized.isAtRest)
    }
}
