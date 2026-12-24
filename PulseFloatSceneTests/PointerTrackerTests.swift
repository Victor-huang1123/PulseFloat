import PulseFloatScene
import simd
import XCTest

/// 滑鼠模型：不管事件多亂，最後一定剛好停在中性狀態。
final class PointerTrackerTests: XCTestCase {
    private let size = SIMD2<Float>(402, 155), dt = 1.0 / 60

    private func run(_ tracker: inout PointerTracker, seconds: Double, dt: Double = 1.0 / 60, each: (PointerField) -> Void = { _ in }) {
        for _ in 0..<Int((seconds / dt).rounded()) { tracker.advance(dt: dt, size: size); each(tracker.field) }
    }

    func testAnyInputEndsExactlyIdle() {
        let odd: [Float] = [.nan, .infinity, -.infinity, -3e30, 1e38, -50, 12, 200, 401.9, 5000]
        let steps: [Double] = [0, 1 / 60, 0.05, .nan, -1, 1e-9, .infinity, 7]
        var tracker = PointerTracker()
        XCTAssertTrue(tracker.isDormant)
        for i in 0..<400 {
            let point = SIMD2(odd[i % odd.count], odd[(i * 7 + 3) % odd.count])
            if i % 2 == 0 { tracker.move(to: point) }
            if i % 5 == 0 { tracker.press(at: point) }
            if i % 7 == 0 { tracker.moveWindow(by: point) }
            if i % 11 == 0 { tracker.exit() }
            tracker.advance(dt: steps[i % steps.count], size: i % 13 == 0 ? SIMD2(.nan, 0) : size)
            let field = tracker.field
            for value in [field.position.x, field.position.y, field.previous.x, field.velocity.x, field.velocity.y, field.presence, field.sway.x, field.sway.y] {
                XCTAssertTrue(value.isFinite)
            }
            XCTAssertTrue((0...1).contains(field.presence) && abs(field.sway.x) <= 1 && abs(field.sway.y) <= 1 && field.speed <= PointerField.topSpeed * 1.001)
            XCTAssertTrue((0...field.size.x).contains(field.position.x) && (0...field.size.y).contains(field.position.y))
        }
        tracker.exit()
        run(&tracker, seconds: 2)
        XCTAssertTrue(tracker.field.isIdle && tracker.isDormant)
    }

    func testPresenceRisesAtOnceAndFadesInPlace() {
        var tracker = PointerTracker()
        tracker.move(to: SIMD2(100, 50))
        tracker.advance(dt: dt, size: size)
        XCTAssertGreaterThan(tracker.field.presence, 0.3, "第一幀就要看得到")
        XCTAssertEqual(tracker.field.previous, tracker.field.position, "剛碰到時不能從別的地方拉一條線過來")
        for i in 1...8 { tracker.move(to: SIMD2(100 + Float(i) * 10, 50)); tracker.advance(dt: dt, size: size) }
        XCTAssertEqual(tracker.field.presence, 1)
        XCTAssertEqual(tracker.field.previous.x, 170)
        XCTAssertEqual(tracker.field.velocity.x, 600, accuracy: 30)
        // 走到畫面外：筆觸到邊緣為止，然後原地淡出。
        tracker.move(to: SIMD2(900, 50))
        tracker.advance(dt: dt, size: size)
        XCTAssertEqual(tracker.field.position, SIMD2(402, 50))
        run(&tracker, seconds: 0.4)
        XCTAssertGreaterThan(tracker.field.presence, 0)
        run(&tracker, seconds: 0.2)
        XCTAssertTrue(tracker.field.isIdle && tracker.isDormant)
        XCTAssertEqual(tracker.field.position, SIMD2(402, 50), "反應要在原地淡出，不能跳回原點")
        // 最後一次移動和離開在同一幀：那一段也要畫到，而且沿著原來的方向停在邊緣，不會折到角落。
        tracker.move(to: SIMD2(300, 50)); tracker.advance(dt: dt, size: size)
        tracker.move(to: SIMD2(504, 254)); tracker.exit()
        XCTAssertFalse(tracker.isDormant)
        tracker.advance(dt: dt, size: size)
        XCTAssertEqual(tracker.field.previous, SIMD2(300, 50))
        XCTAssertLessThan(simd_distance(tracker.field.position, SIMD2(402, 152)), 0.01)
        run(&tracker, seconds: 0.6)
        XCTAssertTrue(tracker.field.isIdle && tracker.isDormant)
        // 只在畫面外經過不算碰到。
        tracker.move(to: SIMD2(-20, 50)); tracker.move(to: SIMD2(-5, 300))
        tracker.advance(dt: dt, size: size)
        XCTAssertTrue(tracker.field.isIdle && tracker.isDormant)
    }

