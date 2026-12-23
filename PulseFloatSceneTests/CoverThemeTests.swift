import PulseFloatCore
import PulseFloatScene
import XCTest

/// 封面粒子：鼓點波前真的從中心往外走、換歌在靜音時也會播完並精確落定、配色只影響沒有封面時的唱片、壞輸入不留在狀態裡。
@MainActor
final class CoverThemeTests: XCTestCase {
    private let width = 520, height = 200
    private let dt = 1.0 / 60
    /// 封面半邊長（px）；與 `CoverTheme.Layout` 的 0.41 相同，只用來框出量測範圍。
    private var half: Double { 0.41 * Double(height) }

    private func makeRenderer(_ artwork: CenterArtwork?, palette: PaletteID = .glacier, effects: EffectLevel = .standard) throws -> SceneRenderer {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.setTheme(.cover, settings: SceneSettings(palette: palette, quality: .high, effects: effects))
        renderer.setNowPlaying(artwork)
        return renderer
    }

    private func draw(_ renderer: SceneRenderer, _ frame: SpectrumFrame) throws -> SceneImage {
        try XCTUnwrap(renderer.renderOffscreen(frame: frame, dt: dt, width: width, height: height))
    }

    /// 穩定的音樂；onset 為 true 的那一幀是一個大鼓。
    private func music(_ index: Int, onset: Bool = false, strength: Float = 1, level: Float = 0.5) -> SpectrumFrame {
        var features = AudioFeatures()
        features.activity = 1
        features.time = Double(index) * dt
        features.bass = 0.6
        features.mid = 0.4
        features.kick = onset ? strength : 0
        features.onsetEnvelope = onset ? 1 : 0
        let values = [Float](repeating: level, count: 64)
        return SpectrumFrame(values: values, peaks: values, bass: 0.6, features: features)
    }

    /// 兩張圖在「離中心 range（以封面半邊長為 1）」環帶裡的平均差異。
    private func difference(_ a: SceneImage, _ b: SceneImage, in range: Range<Double>) -> Double {
        var total = 0.0, count = 0.0, y = 0
        while y < a.height {
            var x = 0
            while x < a.width {
                let dx = (Double(x) + 0.5 - Double(a.width) / 2) / half, dy = (Double(y) + 0.5 - Double(a.height) / 2) / half
                if range.contains((dx * dx + dy * dy).squareRoot()) {
                    var channel = 0
                    while channel < 4 {
                        let i = (y * a.width + x) * 4 + channel
                        total += abs(Double(a.pixels[i]) - Double(b.pixels[i]))
                        channel += 1
                    }
                    count += 4
                }
                x += 1
            }
            y += 1
        }
        return count > 0 ? total / count : 0
    }

    func testKickSendsAWaveOutwardsFromTheCentre() throws {
        let struck = try makeRenderer(DemoArtwork.artwork(0)), steady = try makeRenderer(DemoArtwork.artwork(0))
        var inner: [Double] = [], outer: [Double] = [], index = 0
        while index < 60 {
            let a = try draw(struck, music(index, onset: index == 30)), b = try draw(steady, music(index))
            if index < 30 { XCTAssertTrue(a.pixels == b.pixels, "鼓點之前兩邊應該一樣") }
            if index >= 30 {
                inner.append(difference(a, b, in: 0..<0.35))
                outer.append(difference(a, b, in: 1.5..<2.0))
            }
            index += 1
        }
        let innerPeak = try XCTUnwrap(inner.indices.max { inner[$0] < inner[$1] }), outerPeak = try XCTUnwrap(outer.indices.max { outer[$0] < outer[$1] })
        XCTAssertGreaterThan(inner[innerPeak], 4, "鼓點要看得見")
        XCTAssertGreaterThan(outer[outerPeak], 1, "波前要走到兩側的絲流")
        XCTAssertGreaterThan(outerPeak, innerPeak + 6, "波前是由內往外走，不是整個畫面一起閃")
    }

    /// 輕的起音只有淡淡一圈，而且兩種都在打下的那一幀就開始動。
    func testWeakKicksOnlySendAFaintRippleAndBothStartOnTheHitFrame() throws {
        func strike(_ strength: Float) throws -> (first: Double, peak: Double) {
            let struck = try makeRenderer(DemoArtwork.artwork(0)), steady = try makeRenderer(DemoArtwork.artwork(0))
            var first = 0.0, peak = 0.0
            for i in 0..<45 {
                let a = try draw(struck, music(i, onset: i == 20, strength: strength)), b = try draw(steady, music(i))
                let change = difference(a, b, in: 0..<0.6)
                if i == 20 { first = change }
                peak = max(peak, change)
            }
            return (first, peak)
        }
        let weak = try strike(0.3), strong = try strike(1)
        XCTAssertGreaterThan(weak.first, 0)
        XCTAssertGreaterThan(strong.first, 0)
        XCTAssertGreaterThan(weak.peak, 0.3, "輕的也要看得見")
        XCTAssertGreaterThan(strong.peak, weak.peak * 2.5)
    }

