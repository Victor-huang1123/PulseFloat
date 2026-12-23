import PulseFloatCore
@testable import PulseFloatScene
import XCTest

/// 流體極光專屬的測試：重拍從光帶推出一股往上捲開的墨、輕拍沒有，設定會改變畫面、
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

    /// 平穩的合成頻譜；kick 大於 0 的那一幀是一個大鼓。
    private func steadyFrame(_ index: Int, kick: Float = 0) -> SpectrumFrame {
        var f = AudioFeatures()
        f.activity = 1
        f.time = Double(index) * dt
        f.bass = 0.8
        f.mid = 0.4
        f.energy = 0.5
        f.kick = kick
        f.onsetEnvelope = kick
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

    /// 同一段平穩的音樂裡多打一下，畫面在 early 與 late 幀之後與沒打的差多少。
    private func strike(_ strength: Float, early: Int, late: Int) throws -> (early: (sum: Double, x: Double, y: Double, spread: Double), late: (sum: Double, x: Double, y: Double, spread: Double)) {
        let quiet = try makeRenderer(), struck = try makeRenderer()
        var result = (early: (sum: 0.0, x: 0.0, y: 0.0, spread: 0.0), late: (sum: 0.0, x: 0.0, y: 0.0, spread: 0.0))
        let start = 30
        var i = 0
        while i <= start + late {
            let a = try render(quiet, steadyFrame(i)), b = try render(struck, steadyFrame(i, kick: i == start ? strength : 0))
            if i == start + early { result.early = difference(a, b) }
            if i == start + late { result.late = difference(a, b) }
            i += 1
        }
        return result
    }

    func testStrongKickPushesAPlumeOutOfTheRibbonAndAWeakOneOnlySwellsIt() throws {
        let strong = try strike(1, early: 2, late: 14), weak = try strike(0.35, early: 2, late: 14)
        // 第一個脈衝的 seed 是 0.618（黃金比例序列）→ 中央偏右。
        XCTAssertEqual(strong.early.x, 0.54, accuracy: 0.08, "墨柱的水平位置")
        XCTAssertEqual(strong.early.y, 0.62, accuracy: 0.12, "從光帶裡冒出來")
        XCTAssertLessThan(strong.late.y, strong.early.y - 0.03, "墨柱往上升")
        XCTAssertGreaterThan(strong.late.spread, strong.early.spread * 1.25, "前端捲開")
        XCTAssertGreaterThan(strong.late.sum, strong.early.sum, "影響的範圍隨水流擴大")
        XCTAssertGreaterThan(weak.early.sum, 0, "輕拍也看得到")
        XCTAssertLessThan(weak.late.sum, strong.late.sum * 0.35, "輕拍沒有墨柱")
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
        var broken = steadyFrame(0, kick: 1)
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

    /// 爆點的渦偶極要真的由模擬帶到兩端，而且左右都到得了；沒有爆點時那裡是空的水。
    func testDropCarriesInkToBothEndsOfTheWindow() throws {
        let width = 402, height = 155, dt = 1.0 / 60
        func ends(drop: Bool) throws -> (left: Int, right: Int) {
            let renderer = try XCTUnwrap(SceneRenderer())
            renderer.setTheme(.fluid, settings: SceneSettings(quality: .low))
            let audio = DemoAudio(seed: 7)
            var sum = (left: 0, right: 0)
            for index in 0..<165 {
                var frame = audio.next(dt: dt)
                (frame.features.kick, frame.features.tension, frame.features.drop) = (0, 0, 0)
                if drop, index < 120 { frame.features.tension = Float(index) / 120 }
                if index == 120 { frame.features.kick = 1; frame.features.drop = drop ? 1 : 0 }
                let image = try XCTUnwrap(renderer.renderOffscreen(frame: frame, dt: dt, width: width, height: height))
                guard index == 164 else { continue }
                for y in height / 4..<height / 2 {
                    for x in 0..<width / 4 {
                        sum.left += Int(image.pixels[(y * width + x) * 4 + 3])
                        sum.right += Int(image.pixels[(y * width + width - 1 - x) * 4 + 3])
                    }
                }
            }
            return sum
        }
        let with = try ends(drop: true), without = try ends(drop: false)
        XCTAssertGreaterThan(with.left, without.left * 2)
        XCTAssertGreaterThan(with.right, without.right * 2)
        XCTAssertNil(GPUContext.shared?.lastError)
    }
}
