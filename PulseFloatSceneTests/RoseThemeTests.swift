import PulseFloatCore
import PulseFloatScene
import XCTest

/// 彩繪花窗：大鼓的光由中心往外跑、爆點的碎片一定全部飛回原位、音樂停止後落回同一片月光。
@MainActor
final class RoseThemeTests: XCTestCase {
    private let width = 804, height = 310
    private let dt = 1.0 / 60
    private let silent = SpectrumFrame.silent(bandCount: 64)

    private func makeRenderer(_ quality: RenderQuality = .high) throws -> SceneRenderer {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.setTheme(.rose, settings: SceneSettings(palette: .glacier, quality: quality, effects: .standard))
        return renderer
    }

    private func draw(_ renderer: SceneRenderer, _ frame: SpectrumFrame, dt: Double? = nil) throws -> SceneImage {
        try XCTUnwrap(renderer.renderOffscreen(frame: frame, dt: dt ?? self.dt, width: width, height: height))
    }

    private func music(_ index: Int, kick: Float = 0, drop: Float = 0, tension: Float = 0) -> SpectrumFrame {
        var features = AudioFeatures()
        features.activity = 1
        features.time = Double(index) * dt
        features.level = 0.4
        features.kick = kick
        features.drop = drop
        features.tension = tension
        let values = [Float](repeating: 0.25, count: 64)
        return SpectrumFrame(values: values, peaks: values, bass: 0.25, features: features)
    }

    /// 玫瑰窗上一圈（半徑以玫瑰半徑為 1）的平均亮度。
    private func ring(_ image: SceneImage, _ range: ClosedRange<Double>) -> Double {
        let radius = 0.425 * Double(height), cx = Double(width) / 2, cy = Double(height) * 0.47
        var total = 0.0, count = 0.0, y = 0
        while y < height {
            var x = Int(cx - radius)
            while x < Int(cx + radius) {
                let dx = Double(x) + 0.5 - cx, dy = Double(y) + 0.5 - cy
                if range.contains((dx * dx + dy * dy).squareRoot() / radius) {
                    let i = (y * width + x) * 4
                    total += Double(image.pixels[i]) + Double(image.pixels[i + 1]) + Double(image.pixels[i + 2])
                    count += 3
                }
                x += 1
            }
            y += 1
        }
        return count > 0 ? total / count : 0
    }

    func testKickLightStartsInTheCentreOnTheHitFrameAndRunsOutwards() throws {
        let plain = try makeRenderer(), strong = try makeRenderer(), weak = try makeRenderer()
        var index = 0
        while index < 40 {
            _ = try draw(plain, music(index)); _ = try draw(strong, music(index)); _ = try draw(weak, music(index))
            index += 1
        }
        let centre = 0.0...0.30, rim = 0.76...0.94
        let base = try draw(plain, music(index)), hit = try draw(strong, music(index, kick: 1)), soft = try draw(weak, music(index, kick: 0.35))
        let full = ring(hit, centre) - ring(base, centre), small = ring(soft, centre) - ring(base, centre)
        XCTAssertGreaterThan(full, 20, "打下的那一幀中心就要亮")
        XCTAssertGreaterThan(small, 1, "輕的一下也看得見")
        XCTAssertGreaterThan(full, small * 1.8, "亮度要跟著強度")
        XCTAssertLessThan(ring(hit, rim) - ring(base, rim), full * 0.5, "外緣這時還沒輪到")
        var later = hit, calm = base, frames = 0
        while frames < 15 {
            index += 1
            frames += 1
            later = try draw(strong, music(index))
            calm = try draw(plain, music(index))
        }
        XCTAssertGreaterThan(ring(later, rim) - ring(calm, rim), 15, "0.25 秒後光走到外緣")
        XCTAssertGreaterThan(ring(later, rim) - ring(calm, rim), ring(later, centre) - ring(calm, centre), "這時外緣比中心亮")
    }

    func testDropInterruptedBySilenceReturnsEveryPieceToTheSameMoonlight() throws {
        for step in [dt, 0.05] {
            let renderer = try makeRenderer(), untouched = try makeRenderer()
            let moonlight = try draw(untouched, silent)
            var index = 0
            while index < 60 {
                _ = try draw(renderer, music(index, tension: Float(index) / 60), dt: step)
                index += 1
            }
            _ = try draw(renderer, music(index, kick: 1, drop: 1), dt: step)
            var image = moonlight, elapsed = 0.0
            while elapsed < 3.0 {
                image = try draw(renderer, silent, dt: step)
                elapsed += step
            }
            XCTAssertTrue(renderer.isAtRest, "三秒內要停下來")
            XCTAssertTrue(image.pixels == moonlight.pixels, "所有玻璃都要精確回到原位")
        }
    }

    func testPiecesLandBeforeTheDropEnds() throws {
        let dropped = try makeRenderer(.medium), plain = try makeRenderer(.medium)
        var index = 0
        while index < 40 {
            _ = try draw(dropped, music(index)); _ = try draw(plain, music(index))
            index += 1
        }
        var last = 0.0, largest = 0.0, frame = 0
        while frame < 150 {
            let a = try draw(dropped, music(index, kick: frame == 0 ? 1 : 0, drop: frame == 0 ? 1 : 0)), b = try draw(plain, music(index))
            last = abs(ring(a, 0...1) - ring(b, 0...1))
            largest = max(largest, last)
            index += 1
            frame += 1
        }
        XCTAssertGreaterThan(largest, 15, "爆點要是整首歌最大的變化")
        XCTAssertLessThan(last, 0.05, "2.4 秒後與沒有爆點的畫面接得起來")
    }
}
