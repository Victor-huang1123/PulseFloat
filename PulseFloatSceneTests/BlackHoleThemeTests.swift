import PulseFloatCore
@testable import PulseFloatScene
import simd
import XCTest

/// 黑洞自己的檢查：陰影的大小符合廣義相對論、低音在左高音在右、陰影不透明、封面、爆點短片與滑鼠的反應會落地。
@MainActor
final class BlackHoleThemeTests: XCTestCase {
    private let dt = 1.0 / 60, width = 804, height = 310

    private func makeRenderer(_ settings: SceneSettings = SceneSettings(style: .amber, quality: .high)) throws -> SceneRenderer {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.setTheme(.blackHole, settings: settings)
        return renderer
    }

    private func draw(_ renderer: SceneRenderer, _ frame: SpectrumFrame = .silent(bandCount: 64)) throws -> SceneImage {
        try XCTUnwrap(renderer.renderOffscreen(frame: frame, dt: dt, width: width, height: height))
    }

    private func brightness(_ image: SceneImage, _ x: Int, _ y: Int) -> Int {
        let i = (y * image.width + x) * 4
        return max(Int(image.pixels[i]), Int(image.pixels[i + 1]), Int(image.pixels[i + 2]))
    }

    private func artwork(_ kind: CenterArtwork.Kind = .cover) throws -> CenterArtwork {
        let context = try XCTUnwrap(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.9, green: 0.2, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        return CenterArtwork(id: "\(kind)", image: try XCTUnwrap(context.makeImage()), kind: kind)
    }

    /// 遠處看到的陰影半徑是 √27 / 2 個史瓦西半徑（再乘上鏡頭距離的修正），不是視界本身的 1。
    func testShadowHasTheSizeGeneralRelativityPredicts() throws {
        for presentation in ScenePresentation.allCases {
            let image = try draw(try makeRenderer(SceneSettings(style: .amber, presentation: presentation, quality: .high)))
            var camera = BlackHoleLens.camera
            camera.presentation = presentation
            let lens = BlackHoleLens(camera: camera, aspect: Float(width) / Float(height), orbit: 0, film: BlackHoleFilm(), touch: BlackHoleTouch())
            let angle = asin(27.0.squareRoot() / 2 * (1 - 1 / Double(lens.distance)).squareRoot() / Double(lens.distance))
            let expected = tan(angle) / Double(lens.span.y) * Double(height) / 2
            let x = width / 2, middle = Int((1 - Double(lens.center.y)) * Double(height) / 2)
            XCTAssertLessThan(brightness(image, x, middle - 4), 12, "陰影是黑的")
            XCTAssertEqual(image.pixels[((middle - 4) * width + x) * 4 + 3], 255, "陰影不透明，淺色桌布上也是黑的")
            var radius = 4
            while radius < height / 2, brightness(image, x, middle - radius) < 90 { radius += 1 }
            XCTAssertEqual(Double(radius), expected, accuracy: 3, "\(presentation)：光子環在臨界曲線上")
        }
    }

    func testSpectrumRunsFromLowOnTheLeftToHighOnTheRight() throws {
        func light(_ range: Range<Int>) throws -> (left: Int, right: Int) {
            let renderer = try makeRenderer()
            var frame = SpectrumFrame.silent(bandCount: 64)
            var values = [Float](repeating: 0, count: 64)
            for i in range { values[i] = 0.9 }
            var features = AudioFeatures()
            (features.activity, features.level, features.energy) = (1, 0.5, 0.5)
            frame = SpectrumFrame(values: values, peaks: values, bass: 0, features: features)
            for _ in 0..<30 { renderer.advance(frame: frame, dt: dt) }
            let image = try draw(renderer, frame)
            var sums = (left: 0, right: 0), y = height * 2 / 3
            while y < height {
                var x = 60
                while x < 300 { sums.left += brightness(image, x, y); sums.right += brightness(image, width - 1 - x, y); x += 1 }
                y += 1
            }
            return sums
        }
        let low = try light(4..<20), high = try light(44..<60)
        XCTAssertGreaterThan(low.left, low.right * 2, "低音的火舌在左邊")
        XCTAssertGreaterThan(high.right, high.left * 2, "高音的火舌在右邊")
    }

    func testCoverLiesInTheShadowAndIconsDoNot() throws {
        let renderer = try makeRenderer()
        let plain = try draw(renderer), y = height / 2 - 10, i = (y * width + width / 2) * 4
        renderer.setNowPlaying(try artwork())
        XCTAssertFalse({ renderer.advance(frame: .silent(bandCount: 64), dt: dt); return renderer.isAtRest }(), "封面淡入時還沒靜止")
        for _ in 0..<60 { renderer.advance(frame: .silent(bandCount: 64), dt: dt) }
        XCTAssertTrue(renderer.isAtRest)
        let covered = try draw(renderer)
        XCTAssertGreaterThan(covered.pixels[i + 2], 110, "封面的紅色看得到")
        XCTAssertGreaterThan(Int(covered.pixels[i + 2]), Int(covered.pixels[i]) + 60)
        renderer.setNowPlaying(try artwork(.appIcon))
        for _ in 0..<60 { renderer.advance(frame: .silent(bandCount: 64), dt: dt) }
        XCTAssertTrue(try draw(renderer).pixels == plain.pixels, "App 圖示不放，回到純黑的陰影")
    }

    func testArtworkCarriesOverWhenSwitchingThemes() throws {
        let renderer = try XCTUnwrap(SceneRenderer())
        renderer.setTheme(.bars, settings: SceneSettings())
        renderer.setNowPlaying(try artwork())
        renderer.setTheme(.blackHole, settings: SceneSettings())
        XCTAssertTrue(try XCTUnwrap(renderer.gpuTheme as? BlackHoleTheme).showsArtwork)
    }

    func testEveryStyleHasItsOwnColors() {
        let tones = SculptureStyle.allCases.map { BlackHolePalette.make(style: $0, palette: .ember).mid }
        XCTAssertEqual(Set(tones).count, tones.count)
        XCTAssertNotEqual(BlackHolePalette.make(style: .palette, palette: .ember), BlackHolePalette.make(style: .palette, palette: .glacier), "palette 風格跟著配色")
    }

    /// 張力、爆點與落地：最後一幀的鏡頭和平常幾乎重合，張力退掉而沒有爆點也回得去。
    func testFilmHandsOverTensionAndLandsOnTheNormalView() {
        var beat = BeatField(), film = BlackHoleFilm()
        var frame = SpectrumFrame.silent(bandCount: 64)
        frame.features.activity = 1
        func step() { beat.update(frame: frame, dt: dt); film.update(beat) }
        frame.features.tension = 1
        for _ in 0..<120 { step() }
        XCTAssertGreaterThan(film.squeeze, 1.3)
        XCTAssertGreaterThan(film.star.y, 0.9, "光絲已經連到黑洞")
        let before = film.shot(base: 27)
        (frame.features.tension, frame.features.drop, frame.features.kick) = (0, 1, 1)
        step()
        XCTAssertEqual(film.shot(base: 27).distance, before.distance, accuracy: 1, "鏡頭從張力的位置出發，不是跳過去")
        XCTAssertGreaterThan(film.jet.z, 0.9, "爆點那一幀噴流已經射出")
        frame.features.drop = 0
        var last = film, nearest: Float = 100
        while film.isPlaying { last = film; nearest = min(nearest, film.shot(base: 27).distance); step() }
        XCTAssertLessThan(nearest, 1.05, "真的落到視界邊上")
        XCTAssertEqual(last.shot(base: 27).distance, 27, accuracy: 0.05)
        XCTAssertEqual(last.shot(base: 27).roll, 0, accuracy: 0.002)
        XCTAssertEqual(last.ignition.y, 0, accuracy: 0.01)
        XCTAssertTrue(film.isSettled)
        frame.features.tension = 0.6
        for _ in 0..<60 { step() }
        frame.features.tension = 0
        for _ in 0..<180 { step() }
        XCTAssertTrue(film.isSettled)
    }
}
