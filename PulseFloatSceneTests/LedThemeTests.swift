import PulseFloatCore
@testable import PulseFloatScene
import XCTest

/// 極簡點陣專屬的測試：漣漪由低音角往外走、hi-hat 的閃光落在高音柱上方、螢光粉餘暉、任意格數與異常輸入。
@MainActor
final class LedThemeTests: XCTestCase {
    private let dt = 1.0 / 60

    private func frame(low: Float, high: Float, kick: Float = 0, snap: Float = 0) -> SpectrumFrame {
        var values = [Float](repeating: 0.05, count: 64)
        var i = 0
        while i < 64 {
            if i < 10 { values[i] = low } else if i >= 40 { values[i] = high }
            i += 1
        }
        var f = AudioFeatures()
        f.activity = 1
        f.kick = kick
        f.snap = snap
        return SpectrumFrame(values: values, peaks: values, bass: 0, features: f)
    }

    /// 只有 CPU 狀態的點陣。
    private struct Panel {
        var matrix = LedMatrix()
        var beat = BeatField()

        init(columns: Int = 51, rows: Int = 18) { matrix.resize(columns: columns, rows: rows) }

        mutating func step(_ frame: SpectrumFrame, _ count: Int = 1, dt: Double = 1.0 / 60) {
            var i = 0
            while i < count {
                beat.update(frame: frame, dt: dt)
                matrix.update(frame: frame, beat: beat, amount: 1)
                i += 1
            }
        }
    }

    func testKickSendsAPixelRippleAwayFromTheBassCorner() {
        var panel = Panel()
        panel.step(frame(low: 0.2, high: 0.1), 100)
        XCTAssertEqual(panel.matrix.cells.map(\.y).max(), 0, "沒有打鼓就沒有漣漪")
        panel.step(frame(low: 0.5, high: 0.1, kick: 1))
        /// 漣漪最亮的那一欄（取中間一列）。
        func crest() -> Int {
            let row = 9
            var best = 0
            var column = 0
            while column < panel.matrix.columns {
                if panel.matrix.cells[row * panel.matrix.columns + column].y > panel.matrix.cells[row * panel.matrix.columns + best].y { best = column }
                column += 1
            }
            return best
        }
        panel.step(frame(low: 0.2, high: 0.1), 12)
        let early = crest()
        panel.step(frame(low: 0.2, high: 0.1), 18)
        let late = crest()
        XCTAssertGreaterThan(early, 5)
        XCTAssertGreaterThan(late, early + 8, "波前要往高音端走")
        panel.step(.silent(bandCount: 64), 170)
        XCTAssertTrue(panel.matrix.isSettled, "3 秒內全部熄滅")
        XCTAssertEqual(panel.matrix.cells.map { $0.max() }.max(), 0)
    }

    /// 張力讓頻譜縮進中央的小看板；張力退掉、或爆點演完，都要交還整塊面板。
    func testTensionShrinksTheSpectrumAndTheWallAlwaysComesBack() {
        for (columns, rows) in [(50, 18), (103, 37), (3, 2), (1, 1)] {
            for drops in [false, true] {
                var matrix = LedMatrix(), beat = BeatField(), show = LedShow()
                matrix.resize(columns: columns, rows: rows)
                func step(_ tension: Float, drop: Float = 0) {
                    var input = frame(low: 0.9, high: 0.9, kick: drop)
                    (input.features.tension, input.features.drop) = (tension, drop)
                    beat.update(frame: input, dt: dt)
                    let window = show.advance(beat: beat, columns: columns, rows: rows)
                    matrix.update(frame: input, beat: beat, amount: 1, window: window)
                    show.paint(beat: beat, matrix: matrix, amount: 1)
                }
                for _ in 0..<150 { step(0.8) }
                XCTAssertTrue(show.isActive)
                if columns > 3 {
                    XCTAssertLessThan(show.window.columns, columns / 2 + 4)
                    XCTAssertEqual(matrix.cells[0].x, 0, "外圈已經熄燈")
                    XCTAssertGreaterThan(matrix.cells[show.window.bottom * columns + show.window.left].x, 0.5, "看板裡仍是頻譜")
                }
                if drops { step(0, drop: 1) }
                for _ in 0..<180 { step(0) }
                XCTAssertFalse(show.isActive)
                XCTAssertEqual(show.window, LedWindow(left: 0, bottom: 0, columns: columns, rows: rows))
            }
        }
    }

