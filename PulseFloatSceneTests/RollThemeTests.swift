import PulseFloatCore
@testable import PulseFloatScene
import XCTest

/// 琴譜：每彈一下就是一條音條、名字不互相壓到、左右手與看得到的範圍都穩定，靜音後回到同一排安靜的琴鍵。
@MainActor
final class RollThemeTests: XCTestCase {
    private let dt = 1.0 / 60
    private let silent = SpectrumFrame.silent(bandCount: 64)

    /// 直接推動 `RollMotion`，不畫。
    private struct Player {
        var motion = RollMotion(), beat = BeatField(), index = 0

        mutating func step(down: [Int] = [], strike: [Int] = [], drop: Float = 0, isPlaying: Bool = true) {
            let frame = isPlaying ? RollThemeTests.music(index, down: down, strike: strike, drop: drop) : .silent(bandCount: 64)
            beat.update(frame: frame, dt: 1.0 / 60)
            motion.update(beat: beat, frame: frame)
            index += 1
        }

        mutating func hold(_ down: [Int], seconds: Double) {
            step(down: down, strike: down)
            for _ in 1..<Int(seconds * 60) { step(down: down) }
        }

        var alive: [RollMotion.Bar] { motion.bars.filter(\.isAlive) }
    }

    private nonisolated static func music(_ index: Int, down: [Int] = [], strike: [Int] = [], drop: Float = 0) -> SpectrumFrame {
        var features = AudioFeatures()
        (features.activity, features.time, features.level, features.drop, features.kick) = (1, Double(index) / 60, 0.4, drop, drop)
        let values = [Float](repeating: 0.2, count: 64)
        var notes = [Float](repeating: 0, count: 88), strikes = notes
        for key in down { notes[key] = 0.7 }
        for key in strike { strikes[key] = 0.8 }
        return SpectrumFrame(values: values, peaks: values, bass: 0.2, features: features, notes: notes, strikes: strikes)
    }

    private func makeRenderer() throws -> SceneRenderer {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.setTheme(.roll, settings: SceneSettings(palette: .glacier, quality: .high))
        return renderer
    }

    private func draw(_ renderer: SceneRenderer, _ frame: SpectrumFrame, width: Int = 804, height: Int = 310) throws -> SceneImage {
        try XCTUnwrap(renderer.renderOffscreen(frame: frame, dt: dt, width: width, height: height))
    }

    func testEveryStrikeIsOneBarAndRepeatsStaySeparate() throws {
        var player = Player()
        player.hold([39, 43], seconds: 0.4)
        XCTAssertEqual(player.alive.count, 2)
        // 沒有放開就再彈兩次 C4。
        for _ in 0..<2 {
            player.step(down: [39, 43], strike: [39])
            for _ in 0..<11 { player.step(down: [39, 43]) }
        }
        let repeats = player.alive.filter { $0.key == 39 }.sorted { $0.age > $1.age }
        XCTAssertEqual(repeats.count, 3)
        XCTAssertEqual(player.alive.filter { $0.key == 43 }.count, 1, "沒有再彈的鍵不受影響")
        XCTAssertEqual(repeats.map(\.isHeld), [false, false, true])
        XCTAssertEqual(repeats[0].gone, repeats[1].age, accuracy: 1e-4, "舊的下緣就是新的上緣，畫的時候再留縫")
        player.step()
        XCTAssertTrue(player.alive.allSatisfy { !$0.isHeld })
        // 極短的音：只有起音、沒有持續。
        player.step(strike: [60])
        player.step()
        XCTAssertEqual(player.alive.filter { $0.key == 60 }.count, 1)
    }

    func testNotesWithoutStrikesStillMakeABar() {
        var player = Player()
        for _ in 0..<20 { player.step(down: [50]) }
        XCTAssertEqual(player.alive.count, 1)
    }

    func testEveryKeyHasItsName() {
        let names = (0..<88).map(NoteNames.text)
        XCTAssertEqual(names[0], "A0")
        XCTAssertEqual(names[1], "A♯0")
        XCTAssertEqual(names[33], "F♯3")
        XCTAssertEqual(names[39], "C4")
        XCTAssertEqual(names[48], "A4")
        XCTAssertEqual(names[87], "C8")
        XCTAssertEqual(Set(names).count, 88)
        for key in 0..<88 {
            XCTAssertEqual(names[key].contains("♯"), PianoLayout.keys[key].isBlack)
            XCTAssertTrue((0.6...2).contains(NoteGlyphs.widths[key]), names[key])
        }
    }

