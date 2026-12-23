import PulseFloatCore
@testable import PulseFloatScene
import XCTest

/// 雷雲專屬的測試：重的大鼓在同一幀劈到地面而輕的留在雲裡、密集的鼓點不會變成一片閃電、
/// 爆點五道齊下，而且中途靜音也在三秒內收斂。
@MainActor
final class StormThemeTests: XCTestCase {
    private let dt = 1.0 / 60

    private func frame(_ index: Int, kick: Float = 0, snap: Float = 0, drop: Float = 0, tension: Float = 0) -> SpectrumFrame {
        var f = AudioFeatures()
        f.activity = 1
        f.time = Double(index) * dt
        f.bass = 0.5
        f.energy = 0.5
        f.kick = kick
        f.snap = snap
        f.drop = drop
        f.tension = tension
        let values = [Float](repeating: 0.4, count: 64)
        return SpectrumFrame(values: values, peaks: values, bass: 0.5, features: f)
    }

    private func makeTheme(_ effects: EffectLevel = .standard) throws -> StormTheme {
        let theme = StormTheme(context: try XCTUnwrap(GPUContext.shared, "這台機器沒有 Metal 裝置"))
        theme.apply(SceneSettings(effects: effects))
        return theme
    }

    func testStrongKickStrikesTheGroundOnTheSameFrameAndNeverTwiceAtTheSamePlace() throws {
        let theme = try makeTheme()
        theme.update(frame: frame(0, kick: 0.3), dt: dt)
        XCTAssertEqual(theme.strikes.map(\.kind), [.cloud], "輕的一下悶在雲裡")
        var places: [Float] = [], i = 1
        while i < 400 {
            let hit = i % 40 == 0
            theme.update(frame: frame(i, kick: hit ? 1 : 0), dt: dt)
            if hit {
                let bolt = try XCTUnwrap(theme.strikes.last { $0.kind == .ground }, "重的大鼓那一幀就落地")
                XCTAssertEqual(bolt.age, 0)
                XCTAssertGreaterThan(bolt.glow, 0.9, "打下的那一幀最亮")
                if let last = places.last { XCTAssertGreaterThan(abs(bolt.place.x - last), 0.3) }
                places.append(bolt.place.x)
            }
            i += 1
        }
        XCTAssertEqual(places.count, 9)
    }

    func testDenseHitsKeepMostFlashesInsideTheCloud() throws {
        let theme = try makeTheme(.vivid)
        var grounded = 0, i = 0
        while i < 600 {
            theme.update(frame: frame(i, kick: i % 10 == 0 ? 1 : 0, snap: i % 7 == 0 ? 1 : 0), dt: dt)
            if theme.strikes.contains(where: { $0.kind == .ground && $0.age == 0 }) { grounded += 1 }
            XCTAssertLessThanOrEqual(theme.strikes.count, StormTheme.strikeLimit)
            i += 1
        }
        XCTAssertLessThanOrEqual(grounded, 24, "每秒最多兩道多一點落地")
        XCTAssertGreaterThanOrEqual(grounded, 16)
    }

    func testDropStrikesFiveTimesAndConvergesWhenTheMusicStopsHalfway() throws {
        let theme = try makeTheme()
        var i = 0
        while i < 120 { theme.update(frame: frame(i, tension: Float(i) / 120), dt: dt); i += 1 }
        theme.update(frame: frame(i, kick: 1, drop: 1), dt: dt)
        XCTAssertEqual(theme.strikes.filter { $0.kind == .ground }.count, StormDrop.boltCount)
        XCTAssertEqual(theme.drop.speed, 0, "雨停在半空")
        while i < 150 { theme.update(frame: frame(i), dt: dt); i += 1 }
        XCTAssertGreaterThan(theme.drop.hole, 0.1, "雲開了一個洞")
        var quiet = 0
        while quiet < 60, !theme.isAtRest { theme.update(frame: .silent(bandCount: 64), dt: 0.05); quiet += 1 }
        XCTAssertTrue(theme.isAtRest, "停下三秒內要收斂")
        XCTAssertEqual(theme.drop.hole, 0)
        XCTAssertEqual(theme.rain, 0)
    }
}
