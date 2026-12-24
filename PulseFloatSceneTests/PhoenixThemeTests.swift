import PulseFloatCore
@testable import PulseFloatScene
import XCTest

/// 鳳凰：大鼓當下翅膀就往下拍、幅度跟著強度；重生的大場面平順落地；停下來之後和一開始就安靜時是同一隻鳥。
@MainActor
final class PhoenixThemeTests: XCTestCase {
    private let width = 804, height = 310
    private let dt = 1.0 / 60
    private let silent = SpectrumFrame.silent(bandCount: 64)

    private func makeRenderer(_ quality: RenderQuality = .high) throws -> SceneRenderer {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.setTheme(.phoenix, settings: SceneSettings(palette: .glacier, quality: quality, effects: .standard))
        return renderer
    }

    private func draw(_ renderer: SceneRenderer, _ frame: SpectrumFrame) throws -> SceneImage {
        try XCTUnwrap(renderer.renderOffscreen(frame: frame, dt: dt, width: width, height: height))
    }

    private func music(_ index: Int, kick: Float = 0, drop: Float = 0, tension: Float = 0, value: Float = 0.2) -> SpectrumFrame {
        var features = AudioFeatures()
        features.activity = 1
        features.time = Double(index) * dt
        features.level = 0.3
        features.kick = kick
        features.drop = drop
        features.tension = tension
        let values = [Float](repeating: value, count: 64)
        return SpectrumFrame(values: values, peaks: values, bass: 0.2, features: features)
    }

    /// 左翼外側的重心高度（px，越大越低）。
    private func wingHeight(_ image: SceneImage) -> Double {
        var sum = 0.0, weight = 0.0, y = 0
        while y < height * 2 / 3 {
            var x = width / 20
            while x < width / 4 {
                let alpha = Double(image.pixels[(y * width + x) * 4 + 3])
                sum += alpha * Double(y)
                weight += alpha
                x += 1
            }
            y += 1
        }
        return weight > 0 ? sum / weight : 0
    }

    /// 平均每個色版的差別；border 只看視窗邊緣 40 px 以內。
    private func difference(_ a: SceneImage, _ b: SceneImage, border: Bool = false) -> Double {
        var sum = 0, count = 0, y = 0
        while y < height {
            var x = 0
            while x < width {
                if border, y >= 40, y < height - 40, x == 40 { x = width - 40 }
                let i = (y * width + x) * 4
                sum += abs(Int(a.pixels[i]) - Int(b.pixels[i])) + abs(Int(a.pixels[i + 1]) - Int(b.pixels[i + 1]))
                    + abs(Int(a.pixels[i + 2]) - Int(b.pixels[i + 2])) + abs(Int(a.pixels[i + 3]) - Int(b.pixels[i + 3]))
                count += 4
                x += 1
            }
            y += 1
        }
        return Double(sum) / Double(count)
    }

    func testKickBeatsTheWingsDownInProportionToItsStrength() throws {
        let plain = try makeRenderer(), strong = try makeRenderer(), weak = try makeRenderer()
        var index = 0
        while index < 120 {
            for renderer in [plain, strong, weak] { renderer.advance(frame: music(index), dt: dt) }
            index += 1
        }
        let base = try draw(plain, music(index)), hit = try draw(strong, music(index, kick: 1))
        _ = try draw(weak, music(index, kick: 0.35))
        XCTAssertGreaterThan(wingHeight(hit) - wingHeight(base), 1.5, "打下的那一幀翅膀就要往下")
        var full = 0.0, small = 0.0, frame = 0
        while frame < 12 {
            index += 1
            let rest = wingHeight(try draw(plain, music(index)))
            full = max(full, wingHeight(try draw(strong, music(index))) - rest)
            small = max(small, wingHeight(try draw(weak, music(index))) - rest)
            frame += 1
        }
        XCTAssertGreaterThan(full, 12, "重的一下是整副翅膀的動作")
        XCTAssertGreaterThan(small, 1, "輕的一下也看得見")
        XCTAssertGreaterThan(full, small * 2.5, "幅度要跟著強度")
    }

    func testRebirthLandsWithoutAPop() throws {
        let renderer = try makeRenderer()
        var index = 0
        while index < 120 { renderer.advance(frame: music(index, tension: Float(index) / 120), dt: dt); index += 1 }
        renderer.advance(frame: music(index, kick: 1, drop: 1), dt: dt)
        // 2.4 秒的前後各幾幀：相鄰兩幀的差別不能突然變大。
        var steps: [Double] = [], edges: [Double] = [], previous: SceneImage?, frame = 1
        while frame < 156 {
            index += 1
            if frame < 134 { renderer.advance(frame: music(index), dt: dt) } else {
                let image = try draw(renderer, music(index))
                if let previous {
                    steps.append(difference(image, previous))
                    edges.append(difference(image, previous, border: true))
                }
                previous = image
            }
            frame += 1
        }
        let typical = steps.sorted()[steps.count / 2], largest = try XCTUnwrap(steps.max())
        XCTAssertLessThan(largest, typical * 1.8 + 0.3, "落地的那一幀不能跳")
        let edge = edges.sorted()[edges.count / 2], brightest = try XCTUnwrap(edges.max())
        XCTAssertLessThan(brightest, edge * 1.4 + 0.3, "視窗邊緣的淡出要平順地回到平常的寬度")
    }

    func testFlamesFlowOnWhenTheirClockWraps() throws {
        let renderer = try makeRenderer(.low)
        var index = 0
        // 一路快轉到相位繞回 0 之前，再用很小的步伐走過去：平常的變化很小，跳一下就看得出來。
        let wrap = Int(PhoenixMotion.flowPeriod / 0.05) - 1
        while index < wrap { renderer.advance(frame: music(120, value: 1), dt: 0.05); index += 1 }
        var steps: [Double] = [], previous: SceneImage?
        while index < wrap + 30 {
            let image = try XCTUnwrap(renderer.renderOffscreen(frame: music(120, value: 1), dt: 1.0 / 240, width: width, height: height))
            if let previous { steps.append(difference(image, previous)) }
            previous = image
            index += 1
        }
        XCTAssertLessThan(try XCTUnwrap(steps.max()), steps.sorted()[steps.count / 2] * 1.5, "火焰不能在一幀裡全部換掉")
    }

    func testRestsOnTheSamePictureAfterAnInterruptedRebirthAsWhenOpenedInSilence() throws {
        let played = try makeRenderer(), fresh = try makeRenderer()
        var index = 0
        while index < 90 { played.advance(frame: music(index, tension: Float(index) / 90), dt: dt); index += 1 }
        played.advance(frame: music(index, kick: 1, drop: 1), dt: dt)
        var frame = 0
        while frame < 30 { index += 1; played.advance(frame: music(index), dt: dt); frame += 1 }
        frame = 0
        while frame < 180 { played.advance(frame: silent, dt: dt); fresh.advance(frame: silent, dt: dt); frame += 1 }
        XCTAssertTrue(played.isAtRest, "演到一半靜音，3 秒內要停下來")
        let (a, b) = (try draw(played, silent), try draw(fresh, silent))
        XCTAssertTrue(a.pixels == b.pixels, "兩種靜止要逐像素相同")
        XCTAssertGreaterThan(a.visibleRatio, 0.15, "靜止時仍是一隻完整的鳥")
    }
}