    func testHandsSplitAtTheGapSlowlyAndBarsKeepTheirColour() {
        var player = Player(), positions: [Float] = []
        // 左手和弦反覆彈、右手旋律來回走：分界要停在兩手之間。
        let chord = [27, 31, 36], tune = [55, 57, 51, 58, 53, 60]
        for beat in 0..<40 {
            let now = chord + [tune[beat % tune.count]]
            player.step(down: now, strike: now)
            for _ in 0..<14 {
                player.step(down: now)
                positions.append(player.motion.heard.split.position)
            }
        }
        XCTAssertTrue(positions.allSatisfy { abs($0 - HandSplit.home) <= 9 })
        XCTAssertLessThan(zip(positions, positions.dropFirst()).map { abs($0 - $1) }.max() ?? 1, 0.25, "分界慢慢移動")
        let settled = positions.suffix(200)
        XCTAssertLessThan((settled.max() ?? 1) - (settled.min() ?? 0), 0.5, "同一段音樂裡不能一直換")
        XCTAssertTrue(player.alive.allSatisfy { $0.isLeft == ($0.key < 45) })
        // 分界跟著新的音移走之後，已經彈下的音條顏色不變。
        let before = player.alive.filter { $0.key == 36 }.map(\.isLeft)
        player.hold([33, 60], seconds: 0.5)
        XCTAssertEqual(player.alive.filter { $0.key == 36 }.map(\.isLeft).suffix(before.count).allSatisfy { $0 }, true)
    }

    func testViewWidensAtOnceNarrowsLateAndNeverJitters() {
        var player = Player()
        func span() -> Float { player.motion.view.high - player.motion.view.low }
        player.hold([39, 51], seconds: 1)
        let base = span(), home = player.motion.view.low
        XCTAssertEqual(base, 28.7, accuracy: 0.1, "402 pt 約四個八度")
        for step in 0..<120 { player.step(down: [36 + step / 10], strike: step % 10 == 0 ? [36 + step / 10] : []) }
        XCTAssertEqual(player.motion.view.low, home, "音都在裡面就一動也不動")
        // 很低的音。
        player.hold([4], seconds: 0.35)
        let x = PianoLayout.keys[4].x
        XCTAssertLessThan(player.motion.view.low, x - 1, "0.35 秒內就看得到")
        XCTAssertGreaterThanOrEqual(player.motion.view.high, PianoLayout.keys[51].x)
        let wide = span()
        player.hold([48], seconds: 5)
        XCTAssertGreaterThanOrEqual(span(), wide - 0.01, "幾秒之內不收")
        var last = span(), narrowed = 0.0
        for _ in 0..<600 {
            player.step(down: [48])
            XCTAssertLessThanOrEqual(span(), last + 1e-3, "只會收，不會來回")
            narrowed = max(narrowed, Double(last - span()))
            last = span()
        }
        XCTAssertEqual(last, base, accuracy: 0.05)
        XCTAssertLessThan(narrowed, 0.45, "慢慢收")
        player.motion.fit(SIMD2(900, 300))
        XCTAssertEqual(RollView.span(900), 52, "夠寬就整排 88 鍵")
        XCTAssertEqual(RollView.span(100), 14)
    }

    func testAllEightyEightKeysAtOnce() throws {
        var player = Player()
        let all = Array(0..<88)
        player.hold(all, seconds: 0.6)
        XCTAssertEqual(player.alive.count, 88)
        XCTAssertEqual(player.motion.view.high - player.motion.view.low, 52, accuracy: 0.1)
        // 留下來的名字誰也不壓到誰，而且每個八度都還有名字。
        let size = player.motion.nameSize, white = 402 / player.motion.view.goalSpan
        let named = player.alive.filter { !$0.isCrowded }
        XCTAssertGreaterThan(named.count, 30)
        for a in named {
            for b in named where a.key < b.key {
                let apart = abs(PianoLayout.keys[a.key].x - PianoLayout.keys[b.key].x) * white / size
                let rows = abs(RollMotion.nameOffset(a) - RollMotion.nameOffset(b))
                XCTAssertTrue(apart >= (NoteGlyphs.widths[a.key] + NoteGlyphs.widths[b.key]) * 0.5 || rows >= 0.82, "\(NoteNames.text(a.key)) \(NoteNames.text(b.key))")
            }
        }
        let renderer = try makeRenderer()
        for index in 0..<40 { _ = try draw(renderer, Self.music(index, down: all, strike: index % 8 == 0 ? all : [])) }
        XCTAssertNil(GPUContext.shared?.lastError)
    }

