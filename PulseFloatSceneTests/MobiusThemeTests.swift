import PulseFloatCore
@testable import PulseFloatScene
import XCTest
import simd

/// 可以精確安排的節拍：頻譜固定不動，只有起音由測試決定（儀表的測試也用它）。
struct ScriptedBeat {
    enum Hit { case none, kick, hat }
    static let dt = 1.0 / 60
    private var time = 0.0
    private var age = 1.0
    var values: [Float]
    /// 音訊時鐘的倍率：讓鏡頭在短時間內掃過整個擺動範圍。
    var clockRate = 1.0

    init(values: [Float]) { self.values = values }

    mutating func next(_ hit: Hit = .none) -> SpectrumFrame {
        time += Self.dt * clockRate
        age += Self.dt
        if hit != .none { age = 0 }
        var f = AudioFeatures()
        f.activity = 1
        f.time = time
        f.level = 0.8
        f.kick = hit == .kick ? 1 : 0
        f.snap = hit == .hat ? 1 : 0
        f.onsetEnvelope = Float(exp(-age / 0.25))
        f.bass = 0.5
        f.treble = 0.3
        return SpectrumFrame(values: values, peaks: values, bass: f.bass, features: f)
    }
}

extension SceneImage {
    /// (x, y) 的 alpha（0...255）。
    func alpha(_ x: Int, _ y: Int) -> Int { Int(pixels[(y * width + x) * 4 + 3]) }

    /// 兩張圖在一個範圍內的平均差異（0...255）。
    func difference(_ other: SceneImage, x: Range<Int>, y: Range<Int>) -> Double {
        var total = 0
        for row in y { for column in x {
            let i = (row * width + column) * 4
            var c = 0
            while c < 4 { total += abs(Int(pixels[i + c]) - Int(other.pixels[i + c])); c += 1 }
        } }
        return Double(total) / Double(max(1, x.count * y.count * 4))
    }
}

@MainActor
final class MobiusThemeTests: XCTestCase {
    private let width = 520, height = 200

    private func makeRenderer(_ settings: SceneSettings = SceneSettings()) throws -> SceneRenderer {
        let renderer = try XCTUnwrap(SceneRenderer())
        renderer.setTheme(.mobius, settings: settings)
        return renderer
    }

    private func image(_ renderer: SceneRenderer, _ frame: SpectrumFrame) throws -> SceneImage {
        try XCTUnwrap(renderer.renderOffscreen(frame: frame, dt: ScriptedBeat.dt, width: width, height: height))
    }

    private func image(_ renderer: SceneRenderer, _ frame: SpectrumFrame, _ size: (width: Int, height: Int)) throws -> SceneImage {
        try XCTUnwrap(renderer.renderOffscreen(frame: frame, dt: ScriptedBeat.dt, width: size.width, height: size.height))
    }

    /// 萊姆色（綠明顯高於藍）像素的數量：石墨雕塑上只有脈衝是這個顏色。
    private func limePixels(_ image: SceneImage, x: Range<Int>) -> Int {
        var count = 0
        for row in 0..<height { for column in x {
            let i = (row * width + column) * 4
            if Int(image.pixels[i + 1]) - Int(image.pixels[i]) > 70 { count += 1 }
        } }
        return count
    }

    /// 大鼓的脈衝從左圈最外側出發，沿迴圈往右跑：先點亮左端，之後才到右半邊。
    func testKickRacesFromTheLowEndAlongTheLoop() throws {
        let renderer = try makeRenderer(SceneSettings(style: .graphite))
        var beat = ScriptedBeat(values: [Float](repeating: 0.3, count: 64))
        for _ in 0..<90 { renderer.advance(frame: beat.next(), dt: ScriptedBeat.dt) }
        let left = 0..<width / 3, right = width / 2..<width
        let before = try image(renderer, beat.next())
        renderer.advance(frame: beat.next(.kick), dt: ScriptedBeat.dt)
        for _ in 0..<4 { renderer.advance(frame: beat.next(), dt: ScriptedBeat.dt) }
        let early = try image(renderer, beat.next())
        XCTAssertGreaterThan(limePixels(early, x: left), limePixels(before, x: left) + 150, "左端應該亮起脈衝色")
        XCTAssertLessThan(limePixels(early, x: right), limePixels(before, x: right) + 20, "右半邊還沒輪到")
        for _ in 0..<22 { renderer.advance(frame: beat.next(), dt: ScriptedBeat.dt) }
        let later = try image(renderer, beat.next())
        XCTAssertGreaterThan(limePixels(later, x: right), limePixels(before, x: right) + 60, "脈衝應該已經跑到右半邊")
    }

