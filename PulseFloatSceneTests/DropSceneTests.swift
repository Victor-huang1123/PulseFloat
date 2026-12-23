import PulseFloatCore
import PulseFloatScene
import XCTest

/// 爆點的共同規則（自己有大場面的主題與共用的 `MomentPass` 都一樣）：當下就看得到、張力看得到、
/// 演到一半靜音也停得下來、「減少動態效果」時完全不演。
@MainActor
final class DropSceneTests: XCTestCase {
    private let dt = 1.0 / 60, width = 402, height = 155

    private func renderer(_ theme: ThemeID, reduced: Bool = false) throws -> SceneRenderer {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.prefersReducedMotion = reduced
        renderer.setTheme(theme, settings: SceneSettings())
        return renderer
    }

    /// 同一段音樂：第 `at` 幀是大鼓；drop 為 true 時同一幀也是爆點，之前 2 秒累積張力。
    private func frames(count: Int, at: Int, drop: Bool) -> [SpectrumFrame] {
        let audio = DemoAudio(seed: 7)
        return (0..<count).map { index in
            var frame = audio.next(dt: dt)
            (frame.features.drop, frame.features.tension) = (0, 0)
            if index == at { frame.features.kick = 1 }
            guard drop else { return frame }
            if index == at { frame.features.drop = 1 }
            if index < at { frame.features.tension = Float(max(0, 120 - (at - index))) / 120 }
            return frame
        }
    }

    private func difference(_ a: SceneImage, _ b: SceneImage) -> Double {
        var sum = 0, i = 0
        while i < a.pixels.count { sum += abs(Int(a.pixels[i]) - Int(b.pixels[i])); i += 1 }
        return Double(sum) / Double(a.pixels.count)
    }

    private func image(_ renderer: SceneRenderer, _ frame: SpectrumFrame) throws -> SceneImage {
        try XCTUnwrap(renderer.renderOffscreen(frame: frame, dt: dt, width: width, height: height))
    }

    func testEveryThemeAnswersADropAndComesToRestWhenInterrupted() throws {
        let at = 130, with = frames(count: at + 25, at: at, drop: true), without = frames(count: at + 25, at: at, drop: false)
        let silent = SpectrumFrame.silent(bandCount: 64)
        for theme in ThemeID.selectable {
            let big = try renderer(theme), plain = try renderer(theme)
            var largest = 0.0, tense = 0.0
            for index in with.indices {
                // 模擬類的主題每幀都要真的畫；其餘時間隔幾幀畫一次就好。
                if index >= at - 1 || index % 4 == 0 {
                    let (a, b) = (try image(big, with[index]), try image(plain, without[index]))
                    if index == at - 1 { tense = difference(a, b) }
                    if index >= at { largest = max(largest, difference(a, b)) }
                } else {
                    big.advance(frame: with[index], dt: dt)
                    plain.advance(frame: without[index], dt: dt)
                }
            }
            XCTAssertGreaterThan(largest, 2, "\(theme)：爆點 0.4 秒內要明顯不同於一般的大鼓")
            if big.theme?.ownsDrop ?? big.gpuTheme?.ownsDrop ?? false {
                XCTAssertGreaterThan(tense, 0.5, "\(theme)：爆點之前看得到張力")
            }
            // 大場面演到一半就靜音。
            var t = 0.0
            while t < 3.2 { big.advance(frame: silent, dt: dt); t += dt }
            XCTAssertTrue(big.isAtRest, "\(theme)：靜音 3 秒後要停下來")
            let (first, second) = (try image(big, silent), try image(big, silent))
            XCTAssertTrue(first.pixels == second.pixels, "\(theme)：停下來之後逐像素相同")
            XCTAssertGreaterThan(first.visibleRatio, 0.005, "\(theme)：靜止時仍有畫面")
        }
        XCTAssertNil(GPUContext.shared?.lastError)
    }

    func testReducedMotionLeavesOutTheBigScene() throws {
        let at = 130, with = frames(count: at + 12, at: at, drop: true), without = frames(count: at + 12, at: at, drop: false)
        for theme in [ThemeID.neon, .city, .storm] {
            let quiet = try renderer(theme, reduced: true), plain = try renderer(theme)
            for index in with.indices {
                let (a, b) = (try image(quiet, with[index]), try image(plain, without[index]))
                if index >= at - 1 { XCTAssertTrue(a.pixels == b.pixels, "\(theme) 第 \(index - at) 幀") }
            }
        }
    }
}
