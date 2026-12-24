import PulseFloatCore
@testable import PulseFloatScene
import simd
import XCTest

/// 節日：不是自己的日子逐像素不變；聖誕的爆點停得下來；跨年沒有音樂也演完，演完回到靜止；無人機是飛過去的，不會瞬移。
@MainActor
final class SeasonTests: XCTestCase {
    private let dt = 1.0 / 60, width = 402, height = 155
    private let silent = SpectrumFrame.silent(bandCount: 64)

    private func renderer(_ theme: ThemeID) throws -> SceneRenderer {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.setTheme(theme, settings: SceneSettings())
        return renderer
    }

    private func image(_ renderer: SceneRenderer, _ frame: SpectrumFrame) throws -> SceneImage {
        try XCTUnwrap(renderer.renderOffscreen(frame: frame, dt: dt, width: width, height: height))
    }

    func testOtherDaysAreUntouchedToThePixel() throws {
        for (theme, other) in [(ThemeID.snow, Occasion.newYear(year: 2027, countdown: 3)), (.city, .christmas)] {
            let plain = try renderer(theme), dressed = try renderer(theme), audio = DemoAudio(seed: 7)
            var i = 0
            while i < 90 {
                var frame = audio.next(dt: dt)
                frame.features.drop = i == 40 ? 1 : 0
                dressed.occasion = other
                let (a, b) = (try image(plain, frame), try image(dressed, frame))
                if i % 6 == 0 { XCTAssertTrue(a.pixels == b.pixels, "\(theme) 第 \(i) 幀") }
                i += 1
            }
        }
        XCTAssertNil(GPUContext.shared?.lastError)
    }

    func testChristmasDropStopsWithinThreeSecondsOfSilence() throws {
        for leaveAt in [50, 100, 200] {
            let snow = try renderer(.snow), audio = DemoAudio(seed: 7)
            snow.occasion = .christmas
            var i = 0
            while i < 60 + leaveAt {
                var frame = audio.next(dt: dt)
                frame.features.drop = i == 60 ? 1 : 0
                if i == 60 { frame.features.kick = 1 }
                snow.advance(frame: frame, dt: dt)
                i += 1
            }
            _ = try image(snow, silent)
            i = 0
            while i < 185 { snow.advance(frame: silent, dt: dt); i += 1 }
            XCTAssertTrue(snow.isAtRest, "爆點後 \(leaveAt) 幀靜音")
            XCTAssertTrue(try image(snow, silent).pixels == image(snow, silent).pixels)
        }
        XCTAssertNil(GPUContext.shared?.lastError)
    }

    func testMidnightRunsWithoutMusicAndComesToRest() throws {
        let city = try renderer(.city)
        var countdown = 14.0
        var pictures: [Int: SceneImage] = [:]
        while countdown > -78 {
            city.occasion = .newYear(year: 2027, countdown: countdown)
            city.advance(frame: silent, dt: dt)
            if countdown < 10, countdown > -Double(CityShow.end) { XCTAssertFalse(city.isAtRest, "倒數 \(countdown)") }
            for mark in [-7, -23, -76, -77] where pictures[mark] == nil && countdown <= Double(mark) { pictures[mark] = try image(city, silent) }
            countdown -= dt
        }
        XCTAssertTrue(city.isAtRest, "煙火結束後回到靜止")
        let fire = try XCTUnwrap(pictures[-7]), year = try XCTUnwrap(pictures[-23]), after = try XCTUnwrap(pictures[-76]), later = try XCTUnwrap(pictures[-77])
        XCTAssertTrue(after.pixels == later.pixels, "結束後逐像素不動")
        XCTAssertFalse(fire.pixels == after.pixels)
        XCTAssertFalse(year.pixels == after.pixels)
        XCTAssertNil(GPUContext.shared?.lastError)
    }

    func testDronesFlyInsteadOfTeleporting() {
        var drones = CityDrones()
        while !drones.prepare(year: 2027) {}
        let size = SIMD2<Float>(402, 155), step: Float = 1 / 60
        func places(_ countdown: Double) -> [SIMD2<Float>] {
            guard let move = CityDrones.move(countdown, calm: false) else { return [] }
            return (0..<CityDrones.count).map { drones.position($0, move, at: move.t, size: size, ground: 124) }
        }
        var countdown = 62.0, before = places(countdown), largest: Float = 0
        while countdown > 0.01 {
            countdown -= Double(step)
            let now = places(countdown)
            for (a, b) in zip(before, now) { largest = max(largest, simd_distance(a, b)) }
            before = now
        }
        XCTAssertLessThan(largest, 34, "一幀之內沒有任何一架跳過去")
        XCTAssertGreaterThan(largest, 3)
    }
}
