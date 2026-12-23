import PulseFloatCore
@testable import PulseFloatScene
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
        features.onset = onset
        features.onsetEnvelope = onset ? 1 : 0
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

    func testOnsetIsPlacedWhereTheBarsJump() {
        // 貝斯持續很大聲時的 hi-hat：低頻總量高，但往上跳的是高音柱。
        var values = [Float](repeating: 0.1, count: 64), index = 0
        while index < 20 { values[index] = 0.8; index += 1 }
        var locator = BarsOnsetLocator()
        for _ in 0..<60 { locator.update(values, dt: Float(dt)) }
        index = 44
        while index < 64 { values[index] = 0.5; index += 1 }
        locator.update(values, dt: Float(dt))
        var hat = BarsPulse(age: 0, strength: 1)
        locator.resolve(&hat)
        XCTAssertLessThan(hat.kick, 0.05)
        XCTAssertGreaterThan(hat.origin, 0.7)

        for _ in 0..<60 { locator.update(values, dt: Float(dt)) }
        index = 0
        while index < 20 { values[index] = 1; index += 1 }
        locator.update(values, dt: Float(dt))
        var kick = BarsPulse(age: 0, strength: 1)
        locator.resolve(&kick)
        XCTAssertGreaterThan(kick.kick, 0.9)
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
}
