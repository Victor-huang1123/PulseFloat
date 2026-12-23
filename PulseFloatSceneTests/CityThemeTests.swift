import PulseFloatCore
@testable import PulseFloatScene
import XCTest

/// 城市煙火專屬的測試：大鼓在同一幀引爆最高的那一發、密集的鼓點不會塞滿天空而且停下後三秒內回到夜景、
/// 窗戶只在對應頻段的樓亮起來。
@MainActor
final class CityThemeTests: XCTestCase {
    private let dt = 1.0 / 60
    private let width = 520, height = 200

    private func frame(_ index: Int, kick: Float = 0, snap: Float = 0, values: [Float] = [Float](repeating: 0.4, count: 64)) -> SpectrumFrame {
        var f = AudioFeatures()
        f.activity = 1
        f.time = Double(index) * dt
        f.bass = 0.5
        f.energy = 0.5
        f.kick = kick
        f.snap = snap
        return SpectrumFrame(values: values, peaks: values, bass: 0.5, features: f)
    }

    func testKickDetonatesTheHighestShellOnTheSameFrame() throws {
        let theme = CityTheme(context: try XCTUnwrap(GPUContext.shared, "這台機器沒有 Metal 裝置"))
        theme.apply(SceneSettings())
        var i = 0
        while i < 72 { theme.update(frame: frame(i), dt: dt); i += 1 }
        XCTAssertTrue(theme.show.bursts.isEmpty, "沒有打擊時只有升空的煙火")
        let highest = try XCTUnwrap(theme.show.shells.filter { $0.progress > 0.42 }.min { $0.position.y < $1.position.y }, "平常就有煙火在路上")
        theme.update(frame: frame(i, kick: 1), dt: dt)
        let burst = try XCTUnwrap(theme.show.bursts.first, "大鼓那一幀就開花")
        XCTAssertEqual(theme.show.bursts.count, 1)
        XCTAssertEqual(burst.center.x, highest.position.x, accuracy: 3)
        XCTAssertNotNil(theme.show.jets, "重的大鼓讓地標噴花")

        let weak = CityTheme(context: try XCTUnwrap(GPUContext.shared))
        weak.apply(SceneSettings())
        i = 0
        while i < 72 { weak.update(frame: frame(i), dt: dt); i += 1 }
        weak.update(frame: frame(i, kick: 0.3), dt: dt)
        XCTAssertLessThan(try XCTUnwrap(weak.show.bursts.first).radius, burst.radius * 0.6, "輕的一下是小花")
        XCTAssertNil(weak.show.jets)
    }

    func testDenseHitsStayBoundedAndTheSkyClearsWithinThreeSeconds() throws {
        let theme = CityTheme(context: try XCTUnwrap(GPUContext.shared, "這台機器沒有 Metal 裝置"))
        theme.apply(SceneSettings(effects: .vivid))
        var i = 0
        while i < 600 {
            theme.update(frame: frame(i, kick: i % 10 == 0 ? 1 : 0, snap: i % 7 == 0 ? 1 : 0), dt: dt)
            XCTAssertLessThanOrEqual(theme.show.bursts.count, CityFireworks.burstLimit)
            XCTAssertLessThanOrEqual(theme.show.crackles.count, 5)
            i += 1
        }
        var quiet = 0
        while quiet < 180, !theme.isAtRest { theme.update(frame: .silent(bandCount: 64), dt: dt); quiet += 1 }
        XCTAssertTrue(theme.isAtRest, "停下三秒內煙火要全部熄滅")
        XCTAssertTrue(theme.show.isEmpty)
    }

    /// 張力時不再升空，爆點演完之前要補上，否則落地時是一片空的夜空；燈也要全部亮回來。
    func testLaunchesPauseForTheDropAndResumeBeforeItEnds() throws {
        let theme = CityTheme(context: try XCTUnwrap(GPUContext.shared, "這台機器沒有 Metal 裝置"))
        theme.apply(SceneSettings())
        var i = 0
        while i < 240 {
            var f = frame(i)
            f.features.tension = 0.8
            theme.update(frame: f, dt: dt)
            i += 1
        }
        XCTAssertGreaterThan(theme.drop.dark, 0.7)
        XCTAssertFalse(theme.show.shells.contains { $0.progress < 0.9 }, "張力時沒有新的煙火升空")
        var hit = frame(i, kick: 1)
        hit.features.drop = 1
        theme.update(frame: hit, dt: dt)
        XCTAssertTrue(theme.drop.isActive)
        XCTAssertEqual(theme.drop.dark, 0, "爆點那一刻起由燈光的波前接手")
        var step = 0
        while step < 150 { theme.update(frame: frame(i + step + 1), dt: dt); step += 1 }
        XCTAssertFalse(theme.drop.isStaged, "2.4 秒後完全回到平常的畫面")
        XCTAssertFalse(theme.show.shells.isEmpty, "落地時天空已經有煙火在路上")
    }

    func testWindowsLightUpOnlyWhereTheBandIsLoud() throws {
        func light(_ values: [Float]) throws -> (left: Int, right: Int) {
            let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
            renderer.setTheme(.city, settings: SceneSettings())
            var image: SceneImage?, i = 0
            while i < 8 { image = renderer.renderOffscreen(frame: frame(i, values: values), dt: dt, width: width, height: height); i += 1 }
            let shot = try XCTUnwrap(image)
            var sums = (left: 0, right: 0)
            var y = height * 55 / 100
            while y < height * 78 / 100 {
                var x = width / 10
                while x < width * 9 / 10 {
                    let p = (y * width + x) * 4, sum = Int(shot.pixels[p]) + Int(shot.pixels[p + 1]) + Int(shot.pixels[p + 2])
                    if x < width * 4 / 10 { sums.left += sum } else if x > width * 7 / 10 { sums.right += sum }
                    x += 1
                }
                y += 1
            }
            return sums
        }
        let low = try light((0..<64).map { $0 < 32 ? 0.9 : 0 }), high = try light((0..<64).map { $0 < 32 ? 0 : 0.9 })
        XCTAssertGreaterThan(Double(low.left), Double(high.left) * 1.3, "低頻亮左岸")
        XCTAssertGreaterThan(Double(high.right), Double(low.right) * 1.3, "高頻亮右岸")
    }
}
