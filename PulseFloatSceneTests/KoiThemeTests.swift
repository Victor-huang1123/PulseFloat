import PulseFloatCore
@testable import PulseFloatScene
import simd
import XCTest

/// 錦鯉池專屬的測試：落水驚動附近的魚、化龍的來回，以及大場面被打斷後仍回到同一張靜止的畫面。
@MainActor
final class KoiThemeTests: XCTestCase {
    private let dt = 1.0 / 60

    private func frame(level: Float, kick: Float = 0, drop: Float = 0, tension: Float = 0, activity: Float = 1) -> SpectrumFrame {
        var f = AudioFeatures()
        f.bass = level
        f.energy = level
        f.activity = activity
        f.kick = kick
        f.drop = drop
        f.tension = tension
        let values = [Float](repeating: level, count: 32)
        return SpectrumFrame(values: values, peaks: values, bass: level, features: f)
    }

    func testAStrongDropOfLightStartlesOnlyTheFishNearby() {
        func speedAfter(_ strength: Float, distance: Float) -> Float {
            var beat = BeatField(), school = KoiSchool()
            for _ in 0..<60 {
                beat.update(frame: frame(level: 0.4), dt: dt)
                school.update(beat, awake: true, heroPath: nil)
            }
            let before = school.fish[0].speed
            beat.update(frame: frame(level: 0.4, kick: strength), dt: dt)
            school.lastDrop = school.fish[0].position + SIMD2(0, distance)
            school.update(beat, awake: true, heroPath: nil)
            return school.fish[0].speed - before
        }
        XCTAssertGreaterThan(speedAfter(1, distance: 15), 80, "強的一下在同一幀就讓旁邊的魚衝出去")
        XCTAssertLessThan(speedAfter(1, distance: 200), 15, "遠處的只順勢推一下")
        XCTAssertLessThan(speedAfter(0.3, distance: 15), 15, "輕的不會驚動魚")
    }

    func testThePectoralFinsScullWithoutJumping() {
        var fish = KoiFishState()
        fish.pose = 0
        fish.speed = 60
        var last = fish.scull, step: Float = 0
        for _ in 0..<600 {
            fish.beatTail(length: 40, dt: Float(dt))
            step = max(step, abs(fish.scull - last))
            last = fish.scull
        }
        XCTAssertGreaterThan(step, 0.002, "胸鰭一直在划")
        XCTAssertLessThan(step, 0.03, "相位歸零時胸鰭不能突然換角度")
    }

    func testTheDragonLeavesAndReturnsThroughTheWater() {
        var dragon = KoiDragon()
        let gate = SIMD2<Float>(185, 79)
        dragon.launch(from: SIMD2(120, 60), heading: SIMD2(1, 0), gate: gate, world: SIMD2(402, 155))
        dragon.pose(age: 0.2)
        XCTAssertEqual(dragon.body[KoiDragon.bodyPoints - 1].w, 0, "剛出水時尾巴還在水裡")
        var reach = SIMD2<Float>(.infinity, -.infinity)
        for step in 12..<125 {
            dragon.pose(age: Float(step) / 60)
            reach = SIMD2(min(reach.x, dragon.head.x), max(reach.y, dragon.head.x))
            XCTAssertTrue(dragon.body.allSatisfy { $0.x.isFinite && $0.y > 12 && $0.y < 143 })
        }
        XCTAssertGreaterThan(reach.y - reach.x, 250, "龍要橫貫整個畫面")
        XCTAssertLessThan(simd_length(dragon.head - gate), 12, "最後從龍門潛回去")
        dragon.pose(age: KoiDragon.end)
        XCTAssertFalse(dragon.isFlying)
    }

    func testAnInterruptedDropSettlesIntoTheSameStillPicture() throws {
        let context = try XCTUnwrap(GPUContext.shared)
        for step in [dt, 0.05] {
            let theme = KoiTheme(context: context)
            theme.apply(SceneSettings(effects: .vivid))
            for i in 0..<150 { theme.update(frame: frame(level: 0.9, kick: i % 25 == 24 ? 1 : 0, tension: Float(i) / 150), dt: step) }
            theme.update(frame: frame(level: 1, kick: 1, drop: 1), dt: step)
            for _ in 0..<8 { theme.update(frame: frame(level: 1), dt: step) }
            var settled = 0.0
            while !theme.isAtRest, settled < 5 {
                theme.update(frame: frame(level: 0.000_005, activity: 0), dt: step)
                settled += step
            }
            XCTAssertLessThan(settled, 3)
            let fresh = KoiSchool()
            for (a, b) in zip(theme.school.fish, fresh.fish) {
                XCTAssertEqual(a.position, b.position)
                XCTAssertEqual(a.heading, b.heading)
                XCTAssertEqual(a.pose, 1)
            }
        }
    }

    /// 魚圍到手指旁邊；手指離開後，每一尾都回到原本那尾魚的位置與姿勢，原本的魚群沒有動過。
    func testTheFishGatherAroundTheFingerAndGoHomeExactly() {
        var visitors = KoiVisitors(), frame = 0
        let school = KoiSchool(), finger = SIMD2<Float>(200, 78)
        while frame < 300 {
            visitors.update(school, bait: frame < 120 ? finger : nil, patience: 2.4, isBusy: false, dt: 1.0 / 60)
            if frame == 119 {
                for fish in visitors.fish { XCTAssertLessThan(simd_distance(fish.position, finger), 60) }
            }
            frame += 1
        }
        XCTAssertTrue(visitors.isAway)
        for (guest, real) in zip(visitors.fish, school.fish) {
            XCTAssertEqual(guest.position, real.position)
            XCTAssertEqual(guest.heading, real.heading)
            XCTAssertEqual(guest.pose, 1)
        }
    }
}
