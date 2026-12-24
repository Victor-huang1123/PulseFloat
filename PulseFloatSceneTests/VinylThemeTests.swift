import PulseFloatCore
@testable import PulseFloatScene
import XCTest

/// 黑膠唱機：大鼓在同一幀就看得見、換唱片在靜音時也會播完並精確落定、停止後唱片真的慢慢停下。
@MainActor
final class VinylThemeTests: XCTestCase {
    private let width = 804, height = 310
    private let dt = 1.0 / 60

    private func makeRenderer(_ artwork: CenterArtwork?, effects: EffectLevel = .standard) throws -> SceneRenderer {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.setTheme(.vinyl, settings: SceneSettings(palette: .glacier, quality: .high, effects: effects))
        renderer.setNowPlaying(artwork)
        return renderer
    }

    private func draw(_ renderer: SceneRenderer, _ frame: SpectrumFrame) throws -> SceneImage {
        try XCTUnwrap(renderer.renderOffscreen(frame: frame, dt: dt, width: width, height: height))
    }

    private func music(_ index: Int, kick: Float = 0) -> SpectrumFrame {
        var features = AudioFeatures()
        features.activity = 1
        features.time = Double(index) * dt
        features.bass = 0.5
        features.mid = 0.4
        features.level = 0.5
        features.kick = kick
        let values = [Float](repeating: 0.4, count: 64)
        return SpectrumFrame(values: values, peaks: values, bass: 0.5, features: features)
    }

    /// 兩張圖在一個矩形（0...1 的視窗比例）裡的平均差異。
    private func difference(_ a: SceneImage, _ b: SceneImage, x: ClosedRange<Double> = 0...1, y: ClosedRange<Double> = 0...1) -> Double {
        var total = 0.0, count = 0.0
        var row = Int(y.lowerBound * Double(a.height))
        while row < Int(y.upperBound * Double(a.height)) {
            var column = Int(x.lowerBound * Double(a.width))
            while column < Int(x.upperBound * Double(a.width)) {
                var channel = 0
                while channel < 4 {
                    let i = (row * a.width + column) * 4 + channel
                    total += abs(Double(a.pixels[i]) - Double(b.pixels[i]))
                    channel += 1
                }
                count += 4
                column += 1
            }
            row += 1
        }
        return count > 0 ? total / count : 0
    }

    func testKickLightsTheTubesOnTheHitFrameAndScalesWithStrength() throws {
        let plain = try makeRenderer(nil), hard = try makeRenderer(nil), weak = try makeRenderer(nil)
        var index = 0
        while index < 40 {
            _ = try draw(plain, music(index)); _ = try draw(hard, music(index)); _ = try draw(weak, music(index))
            index += 1
        }
        let base = try draw(plain, music(index)), strong = try draw(hard, music(index, kick: 1)), soft = try draw(weak, music(index, kick: 0.35))
        let tubes = 0.62...0.88, top = 0.05...0.32
        let full = difference(base, strong, x: tubes, y: top), small = difference(base, soft, x: tubes, y: top)
        XCTAssertGreaterThan(full, 12, "大鼓的那一幀燈管就要亮")
        XCTAssertGreaterThan(small, 0.5, "輕的一下也要看得見")
        XCTAssertGreaterThan(full, small * 2.5, "反應要跟著強度")
    }

    func testRecordChangeFinishesInSilenceEvenWhenInterrupted() throws {
        let silent = SpectrumFrame.silent(bandCount: 64)
        let renderer = try makeRenderer(DemoArtwork.artwork(0)), expected = try makeRenderer(DemoArtwork.artwork(2))
        let before = try draw(renderer, silent), goal = try draw(expected, silent)
        renderer.setNowPlaying(DemoArtwork.artwork(1))
        var index = 0, seen = 0.0
        while index < 150 {
            // 新唱片還在落下時又換了一張。
            if index == 34 { renderer.setNowPlaying(DemoArtwork.artwork(2)) }
            let image = try draw(renderer, silent)
            seen = max(seen, difference(before, image, x: 0.05...0.5))
            index += 1
        }
        XCTAssertGreaterThan(seen, 15, "換片時舊唱片要離開轉盤")
        XCTAssertTrue(renderer.isAtRest)
        XCTAssertTrue(try draw(renderer, silent).pixels == goal.pixels, "最後要精確落在新唱片上")
    }

