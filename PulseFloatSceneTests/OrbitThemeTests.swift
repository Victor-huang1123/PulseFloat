import PulseFloatCore
import PulseFloatScene
import XCTest

/// 「軌道」的行為：頻段的高低落在正確的位置、大鼓的光沿地平線往外跑、設定會改變畫面、異常輸入後能復原。
@MainActor
final class OrbitThemeTests: XCTestCase {
    private let width = 520, height = 200, dt = 1.0 / 60

    private func makeRenderer(_ settings: SceneSettings = SceneSettings(palette: .glacier)) throws -> SceneRenderer {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.setTheme(.orbit, settings: settings)
        return renderer
    }

    private func frame(low: Float, high: Float, bands: Int = 64) -> SpectrumFrame {
        var features = AudioFeatures()
        features.activity = 1
        features.level = 0.6
        features.bass = low
        features.treble = high
        features.energy = (low + high) / 2
        let values = (0..<bands).map { $0 < bands / 2 ? low : high }
        return SpectrumFrame(values: values, peaks: values, bass: low, features: features)
    }

    /// 矩形範圍（0...1）內 RGB 的平均值。
    private func light(_ image: SceneImage, x: ClosedRange<Double>, y: ClosedRange<Double>) -> Double {
        var sum = 0.0, count = 0.0
        for row in Int(y.lowerBound * Double(image.height))..<Int(y.upperBound * Double(image.height)) {
            for column in Int(x.lowerBound * Double(image.width))..<Int(x.upperBound * Double(image.width)) {
                let i = (row * image.width + column) * 4
                sum += Double(image.pixels[i]) + Double(image.pixels[i + 1]) + Double(image.pixels[i + 2])
                count += 3
            }
        }
        return count > 0 ? sum / count : 0
    }

    private func render(_ renderer: SceneRenderer, _ frame: SpectrumFrame, frames: Int) throws -> SceneImage {
        for _ in 1..<max(2, frames) { renderer.advance(frame: frame, dt: dt) }
        return try XCTUnwrap(renderer.renderOffscreen(frame: frame, dt: dt, width: width, height: height))
    }

    func testLowBandsRiseOnTheLeftAndHighBandsOnTheRight() throws {
        let left = 0.16...0.34, right = 0.60...0.80, sky = 0.22...0.45
        let low = try render(makeRenderer(), frame(low: 0.9, high: 0), frames: 40)
        let high = try render(makeRenderer(), frame(low: 0, high: 0.9), frames: 40)
        XCTAssertGreaterThan(light(low, x: left, y: sky), light(high, x: left, y: sky) + 12)
        XCTAssertGreaterThan(light(high, x: right, y: sky), light(low, x: right, y: sky) + 12)
    }

    func testBeamsStandAtTwentyFramesPerSecond() throws {
        let music = frame(low: 0.9, high: 0.9), sky = 0.22...0.45
        let smooth = try render(makeRenderer(), music, frames: 60)
        let slow = try makeRenderer()
        for _ in 0..<20 { slow.advance(frame: music, dt: 0.05) }
        let image = try XCTUnwrap(slow.renderOffscreen(frame: music, dt: 0.05, width: width, height: height))
        XCTAssertEqual(light(image, x: 0.2...0.8, y: sky), light(smooth, x: 0.2...0.8, y: sky), accuracy: 8)
    }

    func testKickLightRunsAlongTheHorizonFromTheSunrise() throws {
        // 同一段音樂，差別只在第 60 幀有沒有一記大鼓；比較大鼓後兩個時間點的差異落在哪裡。
        func difference(after frames: Int, x: ClosedRange<Double>) throws -> Double {
            let steady = frame(low: 0.30, high: 0.05)
            var hit = frame(low: 0.62, high: 0.05)
            hit.features.kick = 1
            func image(_ kick: Bool) throws -> SceneImage {
                let renderer = try makeRenderer()
                for _ in 0..<60 { renderer.advance(frame: steady, dt: dt) }
                if kick { renderer.advance(frame: hit, dt: dt) } else { renderer.advance(frame: steady, dt: dt) }
                return try render(renderer, steady, frames: frames)
            }
            return try light(image(true), x: x, y: 0.60...0.80) - light(image(false), x: x, y: 0.60...0.80)
        }
        let nearSun = 0.70...0.80, farLeft = 0.12...0.24
        let earlyNear = try difference(after: 4, x: nearSun)
        XCTAssertGreaterThan(earlyNear, 4, "大鼓一來，日出點附近就要變亮")
        XCTAssertGreaterThan(earlyNear, try difference(after: 4, x: farLeft), "光還沒跑到最左邊")
    }