    func testResizingKeepsTheSpectrumWithoutAFlare() {
        var panel = Panel()
        panel.step(frame(low: 0.7, high: 0.4), 60)
        func litShare() -> Float { Float(panel.matrix.cells.count { $0.x > 0.5 }) / Float(panel.matrix.cells.count) }
        let lit = litShare(), hot = panel.matrix.cells.map(\.z).max() ?? 0
        for (columns, rows) in [(53, 18), (60, 20), (44, 16)] {
            panel.matrix.resize(columns: columns, rows: rows)
            XCTAssertGreaterThan(litShare(), lit * 0.8, "\(columns)×\(rows) 換格數的那一幀不能變暗")
            panel.step(frame(low: 0.7, high: 0.4))
            XCTAssertLessThanOrEqual(panel.matrix.cells.map(\.z).max() ?? 0, hot + 0.1, "音量沒變，柱頂不能突然發熱")
        }
    }

    func testHatSparklesOnlyInTheEmptyAreaAboveTheTreble() {
        var panel = Panel()
        panel.step(frame(low: 0.3, high: 0.1), 100)
        var sparkles = Set<Int>()
        var i = 0
        while i < 14 {
            panel.step(frame(low: 0.3, high: 0.3, snap: i == 0 ? 1 : 0))
            let matrix = panel.matrix
            var index = 0
            while index < matrix.cells.count {
                // 柱頂（高度 0.3）以上又特別亮的，就是閃光。
                if matrix.cells[index].z > 0.5 && Float(index / matrix.columns) > 0.3 * Float(matrix.rows) + 1 { sparkles.insert(index) }
                index += 1
            }
            i += 1
        }
        XCTAssertGreaterThan(sparkles.count, 4)
        XCTAssertTrue(sparkles.allSatisfy { $0 % panel.matrix.columns > panel.matrix.columns * 2 / 5 }, "閃光在高音那一側")
    }

    func testPhosphorPersistsAndBadInputNeverSticks() throws {
        var panel = Panel()
        panel.step(frame(low: 1, high: 0), 10)
        let index = 12 * panel.matrix.columns + 2
        XCTAssertGreaterThan(panel.matrix.cells[index].x, 0.95)
        panel.step(frame(low: 0, high: 0), 3)
        let fading = panel.matrix.cells[index].x
        XCTAssertTrue(fading > 0.2 && fading < 0.9, "熄滅要有餘暉：\(fading)")

        var bad = frame(low: .nan, high: .infinity, kick: .infinity, snap: .nan)
        bad.features.activity = 1
        for step in [dt, .nan, 5, -1, dt] { panel.step(bad, dt: step) }
        XCTAssertTrue(panel.matrix.cells.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite && $0.w.isFinite })
        // 0 與 128 個頻段、單格面板都可以。
        panel.step(.silent(bandCount: 0), 2)
        panel.step(SpectrumFrame(values: [Float](repeating: 1, count: 128), peaks: [], bass: 1), 2)
        panel.matrix.resize(columns: 1, rows: 1)
        panel.step(frame(low: 1, high: 1, kick: 1, snap: 1), 5)
        XCTAssertEqual(panel.matrix.cells.count, 1)
    }

    func testUnlitGridAndBaselineAreVisibleWhenSilent() throws {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.setTheme(.led, settings: SceneSettings())
        let image = try XCTUnwrap(renderer.renderOffscreen(frame: .silent(bandCount: 64), dt: dt, width: 804, height: 310))
        func alpha(_ x: Int, _ y: Int) -> Int { Int(image.pixels[(y * image.width + x) * 4 + 3]) }
        /// 一小塊區域的最大與最小不透明度：燈與間隙。
        func range(_ y0: Int) -> (Int, Int) {
            var high = 0, low = 255
            var y = y0
            while y < y0 + 16 {
                var x = 400
                while x < 416 { high = max(high, alpha(x, y)); low = min(low, alpha(x, y)); x += 1 }
                y += 1
            }
            return (high, low)
        }
        let grid = range(150), base = range(276)
        XCTAssertTrue(grid.0 > 20 && grid.0 < 90, "未亮的燈要淡但看得到：\(grid.0)")
        XCTAssertLessThan(grid.1, 12, "燈與燈之間是透明的")
        XCTAssertGreaterThan(base.0, grid.0 + 30, "底列留著一點電")
    }
}
