import PulseFloatCore
@testable import PulseFloatScene
import simd
import XCTest

/// 直條主題的行為：鼓點的波由左往右走、起音位置判定、設定會改變畫面、壞資料不會留在狀態裡。
@MainActor
final class BarsThemeTests: XCTestCase {
    private let dt = 1.0 / 60
    private let width = 804, height = 310

    private func makeRenderer(_ settings: SceneSettings = SceneSettings(palette: .glacier)) throws -> SceneRenderer {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.setTheme(.bars, settings: settings)
        return renderer
    }

    private func frame(_ values: [Float], onset: Bool = false, active: Bool = true) -> SpectrumFrame {
        var features = AudioFeatures()
        features.activity = active ? 1 : 0
        features.bass = values.first ?? 0
        features.onsetEnvelope = onset ? 1 : 0
        features.kick = onset ? 1 : 0
        return SpectrumFrame(values: values, peaks: values, bass: features.bass, features: features)
    }

    /// 兩張圖每一欄像素差的重心（0 最左、1 最右）。
    private func changeCentre(_ a: SceneImage, _ b: SceneImage) -> Double {
        var sum = 0.0, moment = 0.0, i = 0
        while i < a.pixels.count {
            let difference = Double(abs(Int(a.pixels[i]) - Int(b.pixels[i])))
            sum += difference
            moment += difference * Double((i / 4) % a.width) / Double(a.width - 1)
            i += 1
        }
        return sum > 0 ? moment / sum : -1
    }

    func testKickWaveSweepsFromBassToTreble() throws {
        let struck = try makeRenderer(), calm = try makeRenderer()
        // 低音柱跳起、其他不動；兩邊的頻譜相同，只有一邊帶起音，差異就是波本身。
        let before = [Float](repeating: 0.3, count: 64)
        var after = before
        var index = 0
        while index < 16 { after[index] = 0.75; index += 1 }
        for renderer in [struck, calm] {
            var warm = 0
            while warm < 40 { renderer.advance(frame: frame(before), dt: dt); warm += 1 }
        }
        struck.advance(frame: frame(after, onset: true), dt: dt)
        calm.advance(frame: frame(after), dt: dt)
        var centres: [Double] = []
        for _ in 0..<3 {
            var step = 0
            while step < 7 {
                struck.advance(frame: frame(after), dt: dt)
                calm.advance(frame: frame(after), dt: dt)
                step += 1
            }
            let a = try XCTUnwrap(struck.renderOffscreen(frame: frame(after), dt: dt, width: width, height: height))
            let b = try XCTUnwrap(calm.renderOffscreen(frame: frame(after), dt: dt, width: width, height: height))
            centres.append(changeCentre(a, b))
        }
        XCTAssertGreaterThan(centres[0], 0)
        XCTAssertLessThan(centres[0], 0.45, "剛起音時波還在低音端")
        XCTAssertGreaterThan(centres[1], centres[0] + 0.08)
        XCTAssertGreaterThan(centres[2], centres[1] + 0.05, "波要一路走到高音端：\(centres)")
    }

    func testTrebleHitStartsWhereTheBarsJump() {
        // 貝斯持續很大聲時的 hi-hat：往上跳的是高音柱，波要從那裡出發。
        var values = [Float](repeating: 0.1, count: 64), index = 0
        while index < 20 { values[index] = 0.8; index += 1 }
        var locator = BarsOriginLocator()
        for _ in 0..<60 { locator.update(values, dt: Float(dt)) }
        index = 44
        while index < 64 { values[index] = 0.5; index += 1 }
        locator.update(values, dt: Float(dt))
        XCTAssertGreaterThan(locator.origin, 0.75)
    }

    func testLookSettingsChangeTheImage() throws {
        let base = SceneSettings(palette: .glacier)
        var variants = [base]
        var mirror = base; mirror.mirror = true; variants.append(mirror)
        var plain = base; plain.reflection = false; variants.append(plain)
        var gap = base; gap.barGap = 0.55; variants.append(gap)
        var vivid = base; vivid.effects = .vivid; variants.append(vivid)
        var images: [[UInt8]] = []
        for settings in variants {
            let renderer = try makeRenderer(settings), audio = DemoAudio(seed: 7)
            while audio.seconds < 2.6 { renderer.advance(frame: audio.next(dt: dt), dt: dt) }
            let image = try XCTUnwrap(renderer.renderOffscreen(frame: audio.next(dt: dt), dt: dt, width: width, height: height))
            XCTAssertFalse(images.contains(image.pixels), "設定沒有改變畫面")
            images.append(image.pixels)
        }
    }

