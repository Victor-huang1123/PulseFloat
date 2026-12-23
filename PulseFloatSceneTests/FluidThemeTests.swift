import PulseFloatCore
@testable import PulseFloatScene
import XCTest

/// 流體極光專屬的測試：鼓點的墨滴落在預期的位置並往外開、設定會改變畫面、
/// 異常輸入不會留在模擬裡（靜止畫面與全新的主題逐像素相同）、改變尺寸不閃、視窗邊緣永遠透明。
@MainActor
final class FluidThemeTests: XCTestCase {
    private let dt = 1.0 / 60
    private let width = 520, height = 200

    private func makeRenderer(_ settings: SceneSettings = SceneSettings()) throws -> SceneRenderer {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.setTheme(.fluid, settings: settings)
        return renderer
    }

    /// 平穩的合成頻譜；onset 為 true 的那一幀是一個大鼓。
    private func steadyFrame(_ index: Int, onset: Bool = false) -> SpectrumFrame {
        var f = AudioFeatures()
        f.activity = 1
        f.time = Double(index) * dt
        f.bass = 0.8
        f.mid = 0.4
        f.energy = 0.5
        f.kick = onset ? 1 : 0
        f.onsetEnvelope = onset ? 1 : 0
        let values = [Float](repeating: 0.45, count: 64)
        return SpectrumFrame(values: values, peaks: values, bass: 0.8, features: f)
    }

    private func render(_ renderer: SceneRenderer, _ frame: SpectrumFrame, width: Int? = nil, height: Int? = nil) throws -> SceneImage {
        try XCTUnwrap(renderer.renderOffscreen(frame: frame, dt: dt, width: width ?? self.width, height: height ?? self.height))
    }

    /// 兩張圖的差異：總量、以差異加權的中心（0...1）與標準差（以畫面高為 1）。
    private func difference(_ a: SceneImage, _ b: SceneImage) -> (sum: Double, x: Double, y: Double, spread: Double) {
        var sum = 0.0, sx = 0.0, sy = 0.0, square = 0.0
        var y = 0
        while y < a.height {
            var x = 0
            while x < a.width {
                let i = (y * a.width + x) * 4
                var d = 0
                var c = 0
                while c < 4 { d += abs(Int(a.pixels[i + c]) - Int(b.pixels[i + c])); c += 1 }
                if d > 24 {
                    let w = Double(d), px = Double(x) / Double(a.height), py = Double(y) / Double(a.height)
                    sum += w; sx += w * px; sy += w * py; square += w * (px * px + py * py)
                }
                x += 1
            }
            y += 1
        }
        guard sum > 0 else { return (0, 0, 0, 0) }
        let mx = sx / sum, my = sy / sum
        return (sum, mx * Double(a.height) / Double(a.width), my, max(0, square / sum - mx * mx - my * my).squareRoot())
    }

    private func meanAlpha(_ image: SceneImage) -> Double {
        var total = 0, i = 3
        while i < image.pixels.count { total += Int(image.pixels[i]); i += 4 }
        return Double(total) / Double(image.pixels.count / 4)
    }

    func testKickDropsInkWhereItsSeedSaysAndTheRingOpensUp() throws {
        let quiet = try makeRenderer(), struck = try makeRenderer()
        var i = 0
        while i < 30 { _ = try render(quiet, steadyFrame(i)); _ = try render(struck, steadyFrame(i)); i += 1 }
        var early = (sum: 0.0, x: 0.0, y: 0.0, spread: 0.0), late = early
        let start = i
        while i < start + 10 {
            let a = try render(quiet, steadyFrame(i)), b = try render(struck, steadyFrame(i, onset: i == start))
            if i == start + 1 { early = difference(a, b) }
            if i == start + 9 { late = difference(a, b) }
            i += 1
        }
        // 第一個脈衝的 seed 是 0.618（黃金比例序列）→ 中央偏右。
        XCTAssertGreaterThan(early.sum, 0)
        XCTAssertEqual(early.x, 0.564, accuracy: 0.06, "墨滴的水平位置")
        XCTAssertEqual(early.y, 0.44, accuracy: 0.14, "墨滴的高度")
        XCTAssertGreaterThan(late.spread, early.spread * 1.25, "墨環應該往外開")
        XCTAssertGreaterThan(late.sum, early.sum, "影響的範圍隨水流擴大")
    }