    func testPlatterCoastsToAStop() throws {
        let renderer = try makeRenderer(DemoArtwork.artwork(0))
        var index = 0
        while index < 90 { _ = try draw(renderer, music(index)); index += 1 }
        var features = music(index).features
        var last = try draw(renderer, music(index)), moves: [Double] = [], elapsed = 0
        let silent = SpectrumFrame.silent(bandCount: 64)
        while elapsed < 180 {
            // 只看圓標：轉動的量。活動量像真的一樣在 0.5 秒內歸零。
            features.activity = max(0, 1 - Float(elapsed) / 30)
            features.kick = 0
            let frame = features.activity > 0 ? SpectrumFrame(values: [], peaks: [], bass: 0, features: features) : silent
            let image = try draw(renderer, frame)
            if elapsed % 30 == 20 { moves.append(difference(last, image, x: 0.24...0.35, y: 0.3...0.5)) }
            last = image
            elapsed += 1
        }
        XCTAssertGreaterThan(moves[0], 1, "聲音剛停時唱片還在轉")
        XCTAssertGreaterThan(moves[1], 0, "靠慣性繼續轉")
        XCTAssertEqual(moves[moves.count - 1], 0, "三秒內完全停下")
        XCTAssertTrue(renderer.isAtRest)
    }

    /// 爆點：手按著時轉盤會停下、往回帶；放手後暴衝，再準時回到平常的轉速。轉角每一幀都連續。
    func testDropReleasesThePlatterAndSettlesAtNormalSpeed() {
        var beat = BeatField(), motion = VinylMotion()
        let drop = 240, normal = VinylMotion.fullSpeed * Float(dt)
        var index = 0, slowest = Float.infinity, fastest: Float = 0, last: Float = 0, step: Float = 0
        while index <= drop + 146 {
            var frame = music(index, kick: index == drop ? 1 : 0)
            frame.features.tension = index < drop ? min(1, Float(index) / 180) : 0
            frame.features.drop = index == drop ? 1 : 0
            beat.update(frame: frame, dt: dt)
            _ = motion.update(beat: beat, amount: 1)
            step = remainder(motion.angle - last, 2 * .pi)
            last = motion.angle
            if index > 60, index < drop { slowest = min(slowest, step) }
            fastest = max(fastest, step)
            if index == drop + 12 { XCTAssertGreaterThan(motion.left.value, 0.95, "指針打到底") }
            index += 1
        }
        XCTAssertLessThan(slowest, 0, "張力最大時往回搓")
        XCTAssertGreaterThan(fastest, normal * 5, "放手後暴衝")
        XCTAssertLessThan(fastest, normal * 7.5, "轉角不能跳")
        XCTAssertEqual(step, normal, accuracy: normal * 0.02, "2.4 秒內回到平常的轉速")
    }

    /// 搓碟：唱片跟著手轉同樣的角度；放手後滑回原來的角度。
    func testTheHandTurnsTheRestingRecordAndItComesHome() {
        var tracker = PointerTracker(), touch = VinylTouch(), farthest: Float = 0, frame = 0
        let size = SIMD2<Float>(402, 155), motion = VinylMotion(), view = VinylView(size: size)
        while frame < 200 {
            // 繞著軸心走四分之一圈。
            let angle = Float(min(frame, 30)) / 30 * .pi / 2
            if frame <= 30 {
                tracker.move(to: view.place(SIMD3(VinylGeometry.discX + 55 * cos(angle), VinylGeometry.discY, 55 * sin(angle))))
            } else if frame == 33 {
                tracker.exit()
            }
            tracker.advance(dt: 1.0 / 60, size: size)
            touch.update(tracker.field, motion: motion, gain: 1, dt: 1.0 / 60)
            if frame == 33 { XCTAssertEqual(touch.turn.value, .pi / 2, accuracy: 0.15) }
            farthest = max(farthest, touch.turn.value)
            frame += 1
        }
        XCTAssertLessThan(farthest, 2 * .pi)
        XCTAssertEqual(touch.turn, TouchSpring())
        XCTAssertFalse(touch.isActive)
    }
}
