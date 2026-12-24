import PulseFloatCore
@testable import PulseFloatScene
import XCTest

/// 粒子球：形狀的巡迴、坍縮與回家，以及每種材質在深色與淺色桌布上都看得到。
@MainActor
final class ParticleSphereThemeTests: XCTestCase {
    private let dt = 1.0 / 60

    override func tearDown() async throws { XCTAssertNil(GPUContext.shared?.lastError) }

    private func frame(tension: Float = 0) -> SpectrumFrame {
        var frame = SpectrumFrame.silent(bandCount: 64)
        frame = SpectrumFrame(values: [Float](repeating: 0.5, count: 64), peaks: frame.peaks, bass: 0.5, features: frame.features, wave: [])
        (frame.features.activity, frame.features.energy, frame.features.tension) = (1, 0.5, tension)
        return frame
    }

    /// 每半秒一下大鼓。
    private func play(_ motion: inout ParticleSphereMotion, _ beat: inout BeatField, seconds: Double, tension: Float = 0, each: (ParticleSphereMotion) -> Void = { _ in }) {
        for i in 0..<Int(seconds / dt) {
            var next = frame(tension: tension)
            if i % 30 == 0 { next.features.kick = 1 }
            beat.update(frame: next, dt: dt)
            motion.update(beat, frame: next)
            each(motion)
        }
    }

    private func rest(_ motion: inout ParticleSphereMotion, _ beat: inout BeatField, seconds: Double) {
        for _ in 0..<Int((seconds / dt).rounded()) {
            beat.update(frame: .silent(bandCount: 64), dt: dt)
            motion.update(beat, frame: .silent(bandCount: 64))
        }
    }

    func testTheTourVisitsEveryShapeAboutEveryEightBars() {
        var motion = ParticleSphereMotion(), beat = BeatField(), seen: [ParticleSphereMotion.Shape] = [.sphere], longest: Float = 0, flying: Float = 0
        play(&motion, &beat, seconds: 125) { now in
            if now.to != seen.last { seen.append(now.to) }
            flying = now.isFlying ? flying + Float(self.dt) : 0
            longest = max(longest, flying)
        }
        XCTAssertEqual(Set(seen).count, ParticleSphereMotion.Shape.allCases.count, "\(seen)")
        XCTAssertLessThan(seen.count, 12, "不能一直換")
        XCTAssertLessThan(longest, 2.6, "飛行約兩秒")
    }

    func testSilenceBringsAnyShapeHomeWithinThreeSeconds() {
        // 從飛行的每個階段、每個形狀按下暫停。
        for start in stride(from: 6.0, through: 40, by: 0.7) {
            var motion = ParticleSphereMotion(), beat = BeatField()
            play(&motion, &beat, seconds: start)
            rest(&motion, &beat, seconds: 3)
            XCTAssertTrue(motion.isSettled && motion.to == .sphere, "\(start) 秒")
        }
    }

    func testDropLandsOnANewShapeAndTensionAloneLeavesNothing() {
        var motion = ParticleSphereMotion(), beat = BeatField()
        play(&motion, &beat, seconds: 3)
        play(&motion, &beat, seconds: 2, tension: 1)
        XCTAssertGreaterThan(motion.pull, 0.95, "收成一個點")
        play(&motion, &beat, seconds: 3)
        XCTAssertEqual(motion.pull, 0)

        let before = motion.to
        var hit = frame()
        (hit.features.kick, hit.features.drop) = (1, 1)
        beat.update(frame: hit, dt: dt)
        motion.update(beat, frame: hit)
        XCTAssertNotEqual(motion.to, before)
        XCTAssertFalse(motion.isFlying)
        XCTAssertEqual(motion.pull, 0)
    }

    func testEveryStyleReadsOnDarkAndLightDesktops() throws {
        for style in SculptureStyle.allCases {
            let renderer = try XCTUnwrap(SceneRenderer())
            renderer.setTheme(.particleSphere, settings: SceneSettings(style: style, palette: .glacier))
            let image = try XCTUnwrap(renderer.renderOffscreen(frame: .silent(bandCount: 64), dt: dt, width: 520, height: 200))
            // 淺色桌布上的對比：c + (1 − a) × 桌布 和桌布差多少，取最明顯的一成像素。
            var dark: [Int] = [], light: [Int] = [], i = 0
            while i + 3 < image.pixels.count {
                let color = [Int(image.pixels[i]), Int(image.pixels[i + 1]), Int(image.pixels[i + 2])], clear = 255 - Int(image.pixels[i + 3])
                dark.append(color.max() ?? 0)
                light.append(color.map { abs($0 + clear * 228 / 255 - 228) }.max() ?? 0)
                i += 4
            }
            dark.sort(); light.sort()
            XCTAssertGreaterThan(dark[dark.count * 92 / 100], 90, "\(style) 深色桌布")
            XCTAssertGreaterThan(light[light.count * 92 / 100], 45, "\(style) 淺色桌布")
        }
    }

    func testUniformsMatchTheShaderLayout() {
        XCTAssertEqual(MemoryLayout<ParticleSphereUniforms>.stride, 64 + 16 * (4 + 5 + 3 + 5 + 12 + 12 + 1 + 12 + 4))
        XCTAssertEqual(MemoryLayout<ParticleSphereResolve>.stride, 48)
        for quality in RenderQuality.allCases { XCTAssertEqual(ParticleSphereTheme.particleCount(quality) % 64, 0) }
    }
}
