import PulseFloatCore
import PulseFloatScene
import XCTest

/// 深海水母：大鼓在同一幀就看得見、爆點中途靜音也會準時收斂到同一張靜止畫面、左右的水母各自跟著低頻與高頻。
@MainActor
final class JellyfishThemeTests: XCTestCase {
    private let width = 804, height = 310
    private let dt = 1.0 / 60

    private func makeRenderer(effects: EffectLevel = .standard) throws -> SceneRenderer {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.setTheme(.jellyfish, settings: SceneSettings(palette: .glacier, quality: .high, effects: effects))
        return renderer
    }

    private func draw(_ renderer: SceneRenderer, _ frame: SpectrumFrame, dt: Double? = nil) throws -> SceneImage {
        try XCTUnwrap(renderer.renderOffscreen(frame: frame, dt: dt ?? self.dt, width: width, height: height))
    }

    private func music(_ index: Int, kick: Float = 0, drop: Float = 0, tension: Float = 0, value: (Int) -> Float = { _ in 0.4 }) -> SpectrumFrame {
        var features = AudioFeatures()
        features.activity = 1
        features.time = Double(index) * dt
        features.bass = 0.5
        features.level = 0.5
        features.kick = kick
        features.drop = drop
        features.tension = tension
        let values = (0..<64).map(value)
        return SpectrumFrame(values: values, peaks: values, bass: 0.5, features: features)
    }

    /// 兩張圖在一段寬度（0...1）裡的平均差異；signed 時正值表示 b 較亮。
    private func difference(_ a: SceneImage, _ b: SceneImage, x: ClosedRange<Double> = 0...1, signed: Bool = false) -> Double {
        var total = 0.0, count = 0.0, row = 0
        let first = Int(x.lowerBound * Double(a.width)), last = Int(x.upperBound * Double(a.width))
        while row < a.height {
            var i = (row * a.width + first) * 4
            let end = (row * a.width + last) * 4
            while i < end {
                let change = Double(b.pixels[i]) - Double(a.pixels[i])
                total += signed ? change : abs(change)
                count += 1
                i += 1
            }
            row += 1
        }
        return count > 0 ? total / count : 0
    }

    func testKickIsVisibleOnTheHitFrameAndScalesWithStrength() throws {
        let plain = try makeRenderer(), hard = try makeRenderer(), weak = try makeRenderer()
        var index = 0
        while index < 60 {
            for renderer in [plain, hard, weak] { renderer.advance(frame: music(index), dt: dt) }
            index += 1
        }
        let base = try draw(plain, music(index))
        let strong = difference(base, try draw(hard, music(index, kick: 1)), x: 0.5...0.78)
        let soft = difference(base, try draw(weak, music(index, kick: 0.3)), x: 0.5...0.78)
        XCTAssertGreaterThan(strong, 6, "大鼓的那一幀傘蓋就要收縮、發光")
        XCTAssertGreaterThan(soft, 0.4, "輕的一下也要看得見")
        XCTAssertGreaterThan(strong, soft * 2.5, "反應要跟著強度")
    }

    func testDropInterruptedBySilenceSettlesOnTheOpeningPicture() throws {
        let silent = SpectrumFrame.silent(bandCount: 64)
        let fresh = try makeRenderer(), renderer = try makeRenderer()
        let expected = try draw(fresh, silent)
        XCTAssertTrue(fresh.isAtRest, "剛打開就是完整的靜止畫面")
        var index = 0
        while index < 90 { renderer.advance(frame: music(index, tension: Float(index) / 90), dt: dt); index += 1 }
        renderer.advance(frame: music(index, kick: 1, drop: 1), dt: dt)
        index = 0
        while index < 24 { renderer.advance(frame: music(92 + index), dt: dt); index += 1 }
        XCTAssertGreaterThan(difference(expected, try draw(renderer, music(117))), 10, "爆點時整個畫面都亮起來")
        index = 0
        while index < 60 { renderer.advance(frame: silent, dt: 0.05); index += 1 }
        XCTAssertTrue(renderer.isAtRest, "3 秒內要靜止")
        XCTAssertTrue(try draw(renderer, silent).pixels == expected.pixels, "和剛打開時是同一張圖")
    }

    func testLowBandsLightTheLeftAnimalsAndHighBandsTheRight() throws {
        let low = try makeRenderer(), high = try makeRenderer()
        var index = 0
        while index < 40 {
            low.advance(frame: music(index, value: { $0 < 18 ? 0.95 : 0 }), dt: dt)
            high.advance(frame: music(index, value: { $0 > 46 ? 0.95 : 0 }), dt: dt)
            index += 1
        }
        let a = try draw(low, music(index, value: { $0 < 18 ? 0.95 : 0 }))
        let b = try draw(high, music(index, value: { $0 > 46 ? 0.95 : 0 }))
        XCTAssertLessThan(difference(a, b, x: 0.02...0.36, signed: true), -0.8, "低頻點亮左邊")
        XCTAssertGreaterThan(difference(a, b, x: 0.78...0.98, signed: true), 0.4, "高頻點亮右邊")
    }
}