    func testTrackChangeFinishesInSilenceAndLandsExactlyOnTheNewCover() throws {
        let silent = SpectrumFrame.silent(bandCount: 64)
        let renderer = try makeRenderer(DemoArtwork.artwork(0)), expected = try makeRenderer(DemoArtwork.artwork(1))
        let old = try draw(renderer, silent), target = try draw(expected, silent)
        XCTAssertTrue(renderer.isAtRest)

        renderer.setNowPlaying(DemoArtwork.artwork(1))
        XCTAssertFalse(renderer.isAtRest, "換圖動畫還沒播完")
        var spread = 0.0, frames = 0
        while !renderer.isAtRest, frames < 240 {
            let image = try draw(renderer, silent)
            spread = max(spread, difference(image, old, in: 1.6..<2.4))
            // 還沒露臉就換掉目的地：最後仍要停在最後一張。
            if frames == 6 { renderer.setNowPlaying(nil) }
            if frames == 40 { renderer.setNowPlaying(DemoArtwork.artwork(1)) }
            frames += 1
        }
        XCTAssertLessThan(Double(frames) * dt, 3, "連換兩次也要在 3 秒內完成")
        XCTAssertGreaterThan(spread, 2, "舊封面要散成漩渦，光塵飛到封面以外")
        XCTAssertTrue(try draw(renderer, silent).pixels == target.pixels, "落定後要和一開始就是新封面的畫面逐像素相同")
    }

    func testPaletteColoursTheRecordButNeverTheCover() throws {
        let frame = music(1)
        XCTAssertFalse(try draw(makeRenderer(nil, palette: .ember), frame).pixels == draw(makeRenderer(nil, palette: .glacier), frame).pixels)
        let cover = DemoArtwork.artwork(2)
        XCTAssertTrue(try draw(makeRenderer(cover, palette: .ember), frame).pixels == draw(makeRenderer(cover, palette: .glacier), frame).pixels)
    }

    func testBrokenInputNeverStaysInTheState() throws {
        let silent = SpectrumFrame.silent(bandCount: 64), artwork = DemoArtwork.artwork(1)
        let expected = try draw(makeRenderer(artwork), silent)
        let renderer = try makeRenderer(artwork)
        var broken = AudioFeatures()
        broken.activity = .nan
        broken.time = .infinity
        broken.bass = .infinity
        broken.kick = .infinity
        broken.snap = .nan
        broken.onsetEnvelope = .nan
        var index = 0
        while index < 30 {
            let values = [Float](repeating: index % 2 == 0 ? .nan : .infinity, count: index % 3 == 0 ? 0 : 128)
            _ = try draw(renderer, SpectrumFrame(values: values, peaks: values, bass: .nan, features: broken))
            _ = try draw(renderer, music(index, onset: index % 10 == 0, level: 1))
            index += 1
        }
        // 只前進不繪製：狀態的收斂不能依賴 encode。
        index = 0
        while index < 180 { renderer.advance(frame: silent, dt: dt); index += 1 }
        XCTAssertTrue(renderer.isAtRest, "3 秒內要靜止")
        XCTAssertTrue(try draw(renderer, silent).pixels == expected.pixels, "壞輸入過後要回到乾淨的靜止畫面")
    }

    /// 爆點把整張封面炸成星系，中途還換了歌：演完之後要和沒有爆點的畫面逐像素相同。
    func testDropLandsExactlyEvenWhenTheTrackChanges() throws {
        let staged = try makeRenderer(DemoArtwork.artwork(0)), plain = try makeRenderer(DemoArtwork.artwork(0))
        let drop = 60, change = drop + 40, landed = drop + 146
        var index = 0, largest = 0.0
        while index <= landed {
            let frame = music(index, onset: index == drop)
            var loaded = frame
            loaded.features.tension = index < drop ? Float(index) / Float(drop) : 0
            loaded.features.drop = index == drop ? 1 : 0
            if index == change {
                staged.setNowPlaying(DemoArtwork.artwork(1))
                plain.setNowPlaying(DemoArtwork.artwork(1))
            }
            if index == drop + 30 || index == landed {
                let a = try draw(staged, loaded), b = try draw(plain, frame)
                if index == landed { XCTAssertTrue(a.pixels == b.pixels, "落地後與平常相同") } else { largest = difference(a, b, in: 1.2..<2.6) }
            } else {
                staged.advance(frame: loaded, dt: dt)
                plain.advance(frame: frame, dt: dt)
            }
            index += 1
        }
        XCTAssertGreaterThan(largest, 8, "星系要鋪滿封面以外的寬度")
    }
}
