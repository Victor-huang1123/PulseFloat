import PulseFloatCore
@testable import PulseFloatScene
import simd
import XCTest

/// 極簡點陣專屬的測試：壓力波由低音角往外走、hi-hat 的閃光、餘暉、爆點的小板都回得了家、觸碰的方形漣漪會反彈。
@MainActor
final class LedThemeTests: XCTestCase {
    private let dt = 1.0 / 60

    private func frame(low: Float, high: Float, kick: Float = 0, snap: Float = 0) -> SpectrumFrame {
        let values = (0..<64).map { $0 < 10 ? low : ($0 >= 40 ? high : Float(0.05)) }
        var f = AudioFeatures()
        (f.activity, f.kick, f.snap) = (1, kick, snap)
        return SpectrumFrame(values: values, peaks: values, bass: 0, features: f)
    }

    /// 只有 CPU 狀態的點陣。
    private struct Wall {
        var panel = LedPanel(), beat = BeatField()

        init(columns: Int = 40, rows: Int = 15) { panel.resize(columns: columns, rows: rows) }

        mutating func step(_ frame: SpectrumFrame, _ count: Int = 1, dt: Double = 1.0 / 60) {
            for _ in 0..<count {
                beat.update(frame: frame, dt: dt)
                panel.update(frame: frame, beat: beat, amount: 1)
            }
        }
        func lamp(_ column: Int, _ row: Int) -> LedLamp { panel.lamps[row * panel.columns + column] }
    }

    func testKickPushesTheLampsOutwardFromTheBassCorner() {
        var wall = Wall()
        wall.step(frame(low: 0.2, high: 0.1), 100)
        XCTAssertEqual(wall.panel.lamps.map(\.lean.x).max(), 0, "沒有打鼓就沒有燈被推起來")
        wall.step(frame(low: 0.5, high: 0.1, kick: 1))
        XCTAssertGreaterThan(wall.panel.lamps.map(\.lean.x).max() ?? 0, 0.3, "打下的那一幀就看得到")
        /// 中間一列被推得最高的那一欄。
        func crest() -> Int { (0..<40).max { wall.lamp($0, 7).lean.x < wall.lamp($1, 7).lean.x } ?? 0 }
        wall.step(frame(low: 0.2, high: 0.1), 12)
        let early = crest()
        wall.step(frame(low: 0.2, high: 0.1), 14)
        XCTAssertGreaterThan(crest(), early + 6, "波前要往高音端走")
        wall.step(.silent(bandCount: 64), 170)
        XCTAssertTrue(wall.panel.isSettled, "3 秒內全部熄滅")
        XCTAssertTrue(wall.panel.lamps.allSatisfy { $0.light.x == 0 && $0.light.y == 0 && $0.light.w == 0 && $0.lean == .zero })
    }

    /// 柱頂那顆燈用亮度表示不滿一格的高度，頻譜才會平順地升降。
    func testTheTopLampIsGradedAndLeavesAnAfterglow() {
        var wall = Wall()
        wall.step(frame(low: 0.5, high: 0), 40)
        let height = 0.5 * 0.93 * 15 as Float, top = Int(height)
        XCTAssertEqual(wall.lamp(2, top).light.x, height - Float(top), accuracy: 0.12)
        XCTAssertGreaterThan(wall.lamp(2, top - 1).light.x, 0.65)
        wall.step(frame(low: 0, high: 0), 4)
        let fading = wall.lamp(2, top - 1).light.x
        XCTAssertTrue(fading > 0.2 && fading < 0.8, "熄滅要有餘暉：\(fading)")
    }

    func testHatGlintsOnlyOnDarkLampsAboveTheTreble() {
        var wall = Wall()
        wall.step(frame(low: 0.3, high: 0.1), 100)
        wall.step(frame(low: 0.3, high: 0.3, snap: 1))
        let glints = wall.panel.lamps.indices.filter { wall.panel.lamps[$0].light.w > 0.4 }
        XCTAssertGreaterThan(glints.count, 4)
        XCTAssertTrue(glints.allSatisfy { $0 % 40 >= 13 }, "閃光在高音那一側")
    }

    func testResizingKeepsTheSpectrumWithoutGoingDark() {
        var wall = Wall()
        wall.step(frame(low: 0.7, high: 0.4), 60)
        func share() -> Float { Float(wall.panel.lamps.count { $0.light.x > 0.3 }) / Float(wall.panel.lamps.count) }
        let lit = share()
        for (columns, rows) in [(43, 16), (56, 21), (36, 14)] {
            wall.panel.resize(columns: columns, rows: rows)
            XCTAssertGreaterThan(share(), lit * 0.8, "\(columns)×\(rows) 換格數的那一幀不能變暗")
        }
    }

    /// 靜止的板子換大小：換完的第一幀就要和之後每一幀相同（熄著的燈罩也帶著顏色）。
    func testTheFirstFrameAfterAResizeIsAlreadyRight() throws {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.setTheme(.led, settings: SceneSettings())
        for (width, height) in [(804, 310), (260, 100), (900, 350)] {
            let draw = { renderer.renderOffscreen(frame: .silent(bandCount: 64), dt: self.dt, width: width, height: height) }
            XCTAssertTrue(try XCTUnwrap(draw()).pixels == XCTUnwrap(draw()).pixels, "\(width)×\(height)")
        }
    }

