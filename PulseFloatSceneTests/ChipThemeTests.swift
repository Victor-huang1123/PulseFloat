import PulseFloatCore
@testable import PulseFloatScene
import XCTest

/// 晶片主題專屬的測試：繞線合法（不短路、走線方向正確、重繞候選可以任意組合）、時脈樹等長、大鼓脈衝由根節點走到葉節點。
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
            let end = scene(BeatField.dropLifetime)
            XCTAssertEqual(end.stretch(amount: 1.6), 1, accuracy: 1e-3)
            XCTAssertEqual(end.zoom, 1, accuracy: 1e-3)
            XCTAssertEqual(end.yaw, 0, accuracy: 1e-3)
        }
    }

    func testSettlesWithinThreeSecondsAndStaysPixelIdentical() throws {
        let renderer = try XCTUnwrap(SceneRenderer()), audio = DemoAudio(seed: 9)
        renderer.setTheme(.chip, settings: SceneSettings(effects: .vivid))
        while audio.seconds < 9 { renderer.advance(frame: audio.next(dt: dt), dt: dt) }
        audio.program = .silence
        while audio.seconds < 12 { renderer.advance(frame: audio.next(dt: dt), dt: dt) }
        XCTAssertTrue(renderer.isAtRest)
        let a = try XCTUnwrap(renderer.renderOffscreen(frame: audio.next(dt: dt), dt: dt, width: 402, height: 155))
        let b = try XCTUnwrap(renderer.renderOffscreen(frame: audio.next(dt: dt), dt: dt, width: 402, height: 155))
        XCTAssertTrue(a.pixels == b.pixels)
    }

    func testKickLightsTheRootFirstAndTheLeavesLater() throws {
        func frame(kick: Float) -> SpectrumFrame {
            let values = [Float](repeating: 0.02, count: 64)
            var f = AudioFeatures()
            f.activity = 1
            f.kick = kick
            return SpectrumFrame(values: values, peaks: values, bass: 0, features: f)
        }
        let width = 804, height = 310
        /// 大鼓後第 frames 幀，中央（根節點附近）與最外側葉節點一帶比沒有大鼓時亮多少。
        func gain(after frames: Int) throws -> (root: Int, leaves: Int) {
            let hit = try XCTUnwrap(SceneRenderer()), calm = try XCTUnwrap(SceneRenderer())
            for renderer in [hit, calm] {
                renderer.setTheme(.chip, settings: SceneSettings())
                var i = 0
                while i < 60 { renderer.advance(frame: frame(kick: 0), dt: dt); i += 1 }
            }
            hit.advance(frame: frame(kick: 1), dt: dt)
            calm.advance(frame: frame(kick: 0), dt: dt)
            var i = 0
            while i < frames {
                hit.advance(frame: frame(kick: 0), dt: dt)
                calm.advance(frame: frame(kick: 0), dt: dt)
                i += 1
            }
            let a = try XCTUnwrap(hit.renderOffscreen(frame: frame(kick: 0), dt: dt, width: width, height: height))
            let b = try XCTUnwrap(calm.renderOffscreen(frame: frame(kick: 0), dt: dt, width: width, height: height))
            func light(_ image: SceneImage, _ columns: Range<Int>) -> Int {
                var sum = 0
                for y in 30..<280 { for x in columns { sum += Int(image.pixels[(y * width + x) * 4 + 1]) } }
                return sum / columns.count
            }
            return (light(a, 350..<450) - light(b, 350..<450), light(a, 60..<140) - light(b, 60..<140))
        }
        let early = try gain(after: 0), late = try gain(after: 17)
        XCTAssertGreaterThan(early.root, 300, "大鼓的下一幀根節點就要亮")
        XCTAssertGreaterThan(early.root, early.leaves * 3)
        XCTAssertGreaterThan(late.leaves, 300, "脈衝要走到葉節點")
        XCTAssertGreaterThan(late.leaves, early.leaves * 3)
    }
}
