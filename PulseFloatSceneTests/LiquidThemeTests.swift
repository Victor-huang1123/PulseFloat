import PulseFloatCore
@testable import PulseFloatScene
import XCTest
import simd

/// 液態金屬專屬的測試：大鼓讓主體膨脹、拋出並收回水珠；拍點時相鄰的液滴真的融合、靜音時分開；
/// 設定會改變畫面；壞輸入不會留在狀態裡，音樂停止後 3 秒內精確歸位。
@MainActor
final class LiquidThemeTests: XCTestCase {
    private let dt = 1.0 / 60
    private let width = 520, height = 200

    private func frame(bass: Float, onset: Bool = false, strength: Float = 1, activity: Float = 1, balance: Float = 0, time: Double = 0) -> SpectrumFrame {
        var f = AudioFeatures()
        f.bass = bass
        f.energy = bass
        f.activity = activity
        f.kick = onset ? strength : 0
        f.onsetEnvelope = onset ? 1 : 0
        f.balance = balance
        f.time = time
        let values = [Float](repeating: bass, count: 32)
        return SpectrumFrame(values: values, peaks: values, bass: bass, features: f)
    }

    func testKickSwellsTheCoreAndThrowsDropletsThatAreReabsorbed() {
        var pool = LiquidPool(), beat = BeatField()
        func step(_ frame: SpectrumFrame) {
            beat.update(frame: frame, dt: dt)
            pool.update(beat: beat, values: frame.values, amount: 1)
        }
        for _ in 0..<60 { step(frame(bass: 0.4)) }
        let before = pool.bodies[LiquidPool.main].radius
        XCTAssertTrue(pool.droplets.isEmpty, "沒有起音就不會拋水珠")
        step(frame(bass: 0.4, onset: true))
        var largest = before, thrown = 0, highest: Float = -1
        for _ in 0..<90 {
            step(frame(bass: 0.8))
            largest = max(largest, pool.bodies[LiquidPool.main].radius)
            thrown = max(thrown, pool.droplets.count)
            for drop in pool.droplets where drop.age > 0 {
                highest = max(highest, drop.position(toward: pool.bodies[drop.target].position).y + drop.radius)
            }
        }
        XCTAssertGreaterThan(largest, before * 1.08, "大鼓要讓主體明顯膨脹")
        XCTAssertEqual(thrown, 2)
        XCTAssertGreaterThan(highest, 0.30, "水珠要越過主體上方")
        XCTAssertLessThan(highest, 0.49, "不能飛出視窗")
        XCTAssertTrue(pool.droplets.isEmpty, "1.5 秒內全部被吸收")
    }

    /// 輕的只是隆起，重的才拋水珠；隆起的大小跟著強度走。
    func testReactionScalesWithTheStrengthOfTheKick() {
        func strike(_ strength: Float) -> (stretch: Float, drops: Int) {
            var pool = LiquidPool(), beat = BeatField(), stretch: Float = 0, drops = 0
            for i in 0..<60 {
                let frame = frame(bass: 0.4, onset: i == 30, strength: strength)
                beat.update(frame: frame, dt: dt)
                pool.update(beat: beat, values: frame.values, amount: 1)
                if i >= 30 { stretch = max(stretch, simd_length(pool.bodies[LiquidPool.main].wobble)); drops = max(drops, pool.droplets.count) }
            }
            return (stretch, drops)
        }
        let light = strike(0.3), middle = strike(0.5), full = strike(1)
        XCTAssertGreaterThan(light.stretch, 0.01, "輕的也要看得出來")
        XCTAssertGreaterThan(middle.stretch, light.stretch * 1.4)
        XCTAssertGreaterThan(full.stretch, middle.stretch * 1.5)
        XCTAssertEqual([light.drops, middle.drops, full.drops], [0, 0, 2])
    }

    func testBalanceTiltsThePool() {
        var pool = LiquidPool(), beat = BeatField()
        for _ in 0..<120 {
            let frame = frame(bass: 0.3, balance: 1)
            beat.update(frame: frame, dt: dt)
            pool.update(beat: beat, values: frame.values, amount: 1)
        }
        let left = pool.bodies[1], right = pool.bodies[7]
        XCTAssertGreaterThan(left.position.y - left.home.y, right.position.y - right.home.y + 0.05, "偏右時右側下沉")
    }