    /// 滿格頻譜、連續大鼓、最強特效、鏡頭掃過整個擺動範圍：雕塑不能碰到視窗邊緣。
    func testLoudestPassageStaysInsideTheWindow() throws {
        for size in [(width: 520, height: 200), (width: 402, height: 155), (width: 600, height: 400)] {
            let renderer = try makeRenderer(SceneSettings(style: .graphite, effects: .vivid))
            var beat = ScriptedBeat(values: [Float](repeating: 1, count: 64))
            beat.clockRate = 8
            var i = 0
            while i < 260 {
                let hit: ScriptedBeat.Hit = i % 24 == 0 ? .kick : (i % 24 == 12 ? .hat : .none)
                let frame = beat.next(hit)
                i += 1
                guard i % 6 == 0 else { renderer.advance(frame: frame, dt: ScriptedBeat.dt); continue }
                let shot = try XCTUnwrap(renderer.renderOffscreen(frame: frame, dt: ScriptedBeat.dt, width: size.width, height: size.height))
                var edge = 0
                for x in 0..<size.width { edge = max(edge, shot.alpha(x, 0), shot.alpha(x, size.height - 1)) }
                for y in 0..<size.height { edge = max(edge, shot.alpha(0, y), shot.alpha(size.width - 1, y)) }
                XCTAssertLessThan(edge, 48, "\(size) 第 \(i) 幀碰到邊緣")
            }
        }
    }

    /// 剪開的環帶翻轉一圈時也不能碰到視窗邊緣；合起來之後和沒有爆點時一樣。
    func testCutLoopStaysInsideTheWindowAndClosesAgain() throws {
        for (size, start) in [((width: 520, height: 200), 90), ((width: 402, height: 155), 170), ((width: 600, height: 400), 250), ((width: 402, height: 155), 330), ((width: 1800, height: 700), 120), ((width: 1800, height: 700), 210)] {
            let renderer = try makeRenderer(SceneSettings(style: .graphite, effects: .vivid)), plain = try makeRenderer(SceneSettings(style: .graphite, effects: .vivid))
            var beat = ScriptedBeat(values: [Float](repeating: 1, count: 64))
            // 鏡頭擺到不同的角度。
            beat.clockRate = 4
            for i in 0..<(start + 160) {
                var frame = beat.next(i == start || i == start + 30 ? .kick : .none)
                let other = i == start + 159 ? try image(plain, frame, size) : nil
                if other == nil { plain.advance(frame: frame, dt: ScriptedBeat.dt) }
                frame.features.tension = i < start ? Float(i) / Float(start) : 0
                if i == start { frame.features.drop = 1 }
                guard i > start, i % 5 == 0 || i == start + 159 else { renderer.advance(frame: frame, dt: ScriptedBeat.dt); continue }
                let shot = try image(renderer, frame, size)
                var edge = 0
                for x in 0..<size.width { edge = max(edge, shot.alpha(x, 0), shot.alpha(x, size.height - 1)) }
                for y in 0..<size.height { edge = max(edge, shot.alpha(0, y), shot.alpha(size.width - 1, y)) }
                XCTAssertLessThan(edge, 60, "\(size) 爆點後第 \(i - start) 幀碰到邊緣")
                guard let other else { continue }
                XCTAssertLessThan(shot.difference(other, x: 0..<size.width, y: 0..<size.height), 0.5, "合起來之後回到平常的樣子")
            }
        }
    }

    /// 小視窗每隔幾片才畫一片鰭片；剪開的環帶也一樣，張力一出現不能換成另一座雕塑。
    func testFirstBitOfTensionKeepsTheSameSculptureInASmallWindow() throws {
        let plain = try makeRenderer(), tense = try makeRenderer()
        var beat = ScriptedBeat(values: [Float](repeating: 0.4, count: 64)), frame = beat.next(.none)
        let size = (width: 402, height: 155)
        for _ in 0..<30 {
            plain.advance(frame: frame, dt: ScriptedBeat.dt)
            tense.advance(frame: frame, dt: ScriptedBeat.dt)
            frame = beat.next(.none)
        }
        let a = try image(plain, frame, size)
        frame.features.tension = 0.05
        XCTAssertLessThan(a.difference(try image(tense, frame, size), x: 0..<size.width, y: 0..<size.height), 2)
    }

