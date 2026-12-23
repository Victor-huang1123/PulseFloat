import PulseFloatCore
import PulseFloatScene
import XCTest

/// 夜櫻：陣風的光由樹幹往兩側走、頻段由左到右點亮垂枝、爆點演到一半靜音也回到同一棵滿開的樹。
@MainActor
final class BlossomThemeTests: XCTestCase {
    private let width = 804, height = 310
    private let dt = 1.0 / 60
    private let silent = SpectrumFrame.silent(bandCount: 64)

    private func makeRenderer() throws -> SceneRenderer {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.setTheme(.blossom, settings: SceneSettings(palette: .glacier, quality: .high, effects: .standard))
        return renderer
    }

    private func draw(_ renderer: SceneRenderer, _ frame: SpectrumFrame, dt: Double? = nil) throws -> SceneImage {
        try XCTUnwrap(renderer.renderOffscreen(frame: frame, dt: dt ?? self.dt, width: width, height: height))
    }

    private func music(_ index: Int, values: [Float]? = nil, kick: Float = 0, drop: Float = 0, tension: Float = 0) -> SpectrumFrame {
        var features = AudioFeatures()
        features.activity = 1
        features.time = Double(index) * dt
        features.level = 0.4
        features.kick = kick
        features.drop = drop
        features.tension = tension
        let values = values ?? [Float](repeating: 0.3, count: 64)
        return SpectrumFrame(values: values, peaks: values, bass: 0.3, features: features)
    }

    /// 畫面寬度的一段、水線以上的平均亮度。
    private func brightness(_ image: SceneImage, _ range: ClosedRange<Double>) -> Double {
        var total = 0.0, count = 0.0, y = height / 12
        while y < height * 3 / 4 {
            var x = Int(range.lowerBound * Double(width))
            while x < Int(range.upperBound * Double(width)) {
                let i = (y * width + x) * 4
                total += Double(image.pixels[i]) + Double(image.pixels[i + 1]) + Double(image.pixels[i + 2])
                count += 3
                x += 1
            }
            y += 1
        }
        return total / count
    }

    func testGustStartsAtTheTrunkOnTheHitFrameAndReachesTheTips() throws {
        let plain = try makeRenderer(), hit = try makeRenderer()
        var index = 0
        while index < 40 {
            _ = try draw(plain, music(index)); _ = try draw(hit, music(index))
            index += 1
        }
        let trunk = 0.54...0.66, far = 0.10...0.24
        let calm = try draw(plain, music(index)), first = try draw(hit, music(index, kick: 1))
        let start = brightness(first, trunk) - brightness(calm, trunk)
        XCTAssertGreaterThan(start, 1.5, "打下的那一幀樹幹旁就要亮")
        XCTAssertLessThan(abs(brightness(first, far) - brightness(calm, far)), start * 0.5, "枝梢還沒輪到")
        var gust = 0.0, frames = 0
        while frames < 24 {
            index += 1
            frames += 1
            let (a, b) = (try draw(hit, music(index)), try draw(plain, music(index)))
            gust = max(gust, brightness(a, far) - brightness(b, far))
        }
        XCTAssertGreaterThan(gust, 3, "0.4 秒內吹到左側的枝梢")
    }

    func testBandsLightTheCurtainsFromLeftToRight() throws {
        func picture(_ lit: Range<Int>) throws -> SceneImage {
            let renderer = try makeRenderer(), values = (0..<64).map { lit.contains($0) ? Float(1) : 0 }
            var image = try draw(renderer, music(0, values: values)), index = 1
            while index < 40 { image = try draw(renderer, music(index, values: values)); index += 1 }
            return image
        }
        let low = try picture(4..<18), high = try picture(48..<62)
        let left = 0.10...0.28, right = 0.76...0.93
        XCTAssertGreaterThan(brightness(low, left), brightness(high, left) + 15)
        XCTAssertGreaterThan(brightness(high, right), brightness(low, right) + 15)
    }

    func testInterruptedDropReturnsToTheSameFullBloom() throws {
        for step in [dt, 0.05] {
            let renderer = try makeRenderer(), untouched = try makeRenderer()
            let bloom = try draw(untouched, silent)
            var index = 0
            while index < 60 {
                _ = try draw(renderer, music(index, tension: Float(index) / 60), dt: step)
                index += 1
            }
            _ = try draw(renderer, music(index, kick: 1, drop: 1), dt: step)
            var image = bloom, elapsed = 0.0
            while elapsed < 3.0 {
                image = try draw(renderer, silent, dt: step)
                elapsed += step
            }
            XCTAssertTrue(renderer.isAtRest, "dt \(step)：3 秒內要停下來")
            XCTAssertTrue(image.pixels == bloom.pixels, "dt \(step)：回到同一棵滿開的樹")
        }
    }
}
