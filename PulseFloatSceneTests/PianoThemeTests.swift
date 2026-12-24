import PulseFloatCore
@testable import PulseFloatScene
import XCTest

/// 鋼琴：音按下對的鍵並升起光、爆點把整排琴鍵帶離琴身再全部放回原位、音樂停止後回到同一張安靜的琴。
@MainActor
final class PianoThemeTests: XCTestCase {
    private let width = 804, height = 310
    private let dt = 1.0 / 60
    private let silent = SpectrumFrame.silent(bandCount: 64)

    private func makeRenderer() throws -> SceneRenderer {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.setTheme(.piano, settings: SceneSettings(palette: .glacier, quality: .high, force: 1))
        return renderer
    }

    private func draw(_ renderer: SceneRenderer, _ frame: SpectrumFrame, dt: Double? = nil) throws -> SceneImage {
        try XCTUnwrap(renderer.renderOffscreen(frame: frame, dt: dt ?? self.dt, width: width, height: height))
    }

    private func music(_ index: Int, keys: [Int] = [], kick: Float = 0, drop: Float = 0, tension: Float = 0) -> SpectrumFrame {
        var features = AudioFeatures()
        features.activity = 1
        features.time = Double(index) * dt
        features.level = 0.4
        features.kick = kick
        features.drop = drop
        features.tension = tension
        let values = [Float](repeating: 0.2, count: 64)
        var notes = [Float](repeating: 0, count: 88)
        for key in keys { notes[key] = 0.9 }
        return SpectrumFrame(values: values, peaks: values, bass: 0.2, features: features, notes: notes)
    }

    /// 兩張圖在一塊區域（0...1）裡平均每個顏色通道差多少。
    private func difference(_ a: SceneImage, _ b: SceneImage, x: ClosedRange<Double>, y: ClosedRange<Double>) -> Double {
        var total = 0.0, count = 0.0, row = Int(y.lowerBound * Double(height))
        while row < Int(y.upperBound * Double(height)) {
            var column = Int(x.lowerBound * Double(width))
            while column < Int(x.upperBound * Double(width)) {
                let i = (row * width + column) * 4
                total += (0..<3).reduce(0.0) { $0 + abs(Double(a.pixels[i + $1]) - Double(b.pixels[i + $1])) }
                count += 3
                column += 1
            }
            row += 1
        }
        return total / max(1, count)
    }

    func testNotePressesItsOwnKeyOnTheSameFrameAndRaisesLightAboveIt() throws {
        let plain = try makeRenderer(), played = try makeRenderer()
        var index = 0
        while index < 40 {
            _ = try draw(plain, music(index)); _ = try draw(played, music(index))
            index += 1
        }
        // 中央 C（索引 39）是左邊數來第 24 個白鍵。
        let here = 0.42...0.47, far = 0.75...0.95, keyboard = 0.66...0.88
        var a = try draw(plain, music(index)), b = try draw(played, music(index, keys: [39]))
        XCTAssertGreaterThan(difference(a, b, x: here, y: keyboard), 8, "音出現的那一幀琴鍵就要有反應")
        XCTAssertLessThan(difference(a, b, x: far, y: keyboard), 1, "別的琴鍵不能動")
        var frames = 0
        while frames < 24 {
            index += 1
            frames += 1
            a = try draw(plain, music(index))
            b = try draw(played, music(index, keys: [39]))
        }
        XCTAssertGreaterThan(difference(a, b, x: here, y: 0.30...0.52), 8, "光升到琴弦上方")
        XCTAssertLessThan(difference(a, b, x: far, y: 0.05...0.5), 1)
    }

    func testAKeyStruckAgainWhileHeldComesUpGoesDownAndSendsANewRibbon() {
        var motion = PianoMotion(), beat = BeatField()
        let tones = PianoTones(.glacier), key = 39
        func play(_ index: Int, strike: Bool) {
            var frame = music(index, keys: [key])
            frame.strikes = [Float](repeating: 0, count: 88)
            if strike { frame.strikes[key] = 0.8 }
            beat.update(frame: frame, dt: dt)
            motion.update(beat: beat, frame: frame, tones: tones, amount: 1)
        }
        for index in 0..<30 { play(index, strike: index == 0) }
        XCTAssertEqual(motion.ribbons.filter(\.isAlive).count, 1, "一直按著只有一道光")
        XCTAssertGreaterThan(motion.keys[key].press, 0.9)
        play(30, strike: true)
        XCTAssertLessThan(motion.keys[key].press, 0.7, "再彈一次，鍵要先抬起來")
        XCTAssertEqual(motion.ribbons.filter(\.isAlive).count, 2)
        XCTAssertEqual(motion.ribbons.filter { $0.isAlive && $0.gone < 0 }.count, 1, "舊的那道光已經離開琴鍵")
        for index in 31..<40 { play(index, strike: false) }
        XCTAssertGreaterThan(motion.keys[key].press, 0.9)
        XCTAssertEqual(motion.keys[key].row, 0, "按著的鍵上方有音名")
        XCTAssertGreaterThan(motion.keys[key].name, 0.9)
    }

