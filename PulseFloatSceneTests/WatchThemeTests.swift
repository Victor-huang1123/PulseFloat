import PulseFloatCore
@testable import PulseFloatScene
import XCTest

/// 機械錶芯：齒輪在任何角度都真的咬合、大鼓在同一幀讓輪系跳一格、爆炸圖準時落座而且層與層不會穿過彼此。
@MainActor
final class WatchThemeTests: XCTestCase {
    private typealias K = WatchKinematics
    private let width = 804, height = 310
    private let dt = 1.0 / 60

    /// 連心線上一邊是齒、另一邊必須是齒槽；外形上任何一點都不能伸進對面的齒。
    func testEveryMeshStaysEngagedWithoutOverlap() throws {
        var angles = [Double](repeating: 0, count: K.Arbor.allCases.count)
        for steps in [0.0, 0.37, 5.5, 1234.21] {
            K.solve(steps: steps, winding: 0.8 + steps * 0.1, balance: 0, into: &angles)
            for mesh in K.train + K.branches + [K.winding] {
                let a = angles[mesh.from.rawValue], b = angles[mesh.to.rawValue]
                let tooth = (mesh.direction - a) * Double(mesh.driver.teeth) / (2 * .pi)
                let gap = (mesh.direction + .pi - b) * Double(mesh.driven.teeth) / (2 * .pi)
                let phase = tooth + gap - 0.5
                XCTAssertEqual(phase, phase.rounded(), accuracy: 1e-6, "\(mesh.from) → \(mesh.to) 的齒要對著齒槽")
                let from = K.center(mesh.from), to = K.center(mesh.to), offset = to - from
                XCTAssertEqual((offset * offset).sum().squareRoot(), mesh.distance, accuracy: 1e-9)
                let depth = penetration(mesh, from: a, to: b, offset: offset)
                XCTAssertLessThan(depth, mesh.driver.module * 0.12, "\(mesh.from) → \(mesh.to) 的齒互相穿過")
            }
        }
        // 咬合的兩個輪子轉向相反，線速度相同。
        var later = angles
        K.solve(steps: 1234.31, winding: 1, balance: 0, into: &later)
        for mesh in K.train {
            let a = (later[mesh.from.rawValue] - angles[mesh.from.rawValue]) * mesh.driver.pitchRadius
            let b = (later[mesh.to.rawValue] - angles[mesh.to.rawValue]) * mesh.driven.pitchRadius
            XCTAssertEqual(a, -b, accuracy: 1e-6)
            XCTAssertNotEqual(a, 0)
        }
    }

    /// 從動輪外形的頂點伸進主動輪齒形的最大深度。
    private func penetration(_ mesh: K.Mesh, from a: Double, to b: Double, offset: SIMD2<Double>) -> Double {
        let outline = WatchMesh.toothOutline(mesh.driver).map { SIMD2(Double($0.x), Double($0.y)) }
        let polar = outline.map { (angle: atan2($0.y, $0.x), radius: ($0 * $0).sum().squareRoot()) }.sorted { $0.angle < $1.angle }
        var worst = 0.0
        for p in WatchMesh.toothOutline(mesh.driven) {
            let x = Double(p.x), y = Double(p.y)
            let world = SIMD2(x * cos(b) - y * sin(b), x * sin(b) + y * cos(b)) + offset
            let radius = (world * world).sum().squareRoot()
            guard radius < mesh.driver.tipRadius else { continue }
            let angle = remainder(atan2(world.y, world.x) - a, 2 * .pi)
            guard let next = polar.firstIndex(where: { $0.angle >= angle }), next > 0 else { continue }
            let p0 = polar[next - 1], p1 = polar[next], span = p1.angle - p0.angle
            let edge = span > 1e-9 ? p0.radius + (p1.radius - p0.radius) * (angle - p0.angle) / span : min(p0.radius, p1.radius)
            // 齒側幾乎是徑向的：深度取徑向與切向（到兩側頂點）較小的一個。
            let sideways = min(angle - p0.angle, p1.angle - angle) * radius
            worst = max(worst, min(edge - radius, max(0, sideways)))
        }
        return worst
    }

    func testDropLandsExactlyAndLayersNeverCross() {
        var age: Float = 0
        while age < WatchDrop.end {
            let lifts = WatchDrop.lifts(age, reach: 1)
            var k = 1
            while k < lifts.count {
                XCTAssertGreaterThanOrEqual(lifts[k], lifts[k - 1] - 1e-5, "第 \(k) 層在 \(age) 秒穿過下一層")
                k += 1
            }
            age += 1 / 60
        }
        let landed = WatchDrop.lifts(WatchDrop.end - 0.001, reach: 1), camera = WatchDrop.camera(WatchDrop.end - 0.001)
        XCTAssertLessThan(landed.map(abs).max() ?? 1, 1e-3)
        XCTAssertEqual(camera.yaw, 0)
        XCTAssertEqual(camera.zoom, 1)
        XCTAssertGreaterThan(WatchDrop.lifts(0, reach: 1).last ?? 0, 0.5, "爆點的那一幀就要跳開")
    }

    func testKickMovesTheTrainOnTheHitFrameAndScalesWithStrength() throws {
        func escapeAngle(kick: Float, frames: Int) -> Float {
            var beat = BeatField(), motion = WatchMotion()
            var out = [WatchInstance](repeating: WatchInstance(), count: WatchParts.shared.parts.count)
            var i = 0
            while i < 30 + frames {
                var features = AudioFeatures()
                features.activity = 1
                features.time = Double(i) * dt
                features.kick = i == 30 ? kick : 0
                let frame = SpectrumFrame(values: [], peaks: [], bass: 0, features: features)
                beat.update(frame: frame, dt: dt)
                motion.update(frame: frame, beat: beat, amount: 1)
                i += 1
            }
            motion.pose(.shared, beat: beat, amount: 1, into: &out)
            let index = WatchParts.shared.parts.firstIndex { $0.role == .turning(.escape) } ?? 0
            return out[index].place.w
        }
        let tooth = 2 * Float.pi / Float(K.escapeTeeth)
        func jump(_ kick: Float, _ frames: Int) -> Float { abs(remainder(escapeAngle(kick: kick, frames: frames) - escapeAngle(kick: 0, frames: frames), 2 * .pi)) / tooth }
        XCTAssertGreaterThan(jump(1, 1), 0.3, "打下的那一幀輪系就要動")
        XCTAssertEqual(jump(1, 24), 2, accuracy: 0.05)
        XCTAssertEqual(jump(0.3, 24), 0.5, accuracy: 0.05)
    }
}
