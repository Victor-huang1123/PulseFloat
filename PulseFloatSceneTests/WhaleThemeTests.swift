import PulseFloatCore
@testable import PulseFloatScene
import simd
import XCTest

/// 星鯨：大鼓當下尾鰭就拍、幅度跟著強度；躍身平順落地；停下來之後和一開始就安靜時是同一張畫面。
@MainActor
final class WhaleThemeTests: XCTestCase {
    private let width = 804, height = 310
    private let dt = 1.0 / 60
    private let silent = SpectrumFrame.silent(bandCount: 64)

    private func makeRenderer() throws -> SceneRenderer {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.setTheme(.whale, settings: SceneSettings(palette: .glacier, quality: .high, effects: .standard))
        return renderer
    }

    private func draw(_ renderer: SceneRenderer, _ frame: SpectrumFrame) throws -> SceneImage {
        try XCTUnwrap(renderer.renderOffscreen(frame: frame, dt: dt, width: width, height: height))
    }

    private func music(_ index: Int, kick: Float = 0, drop: Float = 0, tension: Float = 0) -> SpectrumFrame {
        var features = AudioFeatures()
        features.activity = 1
        features.time = Double(index) * dt
        features.level = 0.3
        features.kick = kick
        features.drop = drop
        features.tension = tension
        let values = [Float](repeating: 0.4, count: 64)
        return SpectrumFrame(values: values, peaks: values, bass: 0.2, features: features)
    }

    private func difference(_ a: SceneImage, _ b: SceneImage) -> Double {
        var sum = 0, i = 0
        while i < a.pixels.count { sum += abs(Int(a.pixels[i]) - Int(b.pixels[i])); i += 1 }
        return Double(sum) / Double(a.pixels.count)
    }

    func testKickStrokesTheFlukesInProportionToItsStrength() {
        func tail(_ strength: Float) -> (first: Float, travel: Float) {
            var plain = WhaleMotion(), hit = WhaleMotion(), a = BeatField(), b = BeatField(), index = 0
            var first: Float = 0, travel: Float = 0
            while index < 100 {
                let now = music(index), kicked = index == 60 ? music(index, kick: strength) : now
                a.update(frame: now, dt: dt)
                b.update(frame: kicked, dt: dt)
                plain.update(beat: a, values: now.values, amount: 1)
                hit.update(beat: b, values: now.values, amount: 1)
                let gap = simd_distance(plain.mother.tip(of: plain.mother.tail, reach: 0.16), hit.mother.tip(of: hit.mother.tail, reach: 0.16))
                if index == 60 { first = gap }
                travel = max(travel, gap)
                index += 1
            }
            return (first, travel)
        }
        let strong = tail(1), weak = tail(0.35)
        XCTAssertGreaterThan(strong.first, 0.02, "打下的那一幀尾鰭就要動")
        XCTAssertGreaterThan(strong.travel, 0.12, "重的一下是整片尾鰭的動作")
        XCTAssertGreaterThan(strong.travel, weak.travel * 3, "幅度要跟著強度")
    }

    func testBreachLandsWithoutAPop() throws {
        let renderer = try makeRenderer()
        var index = 0
        while index < 120 { renderer.advance(frame: music(index, tension: Float(index) / 120), dt: dt); index += 1 }
        let before = try draw(renderer, music(index, tension: 1))
        index += 1
        let hit = try draw(renderer, music(index, kick: 1, drop: 1))
        XCTAssertGreaterThan(difference(hit, before), 8, "爆點的那一幀就要破雲")
        var steps: [Double] = [], previous: SceneImage?, frame = 1
        while frame < 160 {
            index += 1
            if frame < 132 { renderer.advance(frame: music(index), dt: dt) } else {
                let image = try draw(renderer, music(index))
                if let previous { steps.append(difference(image, previous)) }
                previous = image
            }
            frame += 1
        }
        // 星星飛回身體時變化一路變小；任何一幀都不能比前一幀突然大很多。
        frame = 1
        while frame < steps.count {
            XCTAssertLessThan(steps[frame], steps[frame - 1] * 1.4 + 0.15, "落地時第 \(frame) 幀不能跳")
            frame += 1
        }
    }

    func testRestsOnTheSamePictureAfterAnInterruptedBreachAsWhenOpenedInSilence() throws {
        let played = try makeRenderer(), fresh = try makeRenderer()
        var index = 0
        while index < 90 { played.advance(frame: music(index, tension: Float(index) / 90), dt: dt); index += 1 }
        played.advance(frame: music(index, kick: 1, drop: 1), dt: dt)
        var frame = 0
        while frame < 30 { index += 1; played.advance(frame: music(index), dt: dt); frame += 1 }
        frame = 0
        while frame < 180 { played.advance(frame: silent, dt: dt); fresh.advance(frame: silent, dt: dt); frame += 1 }
        XCTAssertTrue(played.isAtRest, "演到一半靜音，3 秒內要停下來")
        let (a, b) = (try draw(played, silent), try draw(fresh, silent))
        XCTAssertTrue(a.pixels == b.pixels, "兩種靜止要逐像素相同")
        XCTAssertGreaterThan(a.visibleRatio, 0.4, "靜止時仍是完整的夜空、雲海與鯨")
    }
}
