import PulseFloatCore
import PulseFloatScene
import XCTest

/// 醞釀到最滿時按下暫停（沒有爆點接手）：張力鬆開的動畫也要在三秒內停下來。
@MainActor
final class TensionRestTests: XCTestCase {
    func testThemesComeToRestWhenTheMusicStopsDuringFullTension() throws {
        let dt = 1.0 / 60, themes: [ThemeID] = [.city, .prism, .tunnel, .orbit, .constellation, .mobius, .blackHole, .particleSphere, .terrain, .cymatics, .cover]
        for theme in themes {
            let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置"), audio = DemoAudio(seed: 7)
            renderer.setTheme(theme, settings: SceneSettings())
            for _ in 0..<180 {
                var frame = audio.next(dt: dt)
                (frame.features.drop, frame.features.tension) = (0, 1)
                renderer.advance(frame: frame, dt: dt)
            }
            for _ in 0..<180 { renderer.advance(frame: .silent(bandCount: 64), dt: dt) }
            XCTAssertTrue(renderer.isAtRest, "\(theme)")
        }
    }
}
