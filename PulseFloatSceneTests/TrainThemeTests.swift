import PulseFloatCore
@testable import PulseFloatScene
import simd
import XCTest

/// 銀河列車：連桿機構在任何角度都是剛體、大鼓在同一幀推動車輪，爆點的路線準時穿過星環並停回原位。
@MainActor
final class TrainThemeTests: XCTestCase {
    private let dt = 1.0 / 60

    private func frame(_ i: Int, kick: Float = 0, drop: Float = 0, tension: Float = 0) -> SpectrumFrame {
        var features = AudioFeatures()
        features.activity = 1
        features.time = Double(i) * dt
        (features.kick, features.drop, features.tension) = (kick, drop, tension)
        return SpectrumFrame(values: [Float](repeating: 0.5, count: 64), peaks: [], bass: 0, features: features)
    }

    /// 曲柄銷到十字頭的距離永遠等於連桿長；車輪滾過的弧長等於列車走過的路，里程歸零時角度也不跳。
    func testRodsStayRigidAndWheelsRollWithoutSlipping() {
        typealias E = TrainEngine
        var angle: Float = 0
        while angle < 2 * .pi {
            let pin = SIMD2(E.drivers[1] + E.crank * cos(angle), E.crank * sin(angle))
            XCTAssertEqual(simd_distance(pin, SIMD2(E.crosshead(angle), 0)), E.rod, accuracy: 1e-4)
            // 活塞桿的前端一直留在汽缸裡，十字頭不會撞上汽缸蓋。
            XCTAssertGreaterThan(E.crosshead(angle) + 1.60, E.cylinder.rear)
            XCTAssertLessThan(E.crosshead(angle) + 0.17, E.cylinder.rear)
            angle += 0.1
        }
        for (radius, turns) in [(TrainWorld.driver, TrainWorld.driverTurns), (TrainWorld.bogie, TrainWorld.bogieTurns), (TrainWorld.car, TrainWorld.carTurns)] {
            XCTAssertEqual(Double(radius) * 2 * .pi * turns, TrainWorld.lap, accuracy: 0.01)
        }
    }

    func testKickPushesTheTrainSmoothlyAndTheShuntRunsBack() {
        /// 打下之後每一幀走了多遠。
        func steps(_ kick: Float) -> [Double] {
            var beat = BeatField(), motion = TrainMotion(), steps: [Double] = []
            for i in 0..<60 { beat.update(frame: frame(i), dt: dt); motion.update(frame: frame(i), beat: beat, amount: 1) }
            for i in 60..<90 {
                let before = motion.travel, next = frame(i, kick: i == 60 ? kick : 0)
                beat.update(frame: next, dt: dt)
                motion.update(frame: next, beat: beat, amount: 1)
                steps.append(motion.travel - before)
            }
            return steps
        }
        let idle = steps(0), weak = steps(0.4), strong = steps(1)
        let far = strong.reduce(0, +) - idle.reduce(0, +), near = weak.reduce(0, +) - idle.reduce(0, +)
        XCTAssertGreaterThan(far, 0.9, "大鼓要把車往前推")
        XCTAssertGreaterThan(far, 3 * near)
        XCTAssertGreaterThan(strong[0], idle[0] + 0.02, "打下的那一幀就開始加速")
        for i in 1..<strong.count { XCTAssertLessThan(abs(strong[i] - strong[i - 1]), 0.05, "第 \(i) 幀突然跳了一下") }
        var beat = BeatField(), engine: [Float] = [], last: [Float] = []
        for i in 0..<40 {
            beat.update(frame: frame(i, kick: i == 0 ? 1 : 0), dt: dt)
            engine.append(TrainMotion.shunt(beat, vehicle: 0, amount: 1))
            last.append(TrainMotion.shunt(beat, vehicle: 6, amount: 1))
        }
        XCTAssertEqual(last[0], 0, "最後一節還沒感覺到")
        let peak = engine.firstIndex(of: engine.max() ?? 0) ?? 0, tail = last.firstIndex(of: last.max() ?? 0) ?? 0
        XCTAssertTrue((2...6).contains(peak) && tail > peak + 8, "由車頭往後傳：\(peak)、\(tail)")
        XCTAssertTrue(engine.allSatisfy { $0 >= 0 && $0 < 0.2 }, "只往前頂一下，不來回抖")
    }

