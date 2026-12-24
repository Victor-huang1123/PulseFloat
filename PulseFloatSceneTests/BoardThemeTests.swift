import PulseFloatCore
@testable import PulseFloatScene
import simd
import XCTest

/// 脈動晶片專屬的測試：走線由低到高排好而且不相碰、星芒看得完整、蓋板轉 90 度看起來一樣、爆點平滑地打開與扣上、
/// 大鼓的光由核心往外走一次、爆點前板子暗下來、光條跟著視窗一起放大。
@MainActor
final class BoardThemeTests: XCTestCase {
    private let dt = 1.0 / 60

    func testTracesAreOrderedFromLowToHighAndNeverTouch() throws {
        let layout = BoardLayout(), traces = layout.traces.filter { $0.info.w >= 0 }, bands = Dictionary(grouping: traces) { Int($0.info.w) }
        XCTAssertEqual(bands.count, BoardLayout.bandCount)
        var corners = [Float](repeating: 0, count: BoardLayout.bandCount)
        for (band, run) in bands {
            for wire in run {
                let step = abs(wire.ends.lowHalf - wire.ends.highHalf)
                XCTAssertTrue(step.y < 1e-3 || abs(step.x - step.y) < 1e-2, "走線只有水平與 45 度")
            }
            for (a, b) in zip(run, run.dropFirst()) {
                XCTAssertEqual(a.info.y, b.info.x, accuracy: 1e-3, "弧長要接得起來，光才會連續")
                XCTAssertLessThan(simd_distance(a.ends.highHalf, b.ends.lowHalf), 1e-3)
            }
            let last = try XCTUnwrap(run.last)
            XCTAssertEqual(layout.spans[band].y, last.info.y, accuracy: 1e-2)
            corners[band] = last.ends.x
        }
        // 後排是偶數、前排是奇數，各自由左到右。
        for (low, high) in zip(corners, corners.dropFirst(2)) { XCTAssertLessThan(low, high) }
        for (i, a) in traces.enumerated() {
            for b in traces[(i + 1)...] where a.info.w != b.info.w {
                XCTAssertGreaterThan(Self.gap(a.ends, b.ends), a.info.z + b.info.z + 0.4, "頻段 \(a.info.w) 與 \(b.info.w) 相碰")
            }
        }
    }