    func testStyleAndEffectLevelChangeTheImage() throws {
        func shot(_ settings: SceneSettings) throws -> SceneImage {
            let renderer = try makeRenderer(settings)
            var beat = ScriptedBeat(values: [Float](repeating: 0.5, count: 64))
            for i in 0..<70 { renderer.advance(frame: beat.next(i == 60 ? .kick : .none), dt: ScriptedBeat.dt) }
            return try image(renderer, beat.next())
        }
        let base = try shot(SceneSettings(style: .porcelain))
        XCTAssertGreaterThan(base.difference(try shot(SceneSettings(style: .graphite)), x: 0..<width, y: 0..<height), 5)
        XCTAssertGreaterThan(base.difference(try shot(SceneSettings(style: .porcelain, effects: .vivid)), x: 0..<width, y: 0..<height), 0.3)
    }

    /// 壞掉的輸入之後恢復正常：狀態沒有殘留，靜止畫面和全新的主題逐像素相同，強烈特效也會收斂。
    func testBadInputLeavesNoTraceAndSettlesToTheSameRestPose() throws {
        let renderer = try makeRenderer(SceneSettings(effects: .vivid)), fresh = try makeRenderer(SceneSettings(effects: .vivid))
        var beat = ScriptedBeat(values: [Float](repeating: 0.9, count: 64))
        for i in 0..<120 { renderer.advance(frame: beat.next(i % 20 == 0 ? .kick : .none), dt: ScriptedBeat.dt) }
        var broken = beat.next(.kick)
        broken.values = [Float](repeating: .nan, count: 64)
        broken.peaks = [Float](repeating: .infinity, count: 3)
        broken.features.bass = .nan
        broken.features.level = .infinity
        for _ in 0..<10 { renderer.advance(frame: broken, dt: 0.05) }
        let silence = SpectrumFrame.silent(bandCount: 64)
        for _ in 0..<180 { renderer.advance(frame: silence, dt: ScriptedBeat.dt) }
        XCTAssertTrue(renderer.isAtRest, "靜音 3 秒內要收斂")
        fresh.advance(frame: silence, dt: ScriptedBeat.dt)
        XCTAssertTrue(try image(renderer, silence).pixels == image(fresh, silence).pixels)
    }

    /// 最大聲、強烈特效、連續大鼓：波前兩側傾角不同，扣掉板厚之後相鄰鰭片之間仍要看得到縫（貼在一起看起來就像互相穿過）。
    func testNeighbouringFinsKeepAGapWhileAKickRacesPast() {
        let frames = MobiusGeometry.frames()
        var motion = MobiusMotion(frames: frames), field = BeatField()
        var beat = ScriptedBeat(values: [Float](repeating: 1, count: 64))
        func lean(_ v: SIMD3<Float>, _ axis: SIMD3<Float>, _ a: Float) -> SIMD3<Float> {
            v * cos(a) + simd_cross(axis, v) * sin(a) + axis * simd_dot(axis, v) * (1 - cos(a))
        }
        var closest = Float.infinity
        for step in 0..<120 {
            let frame = beat.next(step % 20 == 0 ? .kick : .none)
            field.update(frame: frame, dt: ScriptedBeat.dt)
            motion.update(beat: field, frame: frame, amount: 1.6)
            for i in 0..<frames.count {
                let j = (i + 1) % frames.count, f = frames[i], g = frames[j], a = motion.fins[i].a, b = motion.fins[j].a
                let normal = simd_cross(lean(f.width.xyz, f.binormal.xyz, a.z), lean(f.normal.xyz, f.binormal.xyz, a.z))
                let base = g.position.xyz + g.lift.xyz * b.y - f.position.xyz - f.lift.xyz * a.y
                let long = lean(g.width.xyz, g.binormal.xyz, b.z), short = lean(g.normal.xyz, g.binormal.xyz, b.z)
                for x in [-b.x, b.x] {
                    for y in [Float(-0.021), 0.021] {
                        let corner = long * x + short * y, spread = max(0.34, 1 - simd_dot(g.curvature.xyz, corner))
                        closest = min(closest, simd_dot(base + corner, normal) - 0.0104 * (0.15 + 0.85 * spread))
                    }
                }
            }
        }
        XCTAssertGreaterThan(closest, 0.003)
    }
}