    func testEffectLevelAndPaletteChangeTheImage() throws {
        func image(_ settings: SceneSettings) throws -> SceneImage {
            let renderer = try makeRenderer(settings)
            let audio = DemoAudio(seed: 4)
            while audio.seconds < 2.1 { renderer.advance(frame: audio.next(dt: dt), dt: dt) }
            return try XCTUnwrap(renderer.renderOffscreen(frame: audio.next(dt: dt), dt: dt, width: width, height: height))
        }
        let calm = try image(SceneSettings(palette: .glacier, effects: .calm))
        let vivid = try image(SceneSettings(palette: .glacier, effects: .vivid))
        let ember = try image(SceneSettings(palette: .ember, effects: .calm))
        XCTAssertFalse(calm.pixels == vivid.pixels)
        XCTAssertFalse(calm.pixels == ember.pixels)
        XCTAssertGreaterThan(light(vivid, x: 0...1, y: 0...1), light(calm, x: 0...1, y: 0...1))
    }

    func testDropFillsTheWindowAndLandsOnTheOrdinaryPicture() throws {
        let at = 150, audio = DemoAudio(seed: 7)
        let big = try makeRenderer(), plain = try makeRenderer()
        func difference(_ frame: SpectrumFrame, _ dropped: SpectrumFrame, x: ClosedRange<Double>) throws -> Double {
            let a = try XCTUnwrap(big.renderOffscreen(frame: dropped, dt: dt, width: width, height: height))
            let b = try XCTUnwrap(plain.renderOffscreen(frame: frame, dt: dt, width: width, height: height))
            return abs(light(a, x: x, y: 0...0.7) - light(b, x: x, y: 0...0.7))
        }
        for index in 0..<(at + 160) {
            var frame = audio.next(dt: dt)
            (frame.features.drop, frame.features.tension) = (0, 0)
            if index == at { frame.features.kick = 1 }
            var dropped = frame
            dropped.features.tension = index < at ? Float(index) / Float(at) : 0
            if index == at { dropped.features.drop = 1 }
            switch index {
            case at + 30: XCTAssertGreaterThan(try difference(frame, dropped, x: 0.6...0.9), 12, "太陽炸開")
            case at + 152: XCTAssertLessThan(try difference(frame, dropped, x: 0...1), 0.5, "2.5 秒後回到平常的畫面")
            default:
                big.advance(frame: dropped, dt: dt)
                plain.advance(frame: frame, dt: dt)
            }
        }
    }

    func testRecoversFromMalformedFrames() throws {
        let renderer = try makeRenderer()
        var features = AudioFeatures()
        features.activity = .nan
        features.bass = .infinity
        features.time = .nan
        features.kick = .infinity
        features.snap = .nan
        features.onsetEnvelope = .nan
        let broken = SpectrumFrame(values: [Float](repeating: .nan, count: 64), peaks: [Float](repeating: .infinity, count: 64), bass: .nan, features: features)
        for step in [dt, .nan, -1, 9] { renderer.advance(frame: broken, dt: step) }
        let after = try render(renderer, frame(low: 0.9, high: 0.4), frames: 90)
        XCTAssertGreaterThan(light(after, x: 0.16...0.34, y: 0.22...0.45), 20, "壞資料之後光束要照常升起")
        // 行星本體有實際的 alpha，淺色桌布上才看得到。
        let center = (Int(Double(height) * 0.80) * width + width / 2) * 4
        XCTAssertGreaterThan(after.pixels[center + 3], 200)
    }
}
