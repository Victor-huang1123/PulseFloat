import PulseFloatCore
@testable import PulseFloatScene
import simd
import XCTest

/// 音訊地形專屬的測試：低頻是寬的山、高頻是細的稜線，歷史隨音訊時鐘往後退、靜音時凍結，換畫質保留大地，
/// 兩種外觀與兩種呈現方式都畫得出來，爆點的鏡頭起飛與落地都不跳。
@MainActor
final class TerrainThemeTests: XCTestCase {
    private let dt = 1.0 / 60

    override func tearDown() async throws { XCTAssertNil(GPUContext.shared?.lastError) }

    private func features(_ time: Double, activity: Float = 1) -> AudioFeatures {
        var f = AudioFeatures()
        (f.activity, f.time) = (activity, time)
        return f
    }

    private func play(_ history: inout TerrainHistory, _ values: [Float], from time: inout Double, seconds: Double, step: Double = 1.0 / 60, stamp: Float = 0) {
        let end = time + seconds
        while time < end - 1e-9 {
            time += step
            history.advance(values: values, features: features(time), dt: Float(step), stamp: stamp)
        }
    }

    private func impulse(at band: Int) -> [Float] { (0..<64).map { $0 == band ? 1 : 0 } }

    func testBassFormsBroadMountainsOnTheLeftAndTrebleFineRidgesOnTheRight() {
        func row(_ band: Int) -> [Float] {
            var history = TerrainHistory(columns: 96, rows: 64, rate: 24), time = 0.0
            play(&history, impulse(at: band), from: &time, seconds: 2)
            return (0..<96).map { history.live($0) }
        }
        let bass = row(6), treble = row(56)
        func width(_ row: [Float]) -> Int { row.filter { $0 > (row.max() ?? 0) * 0.5 }.count }
        XCTAssertGreaterThanOrEqual(width(bass), 3 * width(treble))
        XCTAssertLessThan(bass.firstIndex(of: bass.max() ?? 0) ?? 999, 24)
        XCTAssertGreaterThan(treble.firstIndex(of: treble.max() ?? 0) ?? 0, 72)
    }

    func testSlicesRecedeWithTheAudioClockAndFreezeInSilence() {
        var history = TerrainHistory(columns: 64, rows: 96, rate: 32), time = 0.0
        let quiet = [Float](repeating: 0, count: 64)
        play(&history, quiet, from: &time, seconds: 0.5)
        play(&history, [Float](repeating: 0.9, count: 64), from: &time, seconds: 0.1, stamp: 1)
        play(&history, quiet, from: &time, seconds: 0.3)
        func strongest() -> Int { (0..<96).max { history.cell(back: $0, column: 20).x < history.cell(back: $1, column: 20).x } ?? 0 }
        let first = strongest()
        XCTAssertGreaterThan(first, 3, "響亮的切片已經離開最前面")
        XCTAssertGreaterThan(history.cell(back: first, column: 20).y, 0.5, "大鼓的記號跟著那個切片")
        play(&history, quiet, from: &time, seconds: 1)
        XCTAssertEqual(Double(strongest() - first), 32, accuracy: 3, "一秒往後退一秒份的列")
        let frozen = history
        for _ in 0..<120 { history.advance(values: impulse(at: 3), features: features(time, activity: 0), dt: Float(dt), stamp: 0) }
        XCTAssertEqual(history.cells, frozen.cells)
        XCTAssertEqual(history.fraction, frozen.fraction)
    }