    func testDropLiftsEveryKeyAndPutsThemAllBack() throws {
        let plain = try makeRenderer(), dropped = try makeRenderer()
        var index = 0
        while index < 40 {
            _ = try draw(plain, music(index)); _ = try draw(dropped, music(index))
            index += 1
        }
        let keyboard = 0.68...0.90
        var a = try draw(plain, music(index, kick: 1)), b = try draw(dropped, music(index, kick: 1, drop: 1)), frames = 0
        while frames < 50 {
            index += 1
            frames += 1
            a = try draw(plain, music(index)); b = try draw(dropped, music(index))
        }
        for part in [0.08...0.3, 0.4...0.6, 0.7...0.92] { XCTAssertGreaterThan(difference(a, b, x: part, y: keyboard), 25, "0.8 秒時琴鍵都在空中") }
        while frames < 146 {
            index += 1
            frames += 1
            a = try draw(plain, music(index)); b = try draw(dropped, music(index))
        }
        XCTAssertLessThan(difference(a, b, x: 0.03...0.97, y: keyboard), 0.5, "2.43 秒時每個鍵都回到原位")
    }

    func testLightNeverSwitchesTheWholePianoInOneFrame() throws {
        let renderer = try makeRenderer(), all = 0.0...1.0
        var index = 0, last = try draw(renderer, music(0))
        func step(_ frame: SpectrumFrame) throws -> Double {
            let image = try draw(renderer, frame)
            defer { last = image; index += 1 }
            return difference(image, last, x: all, y: all)
        }
        while index < 60 { _ = try step(music(index, tension: 0.9)) }
        XCTAssertLessThan(try step(music(index)), 8, "張力忽然消失時燈要慢慢亮回來")
        while index < 120 { _ = try step(music(index)) }
        _ = try step(music(index, kick: 1, drop: 1))
        while index < 120 + 108 { _ = try step(music(index)) }
        var worst = 0.0
        while index < 120 + 156 { worst = max(worst, try step(music(index))) }
        XCTAssertLessThan(worst, 10, "最後一個鍵落下後的光要跑過鍵盤，不能整片同時亮")
    }

    func testSilenceDuringTheDropReturnsToTheSamePianoAsOpeningInSilence() throws {
        for step in [dt, 0.05] {
            let fresh = try makeRenderer(), renderer = try makeRenderer()
            let opened = try draw(fresh, silent, dt: step)
            var index = 0
            while index < 30 { _ = try draw(renderer, music(index, keys: [20, 44, 60]), dt: step); index += 1 }
            _ = try draw(renderer, music(index, keys: [44], kick: 1, drop: 1), dt: step)
            var elapsed = 0.0
            while elapsed < 3 { _ = try draw(renderer, silent, dt: step); elapsed += step }
            XCTAssertTrue(renderer.isAtRest)
            XCTAssertEqual(try draw(renderer, silent, dt: step).pixels, opened.pixels, "dt \(step)")
        }
    }

    /// 滑奏：再快的一劃也不漏掉任何一個鍵，放開後全部彈回來。
    func testAFastGlissandoStrikesEveryKey() {
        var tracker = PointerTracker(), touch = PianoTouch()
        let size = SIMD2<Float>(402, 155), motion = PianoMotion(), tones = PianoTones(.glacier)
        var struck = Set<Int>(), frame = 0
        while frame < 200 {
            if frame <= 6 { tracker.move(to: SIMD2(Float(frame) / 6 * 398 + 2, 100)) } else if frame == 7 { tracker.exit() }
            tracker.advance(dt: 1.0 / 60, size: size)
            touch.update(tracker.field, motion: motion, tones: tones, gain: 1, dt: 1.0 / 60)
            for (index, voice) in touch.voices.enumerated() where voice.press.value > 0.4 { struck.insert(index) }
            frame += 1
        }
        XCTAssertEqual(struck.count, PianoLayout.keyCount)
        XCTAssertFalse(touch.isActive)
    }
}
