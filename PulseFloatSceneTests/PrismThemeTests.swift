import PulseFloatCore
@testable import PulseFloatScene
import XCTest
import simd

/// 稜鏡專屬的測試：光路真的遵守 Snell 定律、大鼓的波前從玻璃一路往外走、壞輸入不會留在光譜裡。
@MainActor
final class PrismThemeTests: XCTestCase {
    private let dt = 1.0 / 60

    func testBeamFollowsSnellsLawThroughThePrism() {
        // 正面空氣 → 玻璃：sin 30° = 1.5 sin θ。
        let glass = PrismOptics.refract(simd_normalize(SIMD3(0.5, -0.866_025_4, 0)), SIMD3(0, 1, 0), 1 / 1.5)
        XCTAssertEqual(glass.x, 1 / 3, accuracy: 1e-4)

        var optics = PrismOptics()
        for yaw: Float in [-0.48, -0.36, -0.24] {
            optics.update(yaw: yaw, spread: 1.36)
            let low = optics.trace(index: PrismOptics.indices.x), middle = optics.trace(index: 1.48), high = optics.trace(index: PrismOptics.indices.y)
            XCTAssertGreaterThan(low.outside, middle.outside, "折射率越高偏折越多")
            XCTAssertGreaterThan(middle.outside, high.outside)
            XCTAssertGreaterThan(low.exit.y, high.exit.y)
            // 虛焦點在玻璃裡，兩端的光線都從出射點通過。
            for (path, angle) in [(low, optics.angles.x), (high, optics.angles.y)] {
                let ray = path.exit - optics.focus
                XCTAssertGreaterThan(ray.x, 0)
                XCTAssertEqual(atan2(ray.y, ray.x), angle, accuracy: 0.02)
            }
            XCTAssertGreaterThan(optics.angles.x - optics.angles.y, 0.45, "扇形要填滿右側")
        }
    }

    /// 爆點時稜鏡轉一整圈：白光一直落在朝向它的那一面上，轉完之後回到原本的光路，不會跳。
    func testBeamFollowsTheSpinningPrismAndReturnsToRest() {
        var rest = PrismOptics(), optics = PrismOptics()
        rest.update(yaw: -0.36, spread: 1.36)
        for step in 1..<72 {
            let roll = Float(step) / 72 * 2 * .pi
            optics.update(yaw: -0.36, spread: 1.36, roll: roll)
            let depths = optics.planes[0..<3].map { $0.x * optics.entry.x + $0.y * optics.entry.y - $0.w }
            XCTAssertEqual(depths.max() ?? 1, 0, accuracy: 1e-3, "入射點在玻璃表面（\(roll)）")
            XCTAssertTrue(optics.angles.x.isFinite && optics.angles.y.isFinite && optics.focus.x.isFinite && optics.focus.y.isFinite)
        }
        for roll: Float in [1e-4, 2 * .pi - 1e-4] {
            optics.update(yaw: -0.36, spread: 1.36, roll: roll)
            XCTAssertLessThan(simd_distance(optics.entry, rest.entry), 2e-3)
            XCTAssertLessThan(simd_distance(optics.angles, rest.angles), 5e-3)
        }

        var beat = BeatField(), drop = PrismDrop(), last: Float = 0
        for index in 0..<160 {
            var features = AudioFeatures()
            features.activity = 1
            if index == 10 { (features.kick, features.drop) = (1, 1) }
            beat.update(frame: SpectrumFrame(values: [0.4], peaks: [0.4], bass: 0.5, features: features), dt: dt)
            drop.update(beat: beat)
            if index > 150 { XCTAssertEqual(drop.roll, 0, accuracy: 1e-3) } else if index > 100 {
                // 轉角差一整圈是同一個姿勢。
                let change = abs(drop.roll - last)
                XCTAssertLessThan(min(change, abs(change - 2 * .pi)), 0.04, "收尾時不會跳（第 \(index) 幀）")
            }
            last = drop.roll
        }
        XCTAssertFalse(drop.isStaged)
    }

