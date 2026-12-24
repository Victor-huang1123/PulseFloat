import PulseFloatCore
@testable import PulseFloatScene
import XCTest

/// 晶片主題專屬的測試：繞線合法（不短路、走線方向正確、重繞候選可以任意組合）、時脈樹等長、
/// 大鼓的光在拍點上而且只亮一次、金屬層平滑地張開與落回、樓永遠在金屬底下、重繞一次一條、爆點的第一下最強。
@MainActor
final class ChipThemeTests: XCTestCase {
    private let dt = 1.0 / 60

    func testRoutingIsLegalForEveryCombinationOfAlternatives() {
        let layout = ChipLayout()
        XCTAssertGreaterThan(Set(layout.routes.map(\.net)).count, 200)
        XCTAssertEqual(layout.reroutes.count, 24)
        // 每一格只能有一條線；同一條線的不同候選只能共用兩端接腳正上方的 via。
        var owner: [Int: (net: Int, alternative: Int)] = [:]
        var taps = Set<Int>()
        for tap in layout.taps {
            var layer = 0
            while layer < ChipGrid.layers {
                taps.insert(ChipGrid.index(ChipLayout.column(Int(tap.at.x)), ChipLayout.track(Int(tap.at.y)), layer))
                layer += 1
            }
        }
        for route in layout.routes {
            guard let first = route.path.first, let last = route.path.last else { return XCTFail("空的路徑") }
            XCTAssertEqual(first.layer, -1)
            XCTAssertEqual(last.layer, -1)
            for (a, b) in zip(route.path, route.path.dropFirst()) where a.layer == b.layer {
                XCTAssertTrue(a.layer % 2 == 0 ? a.y == b.y : a.x == b.x, "第 \(a.layer) 層的走線方向錯誤")
            }
            _ = ChipGrid.walk(route.path) { node, _ in
                let key = ChipGrid.index(node.x, node.y, node.layer)
                XCTAssertFalse(taps.contains(key), "訊號線穿過時脈樹的 via")
                if let other = owner[key] {
                    let isPin = (node.x == first.x && node.y == first.y) || (node.x == last.x && node.y == last.y)
                    XCTAssertTrue(other.net == route.net && (other.alternative == route.alternative || isPin), "\(other) 與 \(route.net) 短路")
                }
                owner[key] = (route.net, route.alternative)
                return true
            }
        }
    }

    func testClockTreeReachesEveryLeafAtTheSameDistance() {
        let layout = ChipLayout()
        let leaves = layout.taps.filter { $0.level == ChipLayout.clockSpans.count }
        XCTAssertEqual(leaves.count, 32)
        for leaf in leaves { XCTAssertEqual(leaf.distance, ChipLayout.clockReach) }
    }

    func testDropSceneStartsFromTheTensionAndLandsWhereItBegan() {
        // 著色器把總長（整數）與起點（小數）包在同一個數字裡。
        for route in ChipLayout().routes {
            for (a, b) in zip(route.path, route.path.dropFirst()) {
                XCTAssertEqual([a.x != b.x, a.y != b.y, a.layer != b.layer].filter { $0 }.count, 1, "相鄰兩點只差一個軸，弧長才會是整數")
            }
        }
        for gate: Float in [0, 0.4, 1] {
            func scene(_ age: Float, strength: Float = 1) -> ChipDrop { ChipDrop(gate: gate, drop: BeatPulse(age: age, strength: strength, seed: 0.3)) }
            let before = scene(0, strength: 0)
            XCTAssertEqual(scene(0).stretch(amount: 1), before.stretch(amount: 1), accuracy: 1e-4)
            XCTAssertEqual(scene(0).zoom, before.zoom, accuracy: 1e-4)
            XCTAssertGreaterThan(scene(0.4).stretch(amount: 1), 1.6, "金屬層要明顯拉開")
            // 最上層離地 7 單位、一單位約 2.25 pt：整場戲裡一幀都不能跳（張力在一秒後歸零，那時不能看得出來）。
            for amount: Float in [1, 2] {
                let top = (0...144).map { i in
                    let age = Float(i) / 60, now = ChipDrop(gate: age > 1 ? 0 : gate, drop: BeatPulse(age: age, strength: 1, seed: 0.3))
                    return (7 + now.hover(playing: 1)) * now.stretch(amount: amount) * 2.25
                }
                for (i, step) in zip(top, top.dropFirst()).enumerated() { XCTAssertLessThan(abs(step.1 - step.0), 2.3, "第 \(i) 幀") }
            }
            let end = scene(BeatField.dropLifetime)
            XCTAssertEqual(end.stretch(amount: 1.6), 1, accuracy: 1e-3)
            XCTAssertEqual(end.zoom, 1, accuracy: 1e-3)
            XCTAssertEqual(end.yaw, 0, accuracy: 1e-3)
            XCTAssertEqual(end.supply, 1, accuracy: 1e-3)
            for reach: Float in [0, 1] {
                XCTAssertEqual(scene(0).surge(reach: reach), 0, accuracy: 1e-3)
                XCTAssertGreaterThan(scene(0.12).surge(reach: reach), 0.6, "0.1 秒左右整座城就要升起來")
                XCTAssertEqual(end.surge(reach: reach), 0, accuracy: 1e-3)
            }
        }
    }