    /// 兩段線最近的距離（沿著第一段每半個單位取一點）。
    private static func gap(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> Float {
        let along = b.highHalf - b.lowHalf, length = simd_length_squared(along), count = Int(simd_distance(a.lowHalf, a.highHalf) * 2) + 1
        return (0...count).map { i in
            let p = a.lowHalf + (a.highHalf - a.lowHalf) * Float(i) / Float(count)
            return simd_distance(p, b.lowHalf + along * min(1, max(0, simd_dot(p - b.lowHalf, along) / length)))
        }.min() ?? 0
    }

    func testGlintsLandWhereTheWholeStarIsVisible() throws {
        let camera = BoardCamera(), spots = BoardLayout().spots
        XCTAssertLessThan(try XCTUnwrap(spots.map { BoardCamera.reach(camera.ndc($0)) }.max()), 0.6, "太靠近邊緣的星芒會被淡出切掉")
        XCTAssertGreaterThan(spots.filter { $0.z < 1 }.count, 12, "導通孔也要有")
        XCTAssertGreaterThan(spots.filter { $0.z > 1 }.count, 60, "接腳也要有")
    }

    func testLidLooksTheSameAfterAQuarterTurn() {
        let layout = BoardLayout()
        func turned(_ p: SIMD2<Float>) -> SIMD2<Float> { SIMD2(-p.y, p.x) }
        for wire in layout.etching {
            XCTAssertTrue(layout.etching.contains {
                simd_distance($0.ends.lowHalf, turned(wire.ends.lowHalf)) + simd_distance($0.ends.highHalf, turned(wire.ends.highHalf)) < 1e-2
            }, "蝕刻線轉 90 度後對不上")
        }
        for dot in layout.dots {
            XCTAssertTrue(layout.dots.contains { simd_distance($0.place.lowHalf, turned(dot.place.lowHalf)) < 1e-2 }, "圓點轉 90 度後對不上")
            XCTAssertLessThan(simd_reduce_max(abs(turned(dot.place.lowHalf) + dot.place.lowHalf)) / Float(2).squareRoot(), BoardLayout.half - 1, "超出蓋板")
        }
    }

    func testDropOpensSmoothlyAndSnapsShutWithoutAJump() {
        func scene(_ age: Float) -> BoardDrop { BoardDrop(BeatPulse(age: age, strength: 1, seed: 0.3)) }
        for calm in [scene(0), scene(BeatField.dropLifetime), BoardDrop(BeatPulse(age: 0.5, strength: 0, seed: 0.3))] {
            XCTAssertEqual(calm.open, 0, accuracy: 1e-3)
            XCTAssertEqual(calm.zoom, 1, accuracy: 1e-3)
            XCTAssertEqual(calm.raise, 0, accuracy: 1e-2)
            XCTAssertEqual(calm.blended, 0, accuracy: 1e-3)
        }
        XCTAssertGreaterThan(scene(0.9).open, 0.98)
        XCTAssertGreaterThan(scene(0).burst, 0.99, "拍點上就炸出光")
        let last = scene(BoardDrop.landing - 1e-3)
        XCTAssertEqual(last.turn, .pi / 2, accuracy: 1e-3, "扣上的時候剛好轉完四分之一圈")
        XCTAssertEqual(last.open, 0, accuracy: 0.01)
        XCTAssertGreaterThan(scene(BoardDrop.landing).blended, 0.99, "扣上之後才分回各自的頻段")
        let path = (0...150).map { scene(Float($0) / 60) }
        for (a, b) in zip(path, path.dropFirst()) {
            XCTAssertLessThan(abs(a.open - b.open), 0.09)
            XCTAssertLessThan(abs(a.zoom - b.zoom), 0.012, "鏡頭只能慢慢動")
            XCTAssertLessThan(abs(a.raise - b.raise), 2)
        }
    }

    private func frame(kick: Float = 0, tension: Float = 0) -> SpectrumFrame {
        let values = [Float](repeating: 0.02, count: 64)
        var features = AudioFeatures()
        features.activity = 1
        features.kick = kick
        features.tension = tension
        return SpectrumFrame(values: values, peaks: values, bass: 0, features: features)
    }

    func testPackageLiftsOnceAndSettles() {
        var beat = BeatField(), lift: [Float] = [], swell: [Float] = []
        for i in 0..<40 {
            beat.update(frame: frame(kick: i == 0 ? 1 : 0), dt: dt)
            lift.append(BoardMotion.hop(beat))
            swell.append(BoardMotion.swell(beat))
        }
        XCTAssertGreaterThan(swell[0], 0.9, "核心在打下的那一幀就脹大")
        for (a, b) in zip(swell, swell.dropFirst()) { XCTAssertLessThanOrEqual(b, a + 1e-4) }
        let top = lift.firstIndex(of: lift.max() ?? 0) ?? 0
        XCTAssertTrue((3...6).contains(top), "60...100 ms 升到最高")
        XCTAssertLessThan(lift[26], 0.01, "約 0.4 秒落回")
        for (a, b) in zip(lift, lift.dropFirst()) { XCTAssertLessThan(abs(a - b), 0.5) }
    }

    /// 畫面上的一塊：x、y 都是佔整個寬、高的比例。
    private typealias Zone = (x: [Range<Double>], y: Range<Double>)
    /// 核心、走線的內段、走線的外段。
    private let core: Zone = ([0.473..<0.527], 0.40..<0.49), near: Zone = ([0.294..<0.333, 0.667..<0.706], 0..<1), far: Zone = ([0.130..<0.179, 0.821..<0.870], 0..<1)

    /// 先跑兩秒，再畫 count 張，每張每一塊的平均亮度。
    private func brightness(_ zones: [Zone], count: Int, tension: Float = 0, kick: Float = 0, width: Int = 402, height: Int = 155) throws -> [[Double]] {
        let renderer = try XCTUnwrap(SceneRenderer())
        renderer.setTheme(.board, settings: SceneSettings())
        for _ in 0..<120 { renderer.advance(frame: frame(tension: tension), dt: dt) }
        func span(_ part: Range<Double>, _ size: Int) -> Range<Int> { Int(part.lowerBound * Double(size))..<Int(part.upperBound * Double(size)) }
        return try (0..<count).map { i in
            let image = try XCTUnwrap(renderer.renderOffscreen(frame: frame(kick: i == 0 ? kick : 0, tension: tension), dt: dt, width: width, height: height))
            return zones.map { zone in
                var sum = 0, count = 0
                for part in zone.x { for x in span(part, width) { for y in span(zone.y, height) { sum += Int(image.pixels[(y * width + x) * 4 + 1]); count += 1 } } }
                return Double(sum) / Double(count)
            }
        }
    }

    func testBoardHoldsItsBreathBeforeTheDrop() throws {
        func mean(_ tension: Float) throws -> [Double] {
            let frames = try brightness([core, near, far], count: 20, tension: tension)
            return (0..<3).map { zone in frames.reduce(0) { $0 + $1[zone] } / Double(frames.count) }
        }
        // 真正的歌張力大約就到這裡。
        let held = try mean(0.7), calm = try mean(0)
        XCTAssertGreaterThan(held[0], calm[0] * 1.1, "核心更亮")
        XCTAssertLessThan(held[1], calm[1] * 0.85, "板子暗下來：\(held) \(calm)")
        XCTAssertLessThan(held[2], calm[2] * 0.85, "板子暗下來：\(held) \(calm)")
    }

    func testStreakReachesTheSamePlaceInEveryWindow() throws {
        // 大鼓拉出的橫光：核心左邊，走線之間的空地。
        let beside: Zone = ([0.20..<0.28], 0.42..<0.45)
        let gains = try [(364, 140), (804, 310), (2080, 800)].map { size in
            try brightness([beside], count: 1, kick: 1, width: size.0, height: size.1)[0][0] - brightness([beside], count: 1, width: size.0, height: size.1)[0][0]
        }
        XCTAssertGreaterThan(gains[1], 5, "\(gains)")
        for gain in gains { XCTAssertEqual(gain / gains[1], 1, accuracy: 0.3, "\(gains)") }
    }

    func testKickRunsOutwardFromTheCoreOnce() throws {
        let zones = [core, near, far], hit = try brightness(zones, count: 44, kick: 1), calm = try brightness(zones, count: 44)
        let gain = zones.indices.map { zone in zip(hit, calm).map { $0[zone] - $1[zone] } }
        let peaks = try gain.map { line in try XCTUnwrap(line.firstIndex(of: line.max() ?? 0)) }
        XCTAssertLessThanOrEqual(peaks[0], 3, "核心在拍點上最亮：\(gain[0])")
        XCTAssertLessThan(peaks[0] + 3, peaks[1], "\(peaks)")
        XCTAssertLessThan(peaks[1] + 3, peaks[2], "\(peaks)")
        for line in gain { XCTAssertLessThan(try XCTUnwrap(line.last), (line.max() ?? 0) * 0.15, "0.7 秒後已經平靜") }
    }
}