    func testANameThatDoesNotFitShowsOnlyWhileHeldAndTheOneBelowComesBack() {
        var player = Player()
        // 同一個鍵隔 0.1 秒又彈了一次：兩個名字放不下。
        player.hold([39], seconds: 0.1)
        player.hold([39], seconds: 0.2)
        let held = player.alive.first { $0.isHeld }, old = player.alive.first { !$0.isHeld }
        XCTAssertEqual(held?.isCrowded, true)
        XCTAssertEqual(held?.name ?? 0, 1, accuracy: 0.02)
        XCTAssertEqual(old?.name ?? 1, 0, accuracy: 0.02, "按著的時候只看得到新的名字")
        for _ in 0..<40 { player.step() }
        XCTAssertEqual(player.alive.first { $0.isCrowded }?.name ?? 1, 0, accuracy: 0.02)
        XCTAssertEqual(player.alive.first { !$0.isCrowded }?.name ?? 0, 1, accuracy: 0.02)
    }

    func testSlotsAreReusedAndTheNewestStrikeIsNeverLost() {
        var player = Player()
        for strike in 0..<1500 {
            let key = (strike * 7) % 88, other = (strike * 11 + 40) % 88
            player.step(down: [key, other], strike: [key, other])
            XCTAssertTrue(player.alive.contains { $0.key == key && $0.age == 0 })
            XCTAssertLessThanOrEqual(player.alive.count, RollMotion.capacity)
        }
        for _ in 0..<200 { player.step() }
        XCTAssertTrue(player.alive.isEmpty, "走到最上面就讓出位置")
    }

    func testAStrikeLightsItsKeyOnTheSameFrame() throws {
        let plain = try makeRenderer(), played = try makeRenderer()
        for index in 0..<30 { _ = try draw(plain, Self.music(index)); _ = try draw(played, Self.music(index)) }
        let a = try draw(plain, Self.music(30)), b = try draw(played, Self.music(30, down: [39], strike: [39]))
        func change(_ x: ClosedRange<Int>, _ y: ClosedRange<Int>) -> Double {
            var sum = 0, count = 0
            for row in y { for column in x { for channel in 0..<3 {
                let i = (row * a.width + column) * 4 + channel
                sum += abs(Int(a.pixels[i]) - Int(b.pixels[i])); count += 1
            } } }
            return Double(sum) / Double(count)
        }
        // 中央 C 在正中間，琴鍵佔下面兩成多。
        XCTAssertGreaterThan(change(394...410, 245...290), 25, "整個鍵亮起來")
        XCTAssertGreaterThan(change(394...410, 215...235), 8, "鍵的上緣有光")
        XCTAssertLessThan(change(600...780, 20...290), 0.5)
    }

    func testRestsWithinThreeSecondsOnTheSamePictureEvenDuringADrop() throws {
        let fresh = try makeRenderer(), renderer = try makeRenderer()
        let opened = try draw(fresh, silent)
        XCTAssertTrue(fresh.isAtRest)
        XCTAssertGreaterThan(opened.visibleRatio, 0.1)
        for drop in [false, true] {
            // 音跑到很低的地方，畫面已經打開。
            for index in 0..<60 { _ = try draw(renderer, Self.music(index, down: [3, 44, 80], strike: index % 9 == 0 ? [3, 44, 80] : [])) }
            _ = try draw(renderer, Self.music(60, down: [44], strike: [44], drop: drop ? 1 : 0))
            for _ in 0..<180 { _ = try draw(renderer, silent) }
            XCTAssertTrue(renderer.isAtRest, "爆點 \(drop)")
            XCTAssertTrue(try draw(renderer, silent).pixels == opened.pixels, "爆點 \(drop)")
        }
    }