    func testDropFliesThroughTheRingAndLandsExactlyWhereItStarted() {
        let path = TrainPath.shared, end = TrainDrop.end
        XCTAssertEqual(TrainDrop.arc(0), 0)
        XCTAssertEqual(TrainDrop.arc(TrainDrop.ringTime), path.ringArc, accuracy: 1.5)
        XCTAssertEqual(TrainDrop.arc(end - 0.005), path.length, accuracy: 0.05)
        var age: Float = 0, last: Float = 0, highest: Float = 0
        while age < end {
            let arc = TrainDrop.arc(age), pose = path.pose(arc, front: TrainEngine.bogies[0], rear: TrainEngine.drivers[2])
            XCTAssertGreaterThanOrEqual(arc, last - 1e-3, "列車不會倒退")
            XCTAssertEqual(simd_length(pose.y), 1, accuracy: 1e-3)
            XCTAssertGreaterThan(pose.origin.y, TrainWorld.water, "不會掉進水裡")
            highest = max(highest, pose.origin.y)
            last = arc
            age += 1 / 60
        }
        XCTAssertGreaterThan(highest, 10)
        // 車頭與最後一節車都回到原來的位置，方向也一樣。
        for back in [Float(0), TrainWorld.carFront - TrainWorld.carPitch * 4] {
            let home = path.pose(back, front: -1.75, rear: -6.4), landed = path.pose(path.length + back, front: -1.75, rear: -6.4)
            XCTAssertLessThan(simd_distance(home.origin, landed.origin), 0.02)
            XCTAssertGreaterThan(simd_dot(home.y, landed.y), 0.9999)
        }
        let camera = TrainDrop.camera(end)
        XCTAssertEqual(camera.zoom, 1)
        XCTAssertEqual(camera.drop + camera.pan + camera.roll, 0)
        XCTAssertEqual(TrainDrop.blaze(end) + TrainDrop.ribbon(end) + TrainDrop.ignite(end), 0)
    }

    /// 滿張力時、爆點的那一刻或大場面途中突然靜音，即使每幀 50 ms 也要在三秒內停住，之後完全不變。
    func testComesToRestAfterTensionAndAnInterruptedDrop() throws {
        // 爆點之後還有幾幀音樂；1 是剛打下就停，落地那一大口蒸汽最晚噴。
        for played in [0, 1, 70] {
            let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
            renderer.setTheme(.train, settings: SceneSettings())
            for i in 0..<120 { renderer.advance(frame: frame(i, kick: i % 30 == 0 ? 1 : 0, tension: min(1, Float(i) / 100)), dt: dt) }
            if played > 0 { for i in 120..<120 + played { renderer.advance(frame: frame(i, kick: i == 120 ? 1 : 0, drop: i == 120 ? 1 : 0), dt: dt) } }
            let silent = SpectrumFrame.silent(bandCount: 64)
            for _ in 0..<60 { renderer.advance(frame: silent, dt: 0.05) }
            XCTAssertTrue(renderer.isAtRest, "爆點後 \(played) 幀")
            // 幾乎聽不見、每幀都在變的餘音不能讓它醒來。
            for i in 0..<20 {
                let tail = [Float](repeating: 0.9e-5 / Float(i + 1), count: 64)
                renderer.advance(frame: SpectrumFrame(values: tail, peaks: tail, bass: 0, features: silent.features), dt: 0.05)
                XCTAssertTrue(renderer.isAtRest)
            }
            let first = try XCTUnwrap(renderer.renderOffscreen(frame: silent, dt: dt, width: 402, height: 155))
            let second = try XCTUnwrap(renderer.renderOffscreen(frame: silent, dt: dt, width: 402, height: 155))
            XCTAssertTrue(first.pixels == second.pixels)
        }
        XCTAssertNil(GPUContext.shared?.lastError)
    }
}
