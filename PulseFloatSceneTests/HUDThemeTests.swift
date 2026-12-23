import PulseFloatCore
@testable import PulseFloatScene
import XCTest

@MainActor
final class HUDThemeTests: XCTestCase {
    private let width = 520, height = 200

    private func makeRenderer(_ settings: SceneSettings = SceneSettings()) throws -> SceneRenderer {
        let renderer = try XCTUnwrap(SceneRenderer())
        // 這組測試用 1 倍解析度，座標就是 pt。
        renderer.contentScale = 1
        renderer.setTheme(.hud, settings: settings)
        return renderer
    }

    private func image(_ renderer: SceneRenderer, _ frame: SpectrumFrame) throws -> SceneImage {
        try XCTUnwrap(renderer.renderOffscreen(frame: frame, dt: ScriptedBeat.dt, width: width, height: height))
    }

    /// 大鼓從左下（低頻端）送出光包：先亮左邊的走線，之後才亮上方靠近儀表的走線。
    func testKickDispatchesPacketsFromTheLowEnd() throws {
        let struck = try makeRenderer(), calm = try makeRenderer()
        var a = ScriptedBeat(values: [Float](repeating: 0.4, count: 64)), b = a
        // 版面在第一次繪製時才建立。
        for _ in 0..<60 { _ = try image(struck, a.next()); _ = try image(calm, b.next()) }
        func compare(after frames: Int, _ first: ScriptedBeat.Hit) throws -> (left: Double, top: Double) {
            struck.advance(frame: a.next(first), dt: ScriptedBeat.dt)
            calm.advance(frame: b.next(), dt: ScriptedBeat.dt)
            for _ in 0..<frames { struck.advance(frame: a.next(), dt: ScriptedBeat.dt); calm.advance(frame: b.next(), dt: ScriptedBeat.dt) }
            let x = try image(struck, a.next()), y = try image(calm, b.next())
            return (x.difference(y, x: 4..<22, y: 80..<196), x.difference(y, x: 260..<440, y: 2..<12))
        }
        let early = try compare(after: 4, .kick)
        XCTAssertGreaterThan(early.left, 5, "左側走線應該亮起")
        XCTAssertLessThan(early.top, 0.5, "光包還沒到上方")
        let later = try compare(after: 22, .none)
        XCTAssertGreaterThan(later.top, 2, "光包應該跑到上方走線")
    }

    /// 聲音突然停掉：前景立刻平了，後方仍留著剛才的頻譜往深處退；三秒內全部流走並回到靜止構圖。
    func testHistoryRecedesAfterTheSoundStops() throws {
        let renderer = try makeRenderer(), fresh = try makeRenderer()
        var beat = ScriptedBeat(values: (0..<64).map { 0.5 + 0.4 * sin(Float($0) * 0.4) })
        for _ in 0..<90 { renderer.advance(frame: beat.next(), dt: ScriptedBeat.dt) }
        let silence = SpectrumFrame.silent(bandCount: 64)
        for _ in 0..<12 { renderer.advance(frame: silence, dt: ScriptedBeat.dt) }
        let fading = try image(renderer, silence), rest = try image(fresh, silence)
        let plot = (x: 120..<400, y: 50..<150)
        XCTAssertGreaterThan(fading.difference(rest, x: plot.x, y: plot.y), 1, "歷史曲線應該還在")
        for _ in 0..<170 { renderer.advance(frame: silence, dt: ScriptedBeat.dt) }
        XCTAssertTrue(renderer.isAtRest, "靜音 3 秒內要收斂")
        XCTAssertTrue(try image(renderer, silence).pixels == image(fresh, silence).pixels)
    }

    /// 爆點演完的那一刻由貼圖換回直接繪製：前後兩幀的差別不能比平常的一幀大，三片玻璃才是真的歸位。
    func testExplodedLayersDockWithoutAJump() throws {
        let renderer = try makeRenderer()
        var beat = ScriptedBeat(values: [Float](repeating: 0.4, count: 64))
        for _ in 0..<90 { _ = try image(renderer, beat.next()) }
        var hit = beat.next(.kick)
        hit.features.drop = 1
        var last = try image(renderer, hit), steps: [Double] = []
        for _ in 0..<150 {
            let next = try image(renderer, beat.next())
            steps.append(next.difference(last, x: 0..<width, y: 0..<height))
            last = next
        }
        let swap = Int(HUDMotion.end / Float(ScriptedBeat.dt))
        XCTAssertGreaterThan(steps[0..<20].max() ?? 0, 5, "爆點要真的拉開")
        XCTAssertLessThan(steps[(swap - 3)...(swap + 2)].max() ?? 99, (steps[(swap + 3)...].max() ?? 0) + 0.4)
    }

    func testPaletteAndEffectLevelChangeTheImageAndBadInputLeavesNoTrace() throws {
        func shot(_ settings: SceneSettings) throws -> SceneImage {
            let renderer = try makeRenderer(settings)
            var beat = ScriptedBeat(values: [Float](repeating: 0.5, count: 64))
            var broken = beat.next(.kick)
            broken.values = [.nan, .infinity]
            broken.peaks = []
            broken.features.bass = .nan
            for _ in 0..<5 { _ = renderer.renderOffscreen(frame: broken, dt: 0.05, width: width, height: height) }
            for i in 0..<130 { _ = try image(renderer, beat.next(i == 124 ? .kick : .none)) }
            return try image(renderer, beat.next())
        }
        let base = try shot(SceneSettings(palette: .glacier))
        XCTAssertGreaterThan(base.visibleRatio, 0.2)
        XCTAssertGreaterThan(base.difference(try shot(SceneSettings(palette: .ember)), x: 0..<width, y: 0..<height), 3)
        XCTAssertGreaterThan(base.difference(try shot(SceneSettings(palette: .glacier, effects: .vivid)), x: 0..<width, y: 0..<height), 0.3)
    }
}