    func testNotesStruckDuringTheDropAreKept() {
        var player = Player()
        player.hold([40], seconds: 0.5)
        player.step()
        player.step(down: [44], strike: [44], drop: 1)
        for _ in 0..<90 { player.step() }
        XCTAssertFalse(player.alive.contains { $0.key == 40 }, "爆點之前的音條炸成火花")
        XCTAssertTrue(player.alive.contains { $0.key == 44 }, "爆點當下彈的音照常往上走")
    }

    func testANoteHeldThroughTheDropLivesOnAfterItIsReleased() {
        for wait in [30, 72] {
            var player = Player()
            player.hold([40], seconds: 0.5)
            player.step(down: [40], drop: 1)
            for _ in 0..<wait { player.step(down: [40]) }
            for _ in 0..<170 {
                player.step()
                XCTAssertTrue(player.alive.contains { $0.key == 40 && !$0.isLoose }, "爆點後 \(wait) 幀放開")
            }
            for _ in 0..<15 { player.step() }
            XCTAssertTrue(player.alive.isEmpty)
        }
    }

    func testAChordsNamesShareOneRowUnlessTheyWouldTouch() {
        var player = Player()
        // D 大三和弦：中間是黑鍵。
        player.hold([41, 45, 48], seconds: 0.1)
        XCTAssertEqual(player.alive.map(RollMotion.nameOffset), [0.53, 0.53, 0.53])
        player = Player()
        player.hold([39, 40], seconds: 0.1)
        let rows = player.alive.map(RollMotion.nameOffset)
        XCTAssertGreaterThanOrEqual(abs(rows[0] - rows[1]), 0.82, "緊鄰的黑鍵往上讓一行")
    }

    func testNamesStayInsideTheirOwnBarsAndNeverPileUp() {
        var player = Player()
        // 同一個鍵一再重彈、中間不留空隙，隔壁的黑鍵同時按著。
        for beat in 0..<9 {
            let now = beat % 3 == 0 ? [39, 40, 53] : [39, 53]
            player.step(down: now, strike: now)
            for _ in 0..<50 {
                player.step(down: now)
                let bars = player.alive.filter { $0.name > 0.5 && player.motion.nameFade($0) > 0.6 }
                let flow = 155 * RollStage.lane / RollMotion.travel / player.motion.lettering
                for a in bars {
                    let row = player.motion.nameRow(a), end = (RollMotion.travel - max(0, a.gone)) * flow
                    // 剛彈下時音條還沒有名字高，名字寫在琴鍵上。
                    XCTAssertTrue(row > 0 && row < end + 0.54, "\(NoteNames.text(a.key)) \(row) \(end)")
                    for b in bars where a.seed < b.seed && abs(a.key - b.key) < 2 {
                        XCTAssertGreaterThan(abs(row - player.motion.nameRow(b)), 0.75, "\(NoteNames.text(a.key)) \(NoteNames.text(b.key))")
                    }
                }
            }
        }
    }

    func testALongNoteKeepsItsNameAsLongAsItsBarIsVisible() {
        var player = Player()
        player.hold([39, 40, 60], seconds: 4)
        let rows = player.alive.filter { $0.key < 50 }.map(player.motion.nameRow)
        XCTAssertEqual(rows.min() ?? 0, 0.75, accuracy: 0.01, "名字停在上緣")
        XCTAssertGreaterThanOrEqual(abs(rows[0] - rows[1]), 0.82, "停下來也不能疊在一起")
        // 放開兩秒後音條還在畫面上。
        for _ in 0..<120 { player.step() }
        XCTAssertEqual(player.alive.count, 3)
        for bar in player.alive {
            XCTAssertEqual(bar.name, 1)
            XCTAssertGreaterThan(player.motion.nameFade(bar), 0.8)
        }
    }

    func testNamesChangeSizeGraduallyWhenTheViewOpens() {
        var player = Player()
        player.hold([39], seconds: 0.5)
        let before = player.motion.lettering
        XCTAssertEqual(before, player.motion.nameSize)
        var last = before
        player.step(down: [4, 84], strike: [4, 84])
        XCTAssertLessThan(player.motion.nameSize, before - 1)
        for _ in 0..<60 {
            XCTAssertLessThan(abs(player.motion.lettering - last), 0.5)
            last = player.motion.lettering
            player.step(down: [4, 84])
        }
        XCTAssertEqual(player.motion.lettering, player.motion.nameSize)
    }
}
