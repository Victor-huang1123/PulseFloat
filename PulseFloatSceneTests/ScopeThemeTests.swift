import Foundation
import PulseFloatCore
import PulseFloatScene
import XCTest

/// 示波器：大鼓在那一幀就讓光束過曝；持續的音靠觸發站住不動；爆點演到一半靜音也會在 3 秒內回到和剛打開時相同的靜止畫面。
@MainActor
final class ScopeThemeTests: XCTestCase {
    private let width = 520, height = 200
    private let dt = 1.0 / 60

    private func makeRenderer() throws -> SceneRenderer {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.setTheme(.scope, settings: SceneSettings(palette: .glacier, quality: .high))
        return renderer
    }

    private func draw(_ renderer: SceneRenderer, _ frame: SpectrumFrame) throws -> SceneImage {
        try XCTUnwrap(renderer.renderOffscreen(frame: frame, dt: dt, width: width, height: height))
    }

    /// 第 index 幀聽到的正弦波（48 kHz，每幀前進 800 個樣本）。
    private func tone(_ index: Int, hertz: Double = 131, kick: Float = 0, drop: Float = 0) -> SpectrumFrame {
        var features = AudioFeatures()
        features.activity = 1
        features.time = Double(index) * dt
        features.level = 0.4
        features.kick = max(kick, drop)
        features.drop = drop
        var wave = [SIMD2<Float>](repeating: .zero, count: SpectrumFrame.waveLength)
        var i = 0
        while i < wave.count {
            wave[i] = SIMD2(repeating: Float(0.4 * sin(2 * .pi * hertz * Double(index * 800 + i) / 48_000)))
            i += 1
        }
        let values = [Float](repeating: 0.3, count: 64)
        return SpectrumFrame(values: values, peaks: values, bass: 0.3, features: features, wave: wave)
    }

    private func difference(_ a: SceneImage, _ b: SceneImage) -> Double {
        var total = 0.0
        for (x, y) in zip(a.pixels, b.pixels) { total += abs(Double(x) - Double(y)) }
        return total / Double(max(1, a.pixels.count))
    }

    private func brightness(_ image: SceneImage) -> Double {
        image.pixels.reduce(0) { $0 + Double($1) } / Double(max(1, image.pixels.count))
    }

    func testKickOverdrivesTheBeamOnItsOwnFrameAndScalesWithStrength() throws {
        var levels: [Double] = []
        for kick: Float in [0, 0.35, 1] {
            let renderer = try makeRenderer()
            var i = 0
            while i < 30 {
                _ = try draw(renderer, tone(i))
                i += 1
            }
            levels.append(brightness(try draw(renderer, tone(30, kick: kick))))
        }
        XCTAssertGreaterThan(levels[2] - levels[0], 1, "打下的那一幀光束就要過曝")
        XCTAssertGreaterThan(levels[2] - levels[0], 2 * (levels[1] - levels[0]), "輕的一下反應要小得多")
    }

    func testHeldToneStandsStill() throws {
        let renderer = try makeRenderer()
        var i = 0
        while i < 90 {
            _ = try draw(renderer, tone(i))
            i += 1
        }
        let a = try draw(renderer, tone(90)), b = try draw(renderer, tone(91))
        let blank = try draw(try makeRenderer(), .silent(bandCount: 64))
        // 每幀的相位都不同；沒有對準觸發點時差異和整條波形一樣大。
        XCTAssertLessThan(difference(a, b), 0.12 * difference(a, blank), "持續的音應該站住不動")
    }

    func testDropInterruptedBySilenceReturnsToTheOpeningPicture() throws {
        let renderer = try makeRenderer(), silence = SpectrumFrame.silent(bandCount: 64)
        var i = 0
        while i < 60 {
            _ = try draw(renderer, tone(i, drop: i == 30 ? 1 : 0))
            i += 1
        }
        i = 0
        while i < 180 {
            _ = try draw(renderer, silence)
            i += 1
        }
        XCTAssertTrue(renderer.isAtRest, "靜音 3 秒後要靜止")
        let after = try draw(renderer, silence), opened = try draw(try makeRenderer(), silence)
        XCTAssertTrue(after.pixels == opened.pixels, "靜止的畫面要和靜音時打開相同")
    }
}
