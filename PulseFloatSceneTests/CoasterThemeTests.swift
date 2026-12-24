import PulseFloatCore
@testable import PulseFloatScene
import simd
import XCTest

/// 雲霄飛車：俯衝沿著同一條軌道連續前進並準時回到全景、列車不會停在坡上、打烊後 3 秒內停妥。
@MainActor
final class CoasterThemeTests: XCTestCase {
    private let track = CoasterTrack.shared

    private func play(_ motion: inout CoasterMotion, _ beat: inout BeatField, seconds: Double, dt: Double = 1.0 / 60, active: Bool, from start: Double = 0,
                      drop: Bool = false, each: (CoasterMotion) -> Void = { _ in }) {
        for i in 0..<Int((seconds / dt).rounded()) {
            var features = AudioFeatures()
            features.activity = active ? 1 : 0
            features.time = start + (active ? Double(i) * dt : 0)
            if drop, i == 0 { (features.kick, features.drop) = (1, 1) }
            let frame = active ? SpectrumFrame(values: [Float](repeating: 0.5, count: 64), peaks: [], bass: 0.5, features: features) : .silent(bandCount: 64)
            beat.update(frame: frame, dt: dt)
            motion.update(frame: frame, beat: beat)
            each(motion)
        }
    }

    /// 命中的那一幀已經翻過坡頂；之後只往前不倒退、鏡頭不瞬移，2.35 秒剛好停在全景。
    func testRideIsContinuousAndLandsOnTheWideShot() {
        XCTAssertGreaterThan(CoasterRide.distance(0, track), track.marks.crest + 0.5)
        var age: Float = 0, last = CoasterRide.distance(0, track), eye = CoasterRide.riding(0, track, amount: 1).eye
        while age < 2.4 {
            age += 1 / 120
            let s = CoasterRide.distance(age, track), shot = CoasterRide.riding(age, track, amount: 1)
            XCTAssertGreaterThan(s, last, "\(age) 秒時倒退")
            XCTAssertLessThan(simd_distance(shot.eye, eye), 0.9, "\(age) 秒時鏡頭跳了一下")
            XCTAssertGreaterThan(shot.eye.y, 0.1, "鏡頭不能鑽進水裡")
            (last, eye) = (s, shot.eye)
        }
        let landed = CoasterRide.riding(CoasterRide.land, track, amount: 1)
        XCTAssertLessThan(simd_distance(landed.eye, CoasterRide.wide.eye), 1e-3)
        XCTAssertEqual(landed.lens, CoasterRide.wide.lens, accuracy: 1e-4)
        // 真的從摩天輪中央的圓孔穿過去。
        let hub = track.at(track.marks.hub).position - CoasterTrack.wheelCenter
        XCTAssertLessThan(simd_length(hub), CoasterTrack.hubRadius * 0.6)
    }

    /// 上車與下車都接在正在漂的全景上：弱張力不離開全景，張力開始、退掉與大場面結束的那一幀鏡頭都不跳。
    func testCameraLeavesAndReturnsToTheDriftingWideShot() {
        let start = CoasterRide.strolling(0.8)
        for tension in [0, 0.05, 0.2] as [Float] {
            XCTAssertEqual(simd_distance(CoasterRide.climbing(tension, track, from: start).eye, start.eye), 0, "弱張力 \(tension)")
        }
        XCTAssertLessThan(simd_distance(CoasterRide.climbing(0.23, track, from: start).eye, start.eye), 0.05)
        let landed = CoasterRide.riding(CoasterRide.land, track, amount: 1, to: start)
        XCTAssertLessThan(simd_distance(landed.eye, start.eye), 1e-3)
        XCTAssertLessThan(simd_distance(landed.forward, start.forward), 1e-3)
        XCTAssertEqual(CoasterRide.arriving(CoasterRide.land), 0, "另一列車已經進站")
    }

    /// 大場面還沒演完就又有張力：先演完，鏡頭再由全景上車。
    func testTensionDuringTheSceneWaitsForTheEnd() {
        var motion = CoasterMotion(), beat = BeatField(), last: Float = 0
        for i in 0..<180 {
            var features = AudioFeatures()
            features.activity = 1
            if i == 0 { (features.kick, features.drop) = (1, 1) } else { features.tension = 0.6 }
            let frame = SpectrumFrame(values: [], peaks: [], bass: 0, features: features)
            beat.update(frame: frame, dt: 1.0 / 60)
            motion.update(frame: frame, beat: beat)
            if beat.drop.strength > 0 { XCTAssertEqual(motion.tension, 0) }
            XCTAssertLessThan(motion.tension - last, 0.03)
            last = motion.tension
        }
        XCTAssertGreaterThan(last, 0.5)
    }

    /// 低處比高處快、任何地方都不會自己停下來，兩列車一直輪流跑。
    func testTrainFollowsGravityAndKeepsRunning() {
        var motion = CoasterMotion(), beat = BeatField(), slowest = Float.infinity, laps = 0, before = motion.running
        var valley: Float = 0, crest: Float = 0
        play(&motion, &beat, seconds: 70, active: true) { now in
            if now.running > self.track.marks.foot + 0.5, now.running < self.track.length - 1 { slowest = min(slowest, now.speed) }
            if abs(now.running - self.track.marks.valley) < 0.3 { valley = now.speed }
            if abs(now.running - self.track.marks.crest) < 0.3 { crest = now.speed }
            if before - now.running > self.track.length / 2 { laps += 1 }
            before = now.running
        }
        XCTAssertGreaterThan(slowest, 0.8)
        XCTAssertGreaterThan(valley, crest * 2.5)
        XCTAssertGreaterThan(laps, 1)
    }

    /// 不論車在哪裡、是不是剛好在俯衝中途，音樂停了 3 秒內都停妥，而且不會停在坡中間。
    func testClosingTimeParksEveryTrainWithinThreeSeconds() {
        for (seconds, drop, dt) in [(3.0, false, 1.0 / 60), (7.5, false, 0.05), (12.2, false, 1.0 / 60), (0.05, true, 0.05), (1.2, true, 1.0 / 60)] {
            var motion = CoasterMotion(), beat = BeatField()
            play(&motion, &beat, seconds: 1, active: true)
            play(&motion, &beat, seconds: seconds, active: true, from: 1, drop: drop)
            play(&motion, &beat, seconds: 3, dt: dt, active: false)
            XCTAssertTrue(motion.isAtRest, "播放 \(seconds) 秒後沒有停妥")
            let onChain = motion.running >= track.marks.foot && motion.running <= track.marks.crest
            if !onChain { XCTAssertLessThan(abs(track.at(motion.running).forward.y), 0.2) }
        }
    }
}