    func testAPointerLeftLyingThereIsLetGo() {
        var tracker = PointerTracker(), step = 0
        tracker.move(to: SIMD2(200, 80))
        // 放在桌上的滑鼠會有一點抖動，不能一直把它當成在動。
        while step < 144 { tracker.move(to: SIMD2(200 + Float(step % 2) * 0.8, 80)); tracker.advance(dt: dt, size: size); step += 1 }
        XCTAssertEqual(tracker.field.presence, 1, "2.4 秒內還在")
        while step < 198 { tracker.move(to: SIMD2(200 + Float(step % 2) * 0.8, 80)); tracker.advance(dt: dt, size: size); step += 1 }
        XCTAssertTrue(tracker.field.isIdle && tracker.isDormant, "3.3 秒後已經放手")
        tracker.move(to: SIMD2(206, 80))
        XCTAssertFalse(tracker.isDormant)
        tracker.advance(dt: dt, size: size)
        XCTAssertGreaterThan(tracker.field.presence, 0.3, "一動就醒來")
    }

    func testEveryPressArrivesOnItsOwnFrame() {
        var tracker = PointerTracker()
        tracker.press(at: SIMD2(10, 20)); tracker.press(at: SIMD2(30, 40)); tracker.press(at: SIMD2(-9, 5))
        var seen: [SIMD2<Float>] = []
        run(&tracker, seconds: 0.2) { if let press = $0.press { seen.append(press) } }
        XCTAssertEqual(seen, [SIMD2(10, 20), SIMD2(30, 40)], "畫面外的不算")
        XCTAssertEqual(tracker.field.pressCount, 2)
        tracker.press(at: SIMD2(50, 60))
        tracker.advance(dt: 0, size: size)
        XCTAssertEqual(tracker.field.press, SIMD2(50, 60), "dt 是 0 的一幀也不能漏掉")
    }

    func testSwayLagsBehindOvershootsAndSettles() {
        for calm in [false, true] {
            var tracker = PointerTracker(), low: Float = 0, high: Float = 0
            for i in 0..<36 {
                let from = PointerGesture.shake.windowOffset(at: Double(i) * dt), to = PointerGesture.shake.windowOffset(at: Double(i + 1) * dt)
                tracker.moveWindow(by: to - from)
                tracker.advance(dt: dt, size: size, calm: calm)
                if i < 12 { XCTAssertLessThanOrEqual(tracker.field.sway.x, 0, "視窗往右加速，東西落在左邊") }
                (low, high) = (min(low, tracker.field.sway.x), max(high, tracker.field.sway.x))
            }
            for i in 0..<100 {
                tracker.advance(dt: dt, size: size, calm: calm)
                if i < 30 { (low, high) = (min(low, tracker.field.sway.x), max(high, tracker.field.sway.x)) }
            }
            XCTAssertTrue(tracker.field.isIdle && tracker.isDormant, "放手 1.7 秒後要完全靜止")
            if calm { XCTAssertTrue(low == 0 && high == 0) } else { XCTAssertTrue(low < -0.5 && high > 0.3, "\(low) \(high)") }
        }
    }

    func testSpringIsExactForAnyFrameRateAndStops() {
        var fine = TouchSpring(0, velocity: 20), coarse = fine
        for _ in 0..<30 { fine.advance(dt: 0.01, frequency: 4, damping: 0.2) }
        for _ in 0..<6 { coarse.advance(dt: 0.05, frequency: 4, damping: 0.2) }
        XCTAssertEqual(fine.value, coarse.value, accuracy: 0.002)
        for _ in 0..<60 { coarse.advance(dt: 0.05, frequency: 4, damping: 0.2) }
        XCTAssertTrue(coarse.isStill)
        coarse.velocity = .nan
        coarse.advance(dt: 0.02, frequency: 4, damping: 0.2)
        XCTAssertTrue(coarse.isStill, "NaN 不能留在狀態裡")
    }
}
