import PulseFloatCore
@testable import PulseFloatScene
import XCTest

/// 天燈：頻段讓左右的燈升起、爆點的那一幀整個山谷就亮起來、演到一半靜音也回到同一排安靜的燈。
@MainActor
final class LanternThemeTests: XCTestCase {
    private let width = 804, height = 310
    private let dt = 1.0 / 60
    private let silent = SpectrumFrame.silent(bandCount: 64)

    private func makeRenderer() throws -> SceneRenderer {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.setTheme(.lantern, settings: SceneSettings(palette: .glacier, quality: .high, effects: .standard))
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

    /// 畫面裡一塊矩形（0...1）的平均亮度。
    private func brightness(_ image: SceneImage, x: ClosedRange<Double>, y: ClosedRange<Double>) -> Double {
        var total = 0.0, count = 0.0, row = Int(y.lowerBound * Double(height))
        while row < Int(y.upperBound * Double(height)) {
            var column = Int(x.lowerBound * Double(width))
            while column < Int(x.upperBound * Double(width)) {
                let i = (row * width + column) * 4
                total += Double(image.pixels[i]) + Double(image.pixels[i + 1]) + Double(image.pixels[i + 2])
                count += 3
                column += 1
            }
            row += 1
        }
        return total / count
    }

    func testBandsLiftTheLanternsFromLeftToRight() throws {
        func picture(_ lit: Range<Int>) throws -> SceneImage {
            let renderer = try makeRenderer(), values = (0..<64).map { lit.contains($0) ? Float(1) : 0 }
            var image = try draw(renderer, music(0, values: values)), index = 1
            while index < 60 { image = try draw(renderer, music(index, values: values)); index += 1 }
            return image
        }
        let low = try picture(0..<20), high = try picture(44..<64)
        let left = 0.08...0.28, right = 0.72...0.92, sky = 0.20...0.36
        XCTAssertGreaterThan(brightness(low, x: left, y: sky), brightness(high, x: left, y: sky) + 25)
        XCTAssertGreaterThan(brightness(high, x: right, y: sky), brightness(low, x: right, y: sky) + 25)
    }

    func testDropLightsTheWholeValleyOnTheHitFrame() throws {
        let renderer = try makeRenderer()
        var image = try draw(renderer, music(0)), index = 1
        while index < 120 {
            image = try draw(renderer, music(index, tension: min(1, Float(index) / 90)))
            index += 1
        }
        let floor = 0.60...0.80, whole = 0.08...0.92
        let dark = brightness(image, x: whole, y: floor)
        XCTAssertLessThan(dark, 45, "爆點之前幾乎全暗")
        image = try draw(renderer, music(index, kick: 1, drop: 1))
        XCTAssertGreaterThan(brightness(image, x: whole, y: floor), dark + 70, "同一幀所有的火都要點著")
    }

    func testInterruptedDropReturnsToTheQuietRow() throws {
        for step in [dt, 0.05] {
            let renderer = try makeRenderer(), untouched = try makeRenderer()
            let calm = try draw(untouched, silent)
            var index = 0
            while index < 60 {
                _ = try draw(renderer, music(index, tension: Float(index) / 60), dt: step)
                index += 1
            }
            _ = try draw(renderer, music(index, kick: 1, drop: 1), dt: step)
            var image = calm, elapsed = 0.0
            while elapsed < 3.0 {
                image = try draw(renderer, silent, dt: step)
                elapsed += step
            }
            XCTAssertTrue(renderer.isAtRest, "dt \(step)：3 秒內要停下來")
            XCTAssertTrue(image.pixels == calm.pixels, "dt \(step)：回到同一排安靜的燈")
        }
    }

    /// 爆點快結束時的重拍不放手：那時脫手的燈看不見，會在短片結束的那一幀憑空冒出來。
    func testKickNearTheEndOfTheDropReleasesNoHiddenLantern() {
        var beat = BeatField(), row = LanternRow(), flying = 0
        for index in 0..<240 {
            let age = Double(index - 60) * dt
            let kick: Float = index == 60 || abs(age - 2.1) < dt / 2 || abs(age - 2.8) < dt / 2 ? 1 : 0
            let frame = music(index, kick: kick, drop: index == 60 ? 1 : 0)
            beat.update(frame: frame, dt: dt)
            row.update(beat: beat, values: frame.values, amount: 1, aspect: 2.6)
            row.arrange(beat: beat, aspect: 2.6, lift: 0, vanish: 0.34, thumbnail: false)
            let visible = row.lights.prefix(8).filter { $0.air.x > 0 }.count
            if age > 0.7, age < 2.7 { XCTAssertEqual(visible, 0, "\(age) 秒") }
            flying = visible
        }
        XCTAssertEqual(flying, 1, "短片之後的重拍照常放一盞")
    }
}
