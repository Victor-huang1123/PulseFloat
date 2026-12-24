import PulseFloatCore
@testable import PulseFloatScene
import simd
import XCTest

/// 祥龍：大鼓在同一幀推動頭與身體、力量由頭傳到尾；爆點準時落回游動的姿勢；中途靜音會收斂到固定的姿勢。
@MainActor
final class DragonThemeTests: XCTestCase {
    private let dt = 1.0 / 60

    /// 一直播放、第 `at` 幀打一下大鼓（可帶爆點）的動態，走到第 `count` 幀為止。
    private func run(_ count: Int, at: Int = 60, kick: Float = 0, drop: Bool = false, silentFrom: Int = .max, dt: Double = 1.0 / 60,
                     each: ((Int, DragonMotion) -> Void)? = nil) -> DragonMotion {
        var beat = BeatField(), motion = DragonMotion(), i = 0
        while i < count {
            var features = AudioFeatures()
            features.activity = 1
            features.time = Double(min(i, silentFrom)) * dt
            features.kick = i == at ? kick : 0
            features.drop = drop && i == at ? 1 : 0
            features.tension = drop && i < at ? Float(i) / Float(at) : 0
            let frame = i < silentFrom ? SpectrumFrame(values: [Float](repeating: 0.5, count: 64), peaks: [], bass: 0, features: features) : .silent(bandCount: 64)
            beat.update(frame: frame, dt: dt)
            motion.update(frame: frame, beat: beat, amount: 1)
            each?(i, motion)
            i += 1
        }
        return motion
    }

    private func gap(_ a: DragonMotion, _ b: DragonMotion, _ station: Int) -> Float {
        simd_distance(a.spine.stations[station].place, b.spine.stations[station].place)
    }

    func testKickStartsAtTheHeadOnTheHitFrameAndTravelsToTheTail() {
        let last = DragonSpine.count - 6, rear = 14
        let hit = run(61, kick: 1), calm = run(61)
        XCTAssertGreaterThan(simd_distance(hit.headPlace, calm.headPlace), 0.003, "打下的那一幀頭就要動")
        XCTAssertGreaterThan(gap(hit, calm, last), 0.015)
        XCTAssertLessThan(gap(hit, calm, rear), gap(hit, calm, last) * 0.6)
        let later = run(83, kick: 1), still = run(83)
        XCTAssertGreaterThan(gap(later, still, rear), 0.03, "0.38 秒後波走到尾巴")
        let soft = run(61, kick: 0.4)
        XCTAssertLessThan(gap(soft, calm, last), gap(hit, calm, last) * 0.5, "輕的只有輕輕一下")
    }

    func testDropRushesTheViewerAndLandsWithoutAJump() {
        var nearest: Float = 0, previous: DragonMotion?, landing: Float = 0
        _ = run(230, kick: 1, drop: true) { i, motion in
            nearest = max(nearest, motion.headPlace.z)
            if let previous, Double(i - 60) * self.dt > 2.33 {
                for station in stride(from: 0, to: DragonSpine.count, by: 8) { landing = max(landing, self.gap(previous, motion, station)) }
                landing = max(landing, simd_distance(previous.headPlace, motion.headPlace))
            }
            previous = motion
        }
        XCTAssertGreaterThan(nearest, 2, "正面衝到鏡頭前")
        XCTAssertLessThan(landing, 0.004, "接回平常的游動時，任何一處都不能跳")
    }

    /// 吼完到咬住龍珠：頭整圈都在視窗裡，臉不背對鏡頭，也不會肚子朝上。
    func testFaceStaysInViewForTheWholeLap() {
        var reach = SIMD2<Float>(0, 0), away: Float = 1, tilt: Float = 1
        _ = run(145, kick: 1, drop: true) { i, motion in
            let t = Float(Double(i - 60) * self.dt)
            guard t > 0.6, t < DragonDrop.catchTime else { return }
            let scale = 6 / (6 - motion.headPlace.z), place = SIMD2(motion.headPlace.x, motion.headPlace.y) * scale
            reach = simd_max(reach, simd_abs(place))
            away = min(away, motion.headAxes.columns.0.z)
            tilt = min(tilt, motion.headAxes.columns.1.y)
        }
        XCTAssertLessThan(reach.x, 2.05, "離左右窗框要留下鬃毛的位置")
        XCTAssertLessThan(reach.y, 0.50)
        XCTAssertGreaterThan(away, -0.25)
        XCTAssertGreaterThan(tilt, 0.3)
    }

    func testInterruptedDropSettlesIntoTheSamePoseAsOpeningInSilence() {
        for step in [1.0 / 60, 0.05] {
            let at = Int(1 / step), stop = at + Int(1.2 / step)
            let motion = run(stop + Int(3 / step), at: at, kick: 1, drop: true, silentFrom: stop, dt: step)
            XCTAssertTrue(motion.isSettled, "dt = \(step)")
            let fresh = DragonMotion()
            XCTAssertLessThan(gap(motion, fresh, 10) + gap(motion, fresh, 60) + simd_distance(motion.headPlace, fresh.headPlace), 1e-4)
        }
    }

    /// 示範音樂的靜音帶著慢慢衰減的尾巴，比一下子全部歸零更難停下來。
    func testFadingMusicComesToRest() {
        let audio = DemoAudio(seed: 9)
        var beat = BeatField(), motion = DragonMotion(), i = 0
        audio.program = .music
        while i < 180 + 200 {
            if i == 180 { audio.program = .silence }
            let frame = audio.next(dt: dt)
            beat.update(frame: frame, dt: dt)
            motion.update(frame: frame, beat: beat, amount: 1)
            i += 1
        }
        XCTAssertTrue(motion.isSettled)
    }
}