    func testPaletteEffectsAndQualityChangeTheImage() throws {
        func image(_ settings: SceneSettings, frames: Int) throws -> SceneImage {
            let renderer = try makeRenderer(settings)
            let audio = DemoAudio(seed: 4)
            var last = try render(renderer, audio.next(dt: dt))
            var i = 0
            while i < frames { last = try render(renderer, audio.next(dt: dt)); i += 1 }
            return last
        }
        let base = try image(SceneSettings(), frames: 60)
        for other in [SceneSettings(palette: .ember), SceneSettings(effects: .vivid), SceneSettings(quality: .low)] {
            XCTAssertGreaterThan(difference(base, try image(other, frames: 60)).sum, 50_000)
        }
        // 靜止時換配色也要立即反映。
        let renderer = try makeRenderer()
        let calm = try render(renderer, .silent(bandCount: 64))
        renderer.apply(SceneSettings(palette: .sunset))
        XCTAssertTrue(renderer.isAtRest)
        XCTAssertGreaterThan(difference(calm, try render(renderer, .silent(bandCount: 64))).sum, 50_000)
    }

    func testMalformedInputNeverStaysInTheSimulation() throws {
        let fresh = try render(try makeRenderer(), .silent(bandCount: 64))
        XCTAssertGreaterThan(fresh.visibleRatio, 0.15, "靜態極光是完整的構圖")
        let renderer = try makeRenderer()
        let audio = DemoAudio(seed: 6)
        var broken = steadyFrame(0, onset: true)
        broken.values = [.nan, .infinity, -.infinity, 1e30]
        broken.features.bass = .nan
        broken.features.balance = .infinity
        broken.features.stereoWidth = .nan
        broken.features.time = .nan
        var i = 0
        while i < 20 { _ = try render(renderer, broken); i += 1 }
        i = 0
        while i < 60 { _ = try render(renderer, audio.next(dt: dt)); i += 1 }
        let playing = try render(renderer, audio.next(dt: dt))
        XCTAssertGreaterThan(playing.visibleRatio, 0.1, "恢復正常輸入後照常流動")
        audio.program = .silence
        i = 0
        while i < 180 { _ = try render(renderer, audio.next(dt: dt)); i += 1 }
        XCTAssertTrue(renderer.isAtRest, "3 秒內要沉澱")
        XCTAssertTrue(try render(renderer, audio.next(dt: dt)).pixels == fresh.pixels, "靜止畫面只由設定與尺寸決定")
    }

    func testResizeKeepsTheFlowAndTheWindowEdgeStaysClear() throws {
        let renderer = try makeRenderer(SceneSettings(effects: .vivid))
        let audio = DemoAudio(seed: 11)
        while audio.seconds < 9 { _ = try render(renderer, audio.next(dt: dt)) }
        let before = try render(renderer, audio.next(dt: dt))
        let after = try render(renderer, audio.next(dt: dt), width: 640, height: 246)
        XCTAssertEqual(meanAlpha(after), meanAlpha(before), accuracy: meanAlpha(before) * 0.25, "換尺寸時內容要搬到新格子，不能閃")
        for image in [before, after] {
            var edge = 0, x = 0
            while x < image.width {
                edge = max(edge, Int(image.pixels[x * 4 + 3]), Int(image.pixels[((image.height - 1) * image.width + x) * 4 + 3]))
                x += 1
            }
            var y = 0
            while y < image.height {
                edge = max(edge, Int(image.pixels[y * image.width * 4 + 3]), Int(image.pixels[(y * image.width + image.width - 1) * 4 + 3]))
                y += 1
            }
            XCTAssertLessThanOrEqual(edge, 2, "視窗的矩形不能被看見")
        }
    }
}