    func testKickWavefrontTravelsOutThroughTheFan() throws {
        let renderer = try XCTUnwrap(SceneRenderer())
        renderer.setTheme(.prism, settings: SceneSettings(palette: .glacier, quality: .medium))
        let width = 804, height = 310
        func render(_ kick: Float) throws -> [Int] {
            var features = AudioFeatures()
            features.activity = 1
            features.kick = kick
            let values = [Float](repeating: 0.12, count: 48)
            let frame = SpectrumFrame(values: values, peaks: values, bass: 0.1, features: features)
            let image = try XCTUnwrap(renderer.renderOffscreen(frame: frame, dt: dt, width: width, height: height))
            // 扇形中央三段（近、中、遠）的亮度總和，還有玻璃內部。
            return [(410, 450), (540, 580), (660, 700), (180, 220)].map { range in
                var sum = 0
                for y in 130..<200 { for x in range.0..<range.1 { sum += Int(image.pixels[(y * width + x) * 4 + 1]) } }
                return sum
            }
        }
        var calm = [Int]()
        for _ in 0..<60 { calm = try render(0) }
        var frames = [try render(1)]
        XCTAssertGreaterThan(frames[0][3], calm[3] * 11 / 10, "玻璃在打下的那一幀就要亮")
        XCTAssertLessThan(frames[0][2], calm[2] * 11 / 10, "波前還沒到遠處")
        for _ in 0..<24 { frames.append(try render(0)) }
        let peaks = (0..<3).map { zone in frames.indices.max { frames[$0][zone] < frames[$1][zone] } ?? 0 }
        XCTAssertLessThan(peaks[0], peaks[1])
        XCTAssertLessThan(peaks[1], peaks[2])
        XCTAssertGreaterThan(frames[peaks[2]][2], calm[2] * 13 / 10)
        XCTAssertLessThanOrEqual(peaks[2], 24, "0.4 秒內抵達遠端")
    }

    func testSpectrumSurvivesBadInputAndSettles() {
        var spectrum = PrismSpectrum()
        for values in [[Float.nan, .infinity, -1, 3], [], [Float](repeating: 1, count: 128)] {
            for _ in 0..<10 { spectrum.update(values: values, active: true, amount: 1.6, dt: 1 / 60) }
            XCTAssertTrue(spectrum.rays.allSatisfy { $0.data.x >= 0 && $0.data.x <= 1 && $0.data.y.isFinite && $0.data.z.isFinite })
        }
        XCTAssertFalse(spectrum.isSettled)
        for _ in 0..<150 { spectrum.update(values: [], active: false, amount: 1.6, dt: 1 / 60) }
        XCTAssertTrue(spectrum.isSettled)
        XCTAssertTrue(spectrum.rays.allSatisfy { $0.data == .zero })
    }

    /// 張力往旋轉的反方向上緊，爆點就從那個角度放開；每一次輪流換方向。
    func testPrismUnwindsFromTheAngleItWasWoundTo() {
        var beat = BeatField(), drop = PrismDrop(), directions: [Bool] = []
        for index in 0..<1200 {
            let at = index % 300, before = drop.roll
            var features = AudioFeatures()
            (features.activity, features.tension) = (1, at < 120 ? 1 : 0)
            if at == 120 { (features.kick, features.drop) = (1, 1) }
            beat.update(frame: SpectrumFrame(values: [0.4], peaks: [0.4], bass: 0.5, features: features), dt: dt)
            drop.update(beat: beat)
            guard at == 120 else { continue }
            directions.append(before > 0)
            let change = abs(drop.roll - before)
            XCTAssertLessThan(min(change, abs(change - 2 * .pi)), 0.20, "第 \(directions.count) 次")
        }
        XCTAssertEqual(directions, [directions[0], !directions[0], directions[0], !directions[0]])
    }
}