    func testDroppedFramesAndMalformedInputLeaveNoGapsAndNoBadValues() {
        var history = TerrainHistory(columns: 64, rows: 48, rate: 32), time = 0.0
        play(&history, [Float](repeating: 0, count: 64), from: &time, seconds: 2)
        play(&history, [Float](repeating: 1, count: 64), from: &time, seconds: 2, step: 0.1)
        for k in 0..<40 { XCTAssertGreaterThan(history.cell(back: k, column: 32).x, 0.3, "第 \(k) 列是舊的內容") }
        let inputs: [[Float]] = [[], [1], [.nan, .infinity, -.infinity, -3, 7], [Float](repeating: .nan, count: 128)]
        for values in inputs {
            play(&history, values, from: &time, seconds: 0.5)
        }
        history.advance(values: [], features: features(.nan), dt: 0.02, stamp: 0)
        history.advance(values: [], features: features(time + 1000), dt: 0.02, stamp: 0)
        history.advance(values: [], features: features(1), dt: 0.02, stamp: 0)
        XCTAssertTrue(history.cells.allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.y) })
    }

    func testChangingTheQualityKeepsTheLand() throws {
        let theme = TerrainTheme(context: try XCTUnwrap(GPUContext.shared)), audio = DemoAudio(seed: 3)
        theme.apply(SceneSettings(quality: .low))
        for _ in 0..<240 { theme.update(frame: audio.next(dt: dt), dt: dt) }
        let before = theme.history.cell(back: 30, column: 20).x
        theme.apply(SceneSettings(quality: .high))
        XCTAssertEqual(theme.history.columns, 96)
        XCTAssertGreaterThan(before, 0.1)
        let share = Int((20.0 / 63 * 95).rounded())
        XCTAssertEqual(theme.history.cell(back: 60, column: share).x, before, accuracy: 0.15)
    }

    func testBothSurfacesAndPresentationsDrawDifferentPictures() throws {
        var pictures: [[UInt8]] = []
        for surface in TerrainSurface.allCases { for presentation in ScenePresentation.allCases {
            let renderer = try XCTUnwrap(SceneRenderer()), audio = DemoAudio(seed: 11)
            renderer.setTheme(.terrain, settings: SceneSettings(presentation: presentation, terrainSurface: surface))
            for _ in 0..<150 { renderer.advance(frame: audio.next(dt: dt), dt: dt) }
            let image = try XCTUnwrap(renderer.renderOffscreen(frame: audio.next(dt: dt), dt: dt, width: 390, height: 150))
            XCTAssertGreaterThan(image.visibleRatio, 0.2, "\(surface) \(presentation)")
            pictures.append(image.pixels)
            audio.program = .silence
            for _ in 0..<200 { renderer.advance(frame: audio.next(dt: dt), dt: dt) }
            XCTAssertTrue(renderer.isAtRest, "\(surface) \(presentation)")
        } }
        XCTAssertEqual(Set(pictures).count, 4)
    }

    /// 爆點的鏡頭：張力交棒、起飛、落地都是連續的，結束那一刻剛好在原來的位置。
    func testTheFlightNeverJumpsAndLandsExactlyAtHome() {
        var beat = BeatField(), film = TerrainFilm(), frame = SpectrumFrame.silent(bandCount: 64)
        frame.features.activity = 1
        frame.features.tension = 1
        func step() { beat.update(frame: frame, dt: 1.0 / 120); film.advance(beat) }
        for _ in 0..<240 { step() }
        XCTAssertGreaterThan(film.flat, 0.9)
        let home = TerrainStand()
        // 位置與角度排成兩個向量；速度也要連續（一格的加速度很小），飛得再快都不算跳。
        func pose() -> (SIMD3<Float>, SIMD3<Float>) { let s = film.stand(home); return (SIMD3(s.x, s.height, s.depth), SIMD3(s.yaw, s.pitch, s.roll)) }
        var last = pose(), speed = (SIMD3<Float>.zero, SIMD3<Float>.zero), deepest: Float = 0, banked: Float = 0
        (frame.features.tension, frame.features.drop, frame.features.kick) = (0, 1, 1)
        for i in 0..<300 {
            step()
            frame.features.drop = 0
            // 演到一半又有新的張力：結束那一刻也不能跳。
            if i > 100 { frame.features.tension = 0.4 }
            let now = pose(), next = (now.0 - last.0, now.1 - last.1)
            XCTAssertLessThan(simd_length(next.0 - speed.0), 0.03, "第 \(i) 步的位置")
            XCTAssertLessThan(simd_length(next.1 - speed.1), 0.01, "第 \(i) 步的角度")
            (deepest, banked, last, speed) = (max(deepest, now.0.z), max(banked, abs(now.1.z)), now, next)
        }
        XCTAssertGreaterThan(deepest, 12, "真的飛進大地")
        XCTAssertGreaterThan(banked, 0.15, "轉彎時側傾")
        frame.features.tension = 0
        for _ in 0..<360 { step() }
        XCTAssertTrue(film.isSettled)
        XCTAssertEqual(film.stand(home), home)
    }
}