    func testBrokenInputLeavesNoTraceInTheRestingImage() throws {
        let clean = try makeRenderer(), abused = try makeRenderer()
        let broken = [Float](repeating: .nan, count: 64), huge = [Float](repeating: .infinity, count: 64)
        for step in 0..<40 {
            abused.advance(frame: frame(step % 2 == 0 ? broken : huge, onset: step % 5 == 0), dt: step % 7 == 0 ? .nan : dt)
            abused.advance(frame: frame([Float](repeating: 0.9, count: step % 4 * 40), onset: true), dt: dt)
        }
        let silence = frame([Float](repeating: 0, count: 64), active: false)
        for _ in 0..<180 {
            clean.advance(frame: silence, dt: dt)
            abused.advance(frame: silence, dt: dt)
        }
        XCTAssertTrue(abused.isAtRest, "3 秒內要回到靜止")
        let a = try XCTUnwrap(clean.renderOffscreen(frame: silence, dt: dt, width: width, height: height))
        let b = try XCTUnwrap(abused.renderOffscreen(frame: silence, dt: dt, width: width, height: height))
        XCTAssertTrue(a.pixels == b.pixels, "靜止畫面應該和沒播過音樂時相同")
        XCTAssertGreaterThan(a.visibleRatio, 0.01)
    }

    func testDropLandsOnTheOrdinaryPicture() throws {
        // 張力收回去、爆點演完之後，都要和從來沒發生過逐像素相同。
        let plain = try makeRenderer(), relaxed = try makeRenderer(), dropped = try makeRenderer()
        let values = (0..<64).map { 0.3 + 0.4 * Float($0 % 7) / 7 }
        var step = 0
        while step < 420 {
            var tense = frame(values), burst = frame(values)
            if step < 60 { (tense.features.tension, burst.features.tension) = (1, 1) }
            if step == 60 { burst.features.drop = 1 }
            plain.advance(frame: frame(values), dt: dt)
            relaxed.advance(frame: tense, dt: dt)
            dropped.advance(frame: burst, dt: dt)
            step += 1
        }
        let images = try [plain, relaxed, dropped].map {
            try XCTUnwrap($0.renderOffscreen(frame: frame(values), dt: dt, width: width, height: height)).pixels
        }
        XCTAssertTrue(images[0] == images[1], "張力退掉之後")
        XCTAssertTrue(images[0] == images[2], "爆點落地之後")
    }

    func testBarsKeepTheirOrderWhileFlyingApart() {
        // shader 以二分搜尋找柱子：位置必須由左往右遞增。
        for amount: Float in [0.5, 1, 1.6] {
            var beat = BeatField(), drop = BarsDrop(), hit = frame([0.5])
            hit.features.drop = 1
            for step in 0..<150 {
                beat.update(frame: step == 0 ? hit : frame([0.5]), dt: dt)
                drop.update(beat, amount: amount)
                var last: Float = 0, index = 1
                while index <= 32 {
                    let x = drop.position(Float(index) / 32)
                    XCTAssertGreaterThan(x, last, "第 \(step) 幀")
                    XCTAssertLessThan(x, 1.1, "衝過頭也不能飛出視窗")
                    last = x
                    index += 1
                }
            }
            XCTAssertFalse(drop.isActive)
        }
    }

    /// 爆點之後走了 steps 幀的狀態。
    private func drop(after steps: Int) -> BarsDrop {
        var beat = BeatField(), drop = BarsDrop(), hit = frame([0.5])
        hit.features.drop = 1
        for step in 0...steps {
            beat.update(frame: step == 0 ? hit : frame([0.5]), dt: dt)
            drop.update(beat, amount: 1)
        }
        return drop
    }

    func testCrestTearsOpenFromTheCentre() {
        // 爆點的那一幀中央已經衝上去；最外側的柱子約 0.2 秒時到頂，之後都平順地收回。
        XCTAssertGreaterThan(drop(after: 0).surge(0), 0.8)
        var last = -1
        for d: Float in [0.1, 0.4, 0.7, 1] {
            let peak = (0..<30).max { drop(after: $0).surge(d) < drop(after: $1).surge(d) } ?? 0
            XCTAssertGreaterThan(peak, last, "浪頭由中央往外走")
            XCTAssertGreaterThan(drop(after: peak).surge(d), 0.85)
            last = peak
        }
        XCTAssertTrue((8...13).contains(last), "最外側在第 \(last) 幀到頂")
        XCTAssertLessThan(abs(drop(after: 90).surge(1)), 0.01)
    }

    func testCometsStartOnTheCrestAndLandOnTheirBars() {
        let start = drop(after: 0), H: Float = 155
        for index in 0..<64 {
            let side = (Float(index) + 0.5) / 32 - 1
            var comet = BarsComet(index, side: side, drop: start)
            let course = BarsComet.Course(from: SIMD2(100 * comet.origin, 24), roof: 60, to: SIMD2(100 * side, 60), height: H)
            var age: Float = 0
            while !comet.isAirborne(age) { age += 0.001 }
            comet.fly(age, course, drop: start)
            XCTAssertLessThan(simd_distance(comet.position, course.from), 2)
            while comet.isAirborne(age) {
                comet.fly(age, course, drop: start)
                XCTAssertGreaterThan(comet.position.y, 0.02 * H, "不會飛出視窗上緣")
                XCTAssertGreaterThanOrEqual(comet.trail, 0)
                age += 0.01
            }
            XCTAssertLessThan(simd_distance(comet.position, course.to), 5)
            XCTAssertNotNil(comet.landed(age))
            XCTAssertLessThan(age + 0.4, 2.2, "2.4 秒內平靜下來")
        }
    }
}