    func testSettlesWithinThreeSecondsAndStaysPixelIdentical() throws {
        let renderer = try XCTUnwrap(SceneRenderer()), audio = DemoAudio(seed: 9)
        renderer.setTheme(.chip, settings: SceneSettings(force: 1.6))
        while audio.seconds < 9 { renderer.advance(frame: audio.next(dt: dt), dt: dt) }
        audio.program = .silence
        while audio.seconds < 12 { renderer.advance(frame: audio.next(dt: dt), dt: dt) }
        XCTAssertTrue(renderer.isAtRest)
        let a = try XCTUnwrap(renderer.renderOffscreen(frame: audio.next(dt: dt), dt: dt, width: 402, height: 155))
        let b = try XCTUnwrap(renderer.renderOffscreen(frame: audio.next(dt: dt), dt: dt, width: 402, height: 155))
        XCTAssertTrue(a.pixels == b.pixels)
    }

    // MARK: 光

    private func frame(kick: Float = 0, snap: Float = 0, drop: Float = 0, tension: Float = 0) -> SpectrumFrame {
        let values = [Float](repeating: 0.02, count: 64)
        var f = AudioFeatures()
        f.activity = 1
        (f.kick, f.snap, f.drop, f.tension) = (kick, snap, drop, tension)
        return SpectrumFrame(values: values, peaks: values, bass: 0, features: f)
    }

    /// 從第一下（frames 的第 0 幀）起，每一幀在某幾欄的平均亮度。
    private func brightness(_ frames: [SpectrumFrame], tension: Float = 0, every step: Int = 1, columns: Range<Int> = 0..<402) throws -> [Double] {
        let renderer = try XCTUnwrap(SceneRenderer()), width = 402, height = 155
        renderer.setTheme(.chip, settings: SceneSettings())
        var i = 0
        while i < 120 { renderer.advance(frame: frame(tension: tension), dt: dt); i += 1 }
        var made: [Double] = []
        for (i, frame) in frames.enumerated() {
            guard i % step == 0 else { renderer.advance(frame: frame, dt: dt); continue }
            let image = try XCTUnwrap(renderer.renderOffscreen(frame: frame, dt: dt, width: width, height: height))
            var sum = 0
            for y in 0..<height { for x in columns { sum += Int(image.pixels[(y * width + x) * 4 + 1]) } }
            made.append(Double(sum) / Double(height * columns.count))
        }
        return made
    }

    func testKickIsOneFlashOnTheBeat() throws {
        let calm = [SpectrumFrame](repeating: frame(), count: 30)
        func gain(_ columns: Range<Int>) throws -> [Double] {
            zip(try brightness([frame(kick: 1)] + calm.dropFirst(), columns: columns), try brightness(calm, columns: columns)).map { $0 - $1 }
        }
        let light = try gain(0..<402), peak = try XCTUnwrap(light.max()), at = try XCTUnwrap(light.firstIndex(of: peak))
        XCTAssertLessThanOrEqual(at, 3, "60 ms 內就要最亮：\(light)")
        XCTAssertGreaterThan(light[0], peak * 0.5, "打下的那一幀就看得到")
        XCTAssertLessThan(try XCTUnwrap(light[10...].max()), peak * 0.6, "後面不能再亮一次")
        XCTAssertLessThan(try XCTUnwrap(light[22...].max()), peak * 0.08, "0.37 秒後已經熄滅")
        for i in (at + 1)..<light.count { XCTAssertLessThanOrEqual(light[i], light[i - 1] + peak * 0.03, "第 \(i) 幀又變亮") }
        // 由中央往外：當下根節點那一帶最亮，但最外側的葉節點也已經亮了。
        let root = try gain(175..<225), leaves = try gain(30..<70)
        XCTAssertGreaterThan(root[0], leaves[0])
        XCTAssertGreaterThan(leaves[0], (leaves.max() ?? 0) * 0.3)
    }

    func testDropIsStrongestInItsFirstTenthOfASecond() throws {
        var frames = [SpectrumFrame](repeating: frame(), count: 140)
        frames[0] = frame(kick: 1, drop: 1)
        let light = try brightness(frames, tension: 1, every: 2), peak = try XCTUnwrap(light.max())
        XCTAssertLessThanOrEqual(try XCTUnwrap(light.firstIndex(of: peak)), 3, "0.1 秒內最亮：\(light)")
        XCTAssertLessThan(try XCTUnwrap(light[15...].max()), peak * 0.75)
    }

