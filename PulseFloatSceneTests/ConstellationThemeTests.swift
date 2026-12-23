import PulseFloatCore
import PulseFloatScene
import XCTest

/// 「星圖」的行為：重力波由左往右推開星空、響亮的頻段點亮對應的星、設定會改變畫面、異常輸入後能復原。
@MainActor
final class ConstellationThemeTests: XCTestCase {
    private let width = 520, height = 200, dt = 1.0 / 60

    private func makeRenderer(_ settings: SceneSettings = SceneSettings(palette: .glacier)) throws -> SceneRenderer {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.setTheme(.constellation, settings: settings)
        return renderer
    }

    private func frame(low: Float, high: Float, bands: Int = 64) -> SpectrumFrame {
        var features = AudioFeatures()
        features.activity = 1
        features.level = 0.6
        features.bass = low
        features.treble = high
        features.energy = (low + high) / 2
        let values = (0..<bands).map { $0 < bands / 3 ? low : ($0 >= bands * 2 / 3 ? high : 0) }
        return SpectrumFrame(values: values, peaks: values, bass: low, features: features)
    }

    /// 兩張圖在水平範圍 x（0...1）內每個通道的平均差異。
    private func difference(_ a: SceneImage, _ b: SceneImage, x: ClosedRange<Double>) -> Double {
        var sum = 0.0, count = 0.0
        for row in 0..<a.height {
            for column in Int(x.lowerBound * Double(a.width))..<Int(x.upperBound * Double(a.width)) {
                let i = (row * a.width + column) * 4
                for channel in 0..<3 { sum += abs(Double(a.pixels[i + channel]) - Double(b.pixels[i + channel])) }
                count += 3
            }
        }
        return count > 0 ? sum / count : 0
    }

    func testGravitationalWaveTravelsFromTheBassStarToTheRight() throws {
        // 同一段音樂有沒有一記大鼓的差異：先出現在左邊，之後才到右邊。
        func change(after frames: Int, x: ClosedRange<Double>) throws -> Double {
            let steady = frame(low: 0.30, high: 0)
            var hit = frame(low: 0.62, high: 0)
            hit.features.kick = 1
            func image(_ kick: Bool) throws -> SceneImage {
                let renderer = try makeRenderer()
                for _ in 0..<60 { renderer.advance(frame: steady, dt: dt) }
                renderer.advance(frame: kick ? hit : steady, dt: dt)
                for _ in 1..<frames { renderer.advance(frame: steady, dt: dt) }
                return try XCTUnwrap(renderer.renderOffscreen(frame: steady, dt: dt, width: width, height: height))
            }
            return try difference(image(true), image(false), x: x)
        }
        let left = 0.05...0.35, right = 0.70...0.95
        XCTAssertGreaterThan(try change(after: 8, x: left), 2)
        XCTAssertLessThan(try change(after: 8, x: right), 0.2, "波還沒到右邊")
        XCTAssertGreaterThan(try change(after: 48, x: right), 0.4, "0.8 秒後波經過右邊的星空")
    }

    func testTrebleLightsTheStarsOnTheRight() throws {
        func image(_ frame: SpectrumFrame) throws -> SceneImage {
            let renderer = try makeRenderer()
            for _ in 0..<80 { renderer.advance(frame: frame, dt: dt) }
            return try XCTUnwrap(renderer.renderOffscreen(frame: frame, dt: dt, width: width, height: height))
        }
        let quiet = try image(frame(low: 0.3, high: 0)), bright = try image(frame(low: 0.3, high: 0.9))
        XCTAssertGreaterThan(difference(quiet, bright, x: 0.70...0.95), 3 * difference(quiet, bright, x: 0.05...0.30))
    }

    func testEffectLevelAndPaletteChangeTheImage() throws {
        func image(_ settings: SceneSettings) throws -> SceneImage {
            let renderer = try makeRenderer(settings)
            let audio = DemoAudio(seed: 4)
            while audio.seconds < 2.15 { renderer.advance(frame: audio.next(dt: dt), dt: dt) }
            return try XCTUnwrap(renderer.renderOffscreen(frame: audio.next(dt: dt), dt: dt, width: width, height: height))
        }
        let calm = try image(SceneSettings(palette: .glacier, effects: .calm))
        XCTAssertGreaterThan(difference(calm, try image(SceneSettings(palette: .glacier, effects: .vivid)), x: 0...1), 0.5)
        XCTAssertGreaterThan(difference(calm, try image(SceneSettings(palette: .ember, effects: .calm)), x: 0...1), 1)
    }

    func testRecoversFromMalformedFramesAndBandCountChanges() throws {
        let renderer = try makeRenderer()
        var features = AudioFeatures()
        features.activity = .nan
        features.bass = .infinity
        features.time = .infinity
        features.kick = .infinity
        features.snap = .nan
        let broken = SpectrumFrame(values: [Float](repeating: .nan, count: 64), peaks: [], bass: .nan, features: features)
        for step in [dt, .nan, -1, 9] { renderer.advance(frame: broken, dt: step) }
        for bands in [128, 0, 1, 7, 64] {
            for _ in 0..<20 { renderer.advance(frame: frame(low: 0.8, high: 0.6, bands: bands), dt: dt) }
            let image = try XCTUnwrap(renderer.renderOffscreen(frame: frame(low: 0.8, high: 0.6, bands: bands), dt: dt, width: width, height: height))
            XCTAssertGreaterThan(image.visibleRatio, 0.05, "\(bands) 個頻段")
        }
        for _ in 0..<240 { renderer.advance(frame: .silent(bandCount: 64), dt: dt) }
        XCTAssertTrue(renderer.isAtRest)
    }
}
