import CoreGraphics
import PulseFloatCore
@testable import PulseFloatScene
import XCTest

/// 圓環放射專屬的測試：大鼓的波環往視窗兩端走、中央的封面／App 圖示／黑膠、異常輸入不留在狀態裡。
@MainActor
final class RadialThemeTests: XCTestCase {
    private let dt = 1.0 / 60
    private let width = 520, height = 200

    /// low／high 是低頻與高頻段的高度；onset > 0 表示這一幀起音。
    private func frame(low: Float, high: Float = 0.2, onset: Float = 0, time: Double = 0) -> SpectrumFrame {
        var values = [Float](repeating: 0.25, count: 64)
        var i = 0
        while i < 64 {
            if i < 12 { values[i] = low } else if i > 40 { values[i] = high }
            i += 1
        }
        var f = AudioFeatures()
        f.activity = 1
        f.bass = low
        f.treble = high
        f.onsetEnvelope = onset
        f.kick = onset
        f.time = time
        return SpectrumFrame(values: values, peaks: values, bass: low, features: f)
    }

    private func makeRenderer(effects: EffectLevel = .standard) throws -> SceneRenderer {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.setTheme(.radial, settings: SceneSettings(effects: effects))
        return renderer
    }

    private func image(_ color: (CGFloat, CGFloat, CGFloat, CGFloat)) throws -> CGImage {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(srgbRed: color.0, green: color.1, blue: color.2, alpha: color.3))
        ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        return try XCTUnwrap(ctx.makeImage())
    }

    /// (R, G, B, A)
    private func pixel(_ image: SceneImage, _ x: Int, _ y: Int) -> [Int] {
        let i = (y * image.width + x) * 4
        return [Int(image.pixels[i + 2]), Int(image.pixels[i + 1]), Int(image.pixels[i]), Int(image.pixels[i + 3])]
    }

    /// 張力累積的落後角度一定要還清、爆點的每個值都要正好回到平常，圓環才不會永遠歪著。
    func testDropSceneReturnsEveryValueToNormal() {
        for drops in [false, true] {
            var beat = BeatField(), drop = RadialDrop()
            func step(tension: Float, hit: Float = 0) {
                var input = frame(low: 0.6, onset: hit)
                (input.features.tension, input.features.drop) = (tension, hit)
                beat.update(frame: input, dt: dt)
                drop.update(beat, amount: 1.6)
            }
            for _ in 0..<1800 { step(tension: 0.7) }
            XCTAssertLessThan(drop.spin, -0.5, "張力讓圓環轉得比較慢")
            if drops { step(tension: 0, hit: 1) }
            var last = drop.pop
            for _ in 0..<175 {
                step(tension: 0)
                XCTAssertLessThan(abs(drop.pop - last), 0.2)
                last = drop.pop
            }
            for _ in 0..<60 { step(tension: 0) }
            XCTAssertFalse(drop.isActive)
            XCTAssertEqual([drop.open, drop.spin, drop.twist, drop.glass, drop.pop], [0, 0, 0, 0, 1])
        }
    }

    func testKickSendsAWaveOutwardsAndEffectsScaleIt() throws {
        // 同樣的音量，一個有打鼓、一個沒有；兩者的差就是鼓的反應。回傳差異的總量與離中心的平均距離。
        func reaction(_ effects: EffectLevel, frames: Int) throws -> (total: Double, distance: Double) {
            let kicked = try makeRenderer(effects: effects), steady = try makeRenderer(effects: effects)
            var i = 0
            while i < 40 {
                for renderer in [kicked, steady] { renderer.advance(frame: frame(low: 0.4), dt: dt) }
                i += 1
            }
            kicked.advance(frame: frame(low: 0.7, onset: 1), dt: dt)
            steady.advance(frame: frame(low: 0.4), dt: dt)
            i = 0
            while i < frames {
                for renderer in [kicked, steady] { renderer.advance(frame: frame(low: 0.4), dt: dt) }
                i += 1
            }
            let a = try XCTUnwrap(kicked.renderOffscreen(frame: frame(low: 0.4), dt: dt, width: width, height: height))
            let b = try XCTUnwrap(steady.renderOffscreen(frame: frame(low: 0.4), dt: dt, width: width, height: height))
            var total = 0.0, weighted = 0.0
            var y = 60
            while y < height - 60 {
                var x = 0
                while x < width {
                    let away = abs(Double(x) - Double(width) / 2)
                    if away > 100 {
                        let delta = Double(abs(pixel(a, x, y)[3] - pixel(b, x, y)[3]))
                        total += delta
                        weighted += delta * away
                    }
                    x += 1
                }
                y += 4
            }
            return (total, weighted / max(1, total))
        }
        let early = try reaction(.standard, frames: 8), late = try reaction(.standard, frames: 36)
        XCTAssertGreaterThan(early.total, 500, "打鼓要在圓環外看得到")
        XCTAssertGreaterThan(late.distance, early.distance + 40, "波環應該往視窗兩端走")
        XCTAssertGreaterThan(try reaction(.vivid, frames: 14).total, try reaction(.calm, frames: 14).total * 1.2, "動態強度要改變反應幅度")
    }

    func testCentreShowsCoverIconOrVinylAndSettles() throws {
        let renderer = try makeRenderer()
        let silence = SpectrumFrame.silent(bandCount: 64)
        func settle() throws -> SceneImage {
            var i = 0
            while i < 150 { renderer.advance(frame: silence, dt: dt); i += 1 }
            XCTAssertTrue(renderer.isAtRest, "換圖後要收斂")
            return try XCTUnwrap(renderer.renderOffscreen(frame: silence, dt: dt, width: width, height: height))
        }
        let cx = width / 2, cy = height / 2
        // 封面：整個圓盤都是圖片，圓盤外不是。
        renderer.setNowPlaying(CenterArtwork(id: "cover", image: try image((1, 0, 0, 1)), kind: .cover))
        let cover = try settle()
        XCTAssertGreaterThan(pixel(cover, cx + 20, cy)[0], 200)
        XCTAssertLessThan(pixel(cover, cx + 20, cy)[2], 40)
        XCTAssertLessThan(pixel(cover, 6, 6)[3], 12, "角落要透明")
        // App 圖示：不裁切，圖示以外是深色圓盤。
        renderer.setNowPlaying(CenterArtwork(id: "icon", image: try image((0, 1, 0, 1)), kind: .appIcon))
        let icon = try settle()
        XCTAssertGreaterThan(pixel(icon, cx, cy)[1], 200)
        let beside = pixel(icon, cx + 38, cy)
        XCTAssertLessThan(beside[1], 120, "圖示旁邊是圓盤，不是放大的圖示")
        XCTAssertEqual(beside[3], 255)
        // 沒有圖片：黑膠唱片，不透明。
        renderer.setNowPlaying(nil)
        let vinyl = try settle()
        XCTAssertEqual(pixel(vinyl, cx + 30, cy)[3], 255)
        XCTAssertFalse(vinyl.pixels == icon.pixels)
    }

    func testClockWrapDoesNotTurnTheRing() throws {
        // `BeatField.time` 每 6 小時回到 0。
        func image(at time: Double) throws -> SceneImage {
            let renderer = try makeRenderer()
            return try XCTUnwrap(renderer.renderOffscreen(frame: frame(low: 0.9, high: 0.1, time: time), dt: dt, width: width, height: height))
        }
        func difference(_ a: SceneImage, _ b: SceneImage) -> Int {
            zip(a.pixels, b.pixels).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        }
        let before = try image(at: 21_599.999), after = try image(at: 21_600), turned = try image(at: 21_608)
        XCTAssertLessThan(difference(before, after) * 8, difference(before, turned))
    }

    func testMalformedInputLeavesNoTrace() throws {
        let damaged = try makeRenderer(), clean = try makeRenderer()
        var bad = frame(low: .nan, high: .infinity, onset: .nan)
        bad.features.bass = .nan
        bad.features.snap = .infinity
        for step in [dt, .nan, 5, -1, dt, dt] { damaged.advance(frame: bad, dt: step) }
        let silence = SpectrumFrame.silent(bandCount: 64)
        var i = 0
        while i < 200 {
            damaged.advance(frame: silence, dt: dt)
            clean.advance(frame: silence, dt: dt)
            i += 1
        }
        XCTAssertTrue(damaged.isAtRest)
        let a = try XCTUnwrap(damaged.renderOffscreen(frame: silence, dt: dt, width: width, height: height))
        let b = try XCTUnwrap(clean.renderOffscreen(frame: silence, dt: dt, width: width, height: height))
        XCTAssertTrue(a.pixels == b.pixels, "異常輸入過後要回到和全新主題一樣的靜止畫面")
    }
}