    // MARK: 動作

    func testMetalOpensAndLandsWithoutJumping() {
        // 402×155 pt 時，一單位的高度大約是 2.25 pt。
        let scale: Float = 2.25, layout = ChipLayout()
        func path(_ hits: [Int: Float], layer: Int, amount: Float) -> [Float] {
            var beat = BeatField()
            let motion = ChipMotion(netCount: 0, buildings: layout.buildings)
            return (0..<60).map { i in
                beat.update(frame: frame(kick: hits[i] ?? 0), dt: dt)
                return motion.lift(layer: layer, beat: beat, amount: amount) * scale
            }
        }
        for amount: Float in [1, 2] {
            for hits: [Int: Float] in [[0: 1], [0: 1, 7: 0.9], [0: 0.8, 3: 1, 12: 1]] {
                for layer in 0..<6 {
                    let y = path(hits, layer: layer, amount: amount)
                    for (a, b) in zip(y, y.dropFirst()) { XCTAssertLessThan(abs(b - a), 2.1, "一幀不能移動超過約 2 pt") }
                    XCTAssertEqual(y[0], 0, accuracy: 1e-4)
                    XCTAssertEqual(y[59], 0, accuracy: 1e-4)
                }
            }
        }
        let top = path([0: 1], layer: 5, amount: 1), low = path([0: 1], layer: 0, amount: 1), weak = path([0: 0.4], layer: 5, amount: 1)
        let peak = top.max() ?? 0, at = top.firstIndex(of: peak) ?? 0
        XCTAssertGreaterThan(peak, 3.5, "重拍要看得出來在跳")
        XCTAssertTrue((3...6).contains(at), "60...100 ms 升到最高")
        XCTAssertLessThan(top[26], peak * 0.01, "約 0.4 秒落回")
        XCTAssertLessThan(low.max() ?? 0, peak * 0.3)
        XCTAssertLessThan(weak.max() ?? 0, peak * 0.2, "輕的一下只是一次呼吸")
    }

    func testBuildingsAreSeparateAndStayBelowTheMetal() {
        let layout = ChipLayout(), buildings = layout.buildings
        XCTAssertGreaterThan(buildings.count, 80)
        XCTAssertEqual(buildings.filter { $0.macro != nil }.count, layout.macros.count)
        for (i, a) in buildings.enumerated() {
            XCTAssertTrue(a.rect.x < a.rect.z && a.rect.y < a.rect.w)
            for b in buildings[(i + 1)...] {
                XCTAssertTrue(a.rect.z <= b.rect.x || b.rect.z <= a.rect.x || a.rect.w <= b.rect.y || b.rect.w <= a.rect.y, "\(a.rect) 與 \(b.rect) 重疊")
            }
        }
        var city = ChipCity(buildings: buildings), roofs = [SIMD4<Float>](repeating: .zero, count: buildings.count)
        var last = city.levels, biggest: Float = 0
        for i in 0..<240 {
            // 每半秒忽大忽小的頻譜。
            city.update(bands: [Float](repeating: i % 30 < 8 ? 1 : 0.2, count: 64), dt: Float(dt))
            for (a, b) in zip(last, city.levels) { biggest = max(biggest, abs(a - b)) }
            last = city.levels
            city.fill(&roofs, low: 1.5, high: 3.2, scene: ChipDrop(gate: 0, drop: BeatPulse(age: 0.3, strength: 1, seed: 0)))
            for (roof, building) in zip(roofs, buildings) { XCTAssertLessThan(roof.x, building.macro == nil ? 1.5 : 3.2) }
        }
        XCTAssertLessThan(biggest, 0.25, "升降沒有單幀的跳動")
        for _ in 0..<170 { city.update(bands: [Float](repeating: 0, count: 64), dt: Float(dt)) }
        XCTAssertTrue(city.isStill)
    }

    func testReroutesOneNetAtATimeOnStrongSnaresOnly() {
        let layout = ChipLayout()
        func starts(_ strength: Float) -> Int {
            var beat = BeatField(), motion = ChipMotion(netCount: 24, buildings: layout.buildings), count = 0
            for i in 0..<600 {
                let before = motion.current
                beat.update(frame: frame(snap: i % 15 == 0 ? strength : 0), dt: dt)
                motion.update(frame: frame(), beat: beat)
                let changed = zip(before, motion.current).filter { $0 != $1 }.count
                XCTAssertLessThanOrEqual(changed, 1)
                count += changed
            }
            return count
        }
        XCTAssertEqual(starts(0.5), 0, "hi-hat 與輕的小鼓不拆線")
        XCTAssertTrue((3...5).contains(starts(1)), "十秒裡最多每兩秒一條")
    }
}