    func testBadInputNeverSticks() {
        var wall = Wall()
        var bad = frame(low: .nan, high: .infinity, kick: .infinity, snap: .nan)
        bad.features.activity = 1
        for step in [dt, .nan, 5, -1, dt] { wall.step(bad, dt: step) }
        XCTAssertTrue(wall.panel.lamps.allSatisfy { ($0.light.sum() + $0.lean.sum()).isFinite })
        wall.step(.silent(bandCount: 0), 2)
        wall.step(SpectrumFrame(values: [Float](repeating: 1, count: 128), peaks: [], bass: 1), 2)
        wall.panel.resize(columns: 1, rows: 1)
        wall.step(frame(low: 1, high: 1, kick: 1, snap: 1), 5)
        XCTAssertEqual(wall.panel.lamps.count, 1)
    }

    /// 張力最後只剩中央一顆；張力退掉或短片演完，都要交還整面平的牆。
    func testTensionLeavesOneLampAndEveryTileComesHome() {
        for (width, height) in [(804, 310), (1800, 700), (64, 24), (8, 4)] {
            for drops in [false, true] {
                let layout = LedLayout(width: width, height: height, scale: 2)
                var wall = Wall(columns: layout.columns, rows: layout.rows), show = LedShow(), flew = false
                func step(_ tension: Float, drop: Float = 0) {
                    var input = frame(low: 0.9, high: 0.9, kick: drop)
                    (input.features.tension, input.features.drop) = (tension, drop)
                    wall.step(input)
                    show.update(wall.beat)
                    show.arrange(layout, distance: 800)
                    show.paint(&wall.panel, amount: 1)
                    flew = flew || show.isApart
                }
                for _ in 0..<150 { step(1) }
                if layout.columns > 20 {
                    XCTAssertEqual(wall.lamp(0, 0).light.x, 0, "外圈已經熄燈")
                    XCTAssertGreaterThan(wall.lamp(layout.columns / 2, layout.rows / 2).light.x, 0.7, "最後一顆還亮著")
                }
                if drops { step(0, drop: 1) }
                for _ in 0..<180 { step(0) }
                XCTAssertEqual(flew, drops)
                XCTAssertFalse(show.isActive || show.isApart, "\(width)×\(height)")
            }
        }
    }

    /// 按一下：方形漣漪整圈同時跳到下一格，碰到牆邊彈回來，最後什麼都不剩。
    func testPressSendsASquareRippleThatBouncesBack() {
        let layout = LedLayout(width: 402, height: 155, scale: 1)
        var touch = LedTouch(), pointer = PointerField()
        func lit() -> [Float] {
            var panel = LedPanel()
            panel.resize(columns: layout.columns, rows: layout.rows)
            touch.paint(&panel, strength: 1)
            return panel.lamps.map(\.light.x)
        }
        let column = 4, row = 7
        pointer.press = layout.origin + SIMD2(Float(column) + 0.5, Float(layout.rows - row) - 0.5) * layout.pitch
        touch.update(pointer, layout: layout, scale: 1, dt: 1 / 60)
        pointer.press = nil
        for _ in 0..<6 { touch.update(pointer, layout: layout, scale: 1, dt: 1 / 60) }
        let early = lit(), at = { (x: Int, y: Int) in early[y * layout.columns + x] }
        XCTAssertGreaterThan(at(column + 3, row), 0.3)
        XCTAssertEqual(at(column + 3, row), at(column + 3, row + 3), accuracy: 1e-4, "是方的，不是圓的")
        XCTAssertEqual(at(column + 5, row), 0, "還沒走到")
        for _ in 0..<8 { touch.update(pointer, layout: layout, scale: 1, dt: 1 / 60) }
        XCTAssertGreaterThan(lit()[row * layout.columns + 2], 0.05, "左邊的牆把它彈回來")
        for _ in 0..<80 { touch.update(pointer, layout: layout, scale: 1, dt: 1 / 60) }
        XCTAssertTrue(touch.isStill)
        XCTAssertEqual(lit().max(), 0)
    }

    /// 沒有聲音時也是一塊看得見的板子：每顆圓頂有反光，面板是深色的。
    func testSilentPanelIsAVisibleObject() throws {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.setTheme(.led, settings: SceneSettings())
        let image = try XCTUnwrap(renderer.renderOffscreen(frame: .silent(bandCount: 64), dt: dt, width: 804, height: 310))
        var high = 0, low = 255
        for y in 140..<180 {
            for x in 380..<420 {
                let at = (y * image.width + x) * 4, light = Int(max(image.pixels[at], image.pixels[at + 1], image.pixels[at + 2]))
                (high, low) = (max(high, light), min(low, light))
                XCTAssertGreaterThan(image.pixels[at + 3], 240, "面板是實心的")
            }
        }
        XCTAssertGreaterThan(high, 90, "圓頂上有高光")
        XCTAssertLessThan(low, 30, "燈與燈之間是黑的")
    }
}