    func testBeatMergesNeighboursThatSeparateInSilenceAndEdgesStayClear() throws {
        let renderer = try XCTUnwrap(SceneRenderer())
        renderer.setTheme(.liquid, settings: SceneSettings(quality: .low, effects: .vivid))
        let audio = DemoAudio(seed: 7)
        // 主體與右邊第一顆液滴之間（x = −0.10、y = −0.02）。
        let gap = ((height / 2 + 4) * width + width / 2 - 20) * 4 + 3
        var merged = 0, open = 0, border: UInt8 = 0
        while audio.seconds < 4 {
            guard let image = renderer.renderOffscreen(frame: audio.next(dt: dt), dt: dt, width: width, height: height), audio.seconds > 2 else { continue }
            if image.pixels[gap] > 200 { merged += 1 } else if image.pixels[gap] < 60 { open += 1 }
            var x = 0
            while x < width {
                border = max(border, image.pixels[x * 4 + 3], image.pixels[((height - 1) * width + x) * 4 + 3])
                x += 1
            }
        }
        XCTAssertGreaterThan(merged, 15, "拍點時要融合")
        XCTAssertGreaterThan(open, 5, "拍與拍之間要分開")
        XCTAssertLessThanOrEqual(border, 2, "視窗邊緣不能露出硬邊")
        audio.program = .silence
        var settled = 0.0
        while !renderer.isAtRest, settled < 5 {
            renderer.advance(frame: audio.next(dt: dt), dt: dt)
            settled += dt
        }
        XCTAssertLessThan(settled, 3, "音樂停止後 3 秒內要收斂")
        let rest = try XCTUnwrap(renderer.renderOffscreen(frame: audio.next(dt: dt), dt: dt, width: width, height: height))
        XCTAssertLessThan(rest.pixels[gap], 20, "靜音時分開成獨立的液滴")
        XCTAssertGreaterThan(rest.visibleRatio, 0.12)
    }

    func testMalformedInputNeverStaysInTheStateAndPaletteChangesTheMetal() throws {
        var pool = LiquidPool(), beat = BeatField()
        var bad = frame(bass: .nan, onset: true, balance: .infinity, time: .nan)
        bad.values = [.nan, .infinity, -.infinity, 1]
        for step in [0, dt, 5, -1, .nan, 0.05] {
            for _ in 0..<20 {
                beat.update(frame: bad, dt: step)
                pool.update(beat: beat, values: bad.values, amount: 1.6)
            }
        }
        for body in pool.bodies {
            XCTAssertTrue(body.position.x.isFinite && body.position.y.isFinite && body.radius.isFinite && body.wobble.x.isFinite)
            XCTAssertLessThan(simd_reduce_max(simd_abs(body.position)), 1.3)
        }
        for _ in 0..<240 {
            beat.update(frame: .silent(bandCount: 4), dt: dt)
            pool.update(beat: beat, values: [0, 0, 0, 0], amount: 1.6)
        }
        XCTAssertTrue(pool.isSettled)
        for body in pool.bodies { XCTAssertEqual(body.position, body.home); XCTAssertEqual(body.radius, body.restRadius) }

        // 單色配色是無彩度的鉻，餘燼配色明顯帶色。
        func chroma(_ palette: PaletteID) throws -> Double {
            let renderer = try XCTUnwrap(SceneRenderer())
            renderer.setTheme(.liquid, settings: SceneSettings(palette: palette, quality: .low))
            let image = try XCTUnwrap(renderer.renderOffscreen(frame: .silent(bandCount: 64), dt: dt, width: width, height: height))
            var sum = 0.0, count = 0.0, i = 0
            while i < image.pixels.count {
                if image.pixels[i + 3] == 255 {
                    sum += Double(max(image.pixels[i], image.pixels[i + 1], image.pixels[i + 2])) - Double(min(image.pixels[i], image.pixels[i + 1], image.pixels[i + 2]))
                    count += 1
                }
                i += 4
            }
            return sum / max(1, count)
        }
        XCTAssertLessThan(try chroma(.mono), 16)
        XCTAssertGreaterThan(try chroma(.ember), 35)
    }

    /// 爆點：圓球、水珠、水銀繩一路都是有限而且留在視窗內的形狀，結束時每顆液滴精確回到模擬的位置。
    func testDropSceneStaysInsideTheWindowAndLandsExactlyOnThePool() {
        var pool = LiquidPool(), beat = BeatField(), scene = LiquidDrop()
        func step(tension: Float, drop: Float = 0) {
            var next = frame(bass: 0.5, onset: drop > 0)
            (next.features.tension, next.features.drop) = (tension, drop)
            beat.update(frame: next, dt: dt)
            pool.update(beat: beat, values: next.values, amount: 1.6)
            scene.update(beat: beat, amount: 1.6)
        }
        for _ in 0..<180 { step(tension: 1) }
        for index in pool.bodies.indices {
            let shown = scene.place(pool.bodies[index], index: index, beat: beat)
            XCTAssertLessThan(simd_length(shown.position) + shown.radius, 0.36, "張力滿時全部收進一顆圓球")
        }
        step(tension: 0, drop: 1)
        var widest: Float = 0
        while beat.drop.strength > 0 {
            for index in 0..<LiquidDrop.droplets {
                let drop = scene.droplet(index)
                guard drop.radius > 0 else { continue }
                widest = max(widest, abs(drop.position.x))
                XCTAssertLessThan(abs(drop.position.x) + drop.radius, 1.28)
                XCTAssertLessThan(abs(drop.position.y) + drop.radius, 0.5)
            }
            for index in 0..<scene.fingers { XCTAssertTrue(scene.finger(index) { _ in 1 }.y.isFinite) }
            step(tension: 0)
        }
        XCTAssertGreaterThan(widest, 0.9, "水珠要鋪滿整個寬度")
        for index in pool.bodies.indices {
            let body = pool.bodies[index], shown = scene.place(body, index: index, beat: beat)
            XCTAssertTrue(shown.position == body.position && shown.radius == body.radius && shown.wobble == body.wobble)
        }
        XCTAssertTrue(scene.isSettled)
        XCTAssertEqual(scene.calm, 1)
    }
}
