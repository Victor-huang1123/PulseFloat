import PulseFloatCore
@testable import PulseFloatScene
import XCTest
import simd

/// 磁流體專屬的測試：大鼓當幀就從中央竄起並往外傳、小鼓只在高頻半邊長出細針；
/// 最激烈的時候也不碰到視窗邊緣，音樂停止後 3 秒內回到完整的鏡面。
@MainActor
final class FerroThemeTests: XCTestCase {
    private let dt = 1.0 / 60

    private func frame(level: Float = 0, kick: Float = 0, snap: Float = 0, activity: Float = 1) -> SpectrumFrame {
        var f = AudioFeatures()
        f.activity = activity
        f.kick = kick
        f.snap = snap
        let values = [Float](repeating: level, count: 32)
        return SpectrumFrame(values: values, peaks: values, bass: level, features: f)
    }

    /// x 落在範圍內的尖刺最高多高。
    private func tallest(_ field: FerroField, _ range: ClosedRange<Float>) -> Float {
        field.sites.filter { range.contains($0.body.x) }.map(\.body.z).max() ?? 0
    }

    func testKickEruptsFromTheCentreOnTheHitFrameThenTravelsOutwardsAndRelaxes() {
        var field = FerroField(), beat = BeatField()
        func step(_ frame: SpectrumFrame) {
            beat.update(frame: frame, dt: dt)
            field.update(beat: beat, values: frame.values, amount: 1)
        }
        for _ in 0..<60 { step(frame()) }
        let calm = tallest(field, -0.2...0.2), edge = tallest(field, 0.8...1.1)
        step(frame(kick: 1))
        XCTAssertGreaterThan(tallest(field, -0.2...0.2), calm + 0.15, "打下的那一幀就要看得到")
        XCTAssertLessThan(tallest(field, 0.8...1.1), edge + 0.01, "波還沒傳到外側")
        var outer: Float = 0
        for _ in 0..<18 {
            step(frame())
            outer = max(outer, tallest(field, 0.8...1.1))
        }
        XCTAssertGreaterThan(outer, edge + 0.03, "0.3 秒內波要傳到外側")
        for _ in 0..<24 { step(frame()) }
        XCTAssertLessThan(tallest(field, -0.2...0.2), calm + 0.05, "0.7 秒後回到平靜")
    }

    func testSnareGrowsNeedlesOnlyInTheTrebleHalfAndBadInputDoesNotStick() {
        var field = FerroField(), beat = BeatField()
        func step(_ frame: SpectrumFrame) {
            beat.update(frame: frame, dt: dt)
            field.update(beat: beat, values: frame.values, amount: 1)
        }
        for _ in 0..<30 { step(frame()) }
        let left = tallest(field, -1.2...0), right = tallest(field, 0.1...1.2)
        step(frame(snap: 1))
        step(frame())
        XCTAssertGreaterThan(tallest(field, 0.1...1.2), right + 0.08)
        XCTAssertLessThan(tallest(field, -1.2...0), left + 0.02)
        step(frame(level: .nan, kick: .infinity))
        step(SpectrumFrame(values: [], peaks: [], bass: 0))
        for _ in 0..<180 { step(frame(activity: 0)) }
        XCTAssertTrue(field.isSettled)
        XCTAssertTrue(field.sites.allSatisfy { $0.body.z == 0 && $0.tip.y == 0 })
    }

    func testLoudMusicStaysInsideTheWindowAndSilenceLeavesTheMirror() throws {
        let width = 402, height = 155
        let renderer = try XCTUnwrap(SceneRenderer())
        renderer.setTheme(.ferro, settings: SceneSettings(quality: .low, effects: .vivid))
        var border: UInt8 = 0, count = 0
        while count < 60 {
            let sound = frame(level: 1, kick: count % 10 == 0 ? 1 : 0, snap: count % 6 == 0 ? 1 : 0)
            let image = try XCTUnwrap(renderer.renderOffscreen(frame: sound, dt: dt, width: width, height: height))
            for x in 0..<width { border = max(border, image.pixels[x * 4 + 3], image.pixels[((height - 1) * width + x) * 4 + 3]) }
            for y in 0..<height { border = max(border, image.pixels[y * width * 4 + 3], image.pixels[(y * width + width - 1) * 4 + 3]) }
            count += 1
        }
        XCTAssertLessThanOrEqual(border, 3, "視窗邊緣不能露出硬邊")
        var settled = 0.0
        while !renderer.isAtRest, settled < 5 {
            renderer.advance(frame: frame(activity: 0), dt: dt)
            settled += dt
        }
        XCTAssertLessThan(settled, 3)
        let rest = try XCTUnwrap(renderer.renderOffscreen(frame: frame(activity: 0), dt: dt, width: width, height: height))
        let centre = (height * 7 / 10 * width + width / 2) * 4 + 3
        XCTAssertEqual(rest.pixels[centre], 255, "靜止時池子是完整的鏡面")
    }
}
