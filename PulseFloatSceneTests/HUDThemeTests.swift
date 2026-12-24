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

    /// 大鼓：右上的拍點環在同一幀亮起；壓力波由低頻端出發，稍後才到高頻端。
    func testKickFiresTheRingAndSendsAWaveAwayFromTheLowEnd() throws {
        let struck = try makeRenderer(), calm = try makeRenderer()
        var a = ScriptedBeat(values: [Float](repeating: 0.4, count: 64)), b = a
        for _ in 0..<60 { struck.advance(frame: a.next(), dt: ScriptedBeat.dt); calm.advance(frame: b.next(), dt: ScriptedBeat.dt) }
        let hit = try image(struck, a.next(.kick)), plain = try image(calm, b.next())
        XCTAssertGreaterThan(hit.difference(plain, x: 462..<516, y: 6..<56), 6, "拍點環要在打下的那一幀就亮")
        XCTAssertLessThan(hit.difference(plain, x: 380..<440, y: 70..<120), 2, "波還沒到高頻端")
        for _ in 0..<27 { struck.advance(frame: a.next(), dt: ScriptedBeat.dt); calm.advance(frame: b.next(), dt: ScriptedBeat.dt) }
        let later = try image(struck, a.next()), still = try image(calm, b.next())
        XCTAssertGreaterThan(later.difference(still, x: 380..<440, y: 70..<120), 2, "半秒後波應該走到高頻端")
    }

    /// 速度由鼓點推算：規律的鼓點要準，亂打的時候不能硬湊出一個數字。
    func testTempoIsReadFromTheKicksOnlyWhenTheyAreRegular() {
        func tempo(_ times: [Double]) -> Int? {
            var tempo = HUDTempo(), beat = BeatField(), script = ScriptedBeat(values: [0.5]), next = 0, clock = 0.0
            while next < times.count {
                clock += ScriptedBeat.dt
                let hits = clock >= times[next]
                if hits { next += 1 }
                beat.update(frame: script.next(hits ? .kick : .none), dt: ScriptedBeat.dt)
                tempo.update(beat)
            }
            return tempo.beatsPerMinute
        }
        XCTAssertEqual(Double(tempo((1...40).map { Double($0) * 60 / 128 }) ?? 0), 128, accuracy: 1)
        XCTAssertEqual(Double(tempo((1...30).map { Double($0) * 60 / 92 }) ?? 0), 92, accuracy: 1)
        // 亂打：二十種打法裡最多容許一次碰巧。
        let fooled = (1...20).count { seed in
            var time = 0.0, random = SplitMix(seed: UInt64(seed))
            return tempo((1...60).map { _ in time += 0.2 + 0.7 * Double(random.next()); return time }) != nil
        }
        XCTAssertLessThanOrEqual(fooled, 1, "亂打不是一個速度")
    }

    /// 準線讀出來的響度量自波形：1 kHz、−12 dBFS 的正弦波在 1 kHz 讀到約 −12，在別處小很多。
    func testCrosshairMeasuresTheLoudnessOfOneBand() throws {
        let amplitude = pow(10, Float(-12) / 20), wave = (0..<SpectrumFrame.waveLength).map { SIMD2<Float>(repeating: amplitude * sin(Float($0) * 2 * .pi * 1000 / 48_000)) }
        let here = try XCTUnwrap(HUDMeters.loudness(of: wave, at: HUDLayout.position(1000)))
        XCTAssertEqual(here, -12, accuracy: 2.5)
        XCTAssertLessThan(try XCTUnwrap(HUDMeters.loudness(of: wave, at: HUDLayout.position(4000))), -45)
        XCTAssertNil(HUDMeters.loudness(of: [], at: 0.5))
        XCTAssertEqual(HUDMeters.frequency(at: HUDLayout.position(250)).0, "250")
    }

    /// 聲音突然停掉：前景立刻平了，後方仍留著剛才的頻譜往深處退；三秒內全部流走並回到靜止構圖。
    func testHistoryRecedesAfterTheSoundStops() throws {
        let renderer = try makeRenderer(), fresh = try makeRenderer()
        var beat = ScriptedBeat(values: (0..<64).map { 0.5 + 0.4 * sin(Float($0) * 0.4) })
        for _ in 0..<90 { renderer.advance(frame: beat.next(), dt: ScriptedBeat.dt) }
        let silence = SpectrumFrame.silent(bandCount: 64)
        for _ in 0..<12 { renderer.advance(frame: silence, dt: ScriptedBeat.dt) }
        let fading = try image(renderer, silence), rest = try image(fresh, silence)
        let plot = (x: 120..<400, y: 40..<130)
        XCTAssertGreaterThan(fading.difference(rest, x: plot.x, y: plot.y), 1, "歷史曲線應該還在")
        for _ in 0..<170 { renderer.advance(frame: silence, dt: ScriptedBeat.dt) }
        XCTAssertTrue(renderer.isAtRest, "靜音 3 秒內要收斂")
        XCTAssertTrue(try image(renderer, silence).pixels == image(fresh, silence).pixels)
    }

    /// 爆點演完的那一刻鏡頭停在第二台儀表前、換回平常的那一台：前後兩幀的差別不能比平常的一幀大。
    func testTheFlightLandsWithoutAJump() throws {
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
        XCTAssertGreaterThan(steps[0..<20].max() ?? 0, 5, "爆點要真的飛出去")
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
