import Foundation
@testable import PulseFloatScene
import XCTest

/// 和弦名：記名、整組彈下與分散彈下都認得、旋律不會讓名字跳來跳去、安靜之後忘掉。
final class ChordTests: XCTestCase {
    /// 一幀一幀地彈：把要按的鍵放進去，回傳過程中換過的名字。
    private struct Player {
        var reader = ChordReader()
        private var keys = [HeardKeys.Key](repeating: HeardKeys.Key(), count: HeardKeys.count)
        private(set) var names: [String] = []

        /// 放開 lifted，按下 pressed，再過 seconds 秒。
        mutating func play(_ pressed: [Int], lifting lifted: [Int]? = nil, for seconds: Double, isPlaying: Bool = true) {
            for key in lifted ?? Array(keys.indices) { keys[key].level = 0 }
            for key in pressed { (keys[key].level, keys[key].strike) = (0.6, 0.6) }
            for _ in 0..<Int(seconds * 60) {
                reader.update(keys, isPlaying: isPlaying, dt: 1 / 60)
                for i in keys.indices { keys[i].strike = 0 }
                if let name = reader.chord?.name, name != names.last { names.append(name) }
            }
        }
    }

    /// 音名的鍵：60 是中央 C（索引 39）。
    private func keys(_ midi: [Int]) -> [Int] { midi.map { $0 - 21 } }

    func testNamesAreSpelledTheWayMusiciansWriteThem() {
        func name(_ root: Int, _ kind: Chord.Kind, _ bass: Int? = nil) -> String { Chord(root: root, kind: kind, bass: bass ?? root).name }
        XCTAssertEqual((0..<12).map { name($0, .major) }, ["C", "D♭", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"])
        XCTAssertEqual((0..<12).map { name($0, .minor) }, ["Cm", "C♯m", "Dm", "E♭m", "Em", "Fm", "F♯m", "Gm", "G♯m", "Am", "B♭m", "Bm"])
        XCTAssertEqual(name(2, .major, 6), "D/F♯")
        XCTAssertEqual(name(8, .major, 0), "A♭/C")
        XCTAssertEqual(name(4, .seventh, 8), "E7/G♯")
        XCTAssertEqual(name(0, .seventh, 10), "C7/B♭")
        XCTAssertEqual(name(6, .major, 10), "F♯/A♯")
        XCTAssertEqual(name(1, .major, 5), "D♭/F")
        XCTAssertEqual(name(9, .minorSeventh, 7), "Am7/G")
        XCTAssertEqual(name(11, .halfDiminished), "Bm7♭5")
        // 每一種寫法的每一個字都有字形。
        for kind in Chord.Kind.allCases {
            for root in 0..<12 {
                let text = name(root, kind, (root + 1) % 12)
                XCTAssertEqual(NoteGlyphs.line(Chord(root: root, kind: kind, bass: (root + 1) % 12)).count, text.count, text)
            }
        }
    }

    func testBlockChordsInEveryKey() {
        for kind in Chord.Kind.allCases where ![.sixth, .minorSixth, .power].contains(kind) {
            for root in 0..<12 {
                var player = Player()
                // 左手根音，右手整個和弦。
                player.play(keys([36 + root] + kind.steps.map { 60 + root + $0 % 12 }), for: 0.4)
                XCTAssertEqual(player.reader.chord, Chord(root: root, kind: kind, bass: root), "\(kind) \(root)")
                XCTAssertGreaterThan(player.reader.presence, 0.9)
            }
        }
        // 低音換成三度音。
        var player = Player()
        player.play(keys([40, 60, 64, 67]), for: 0.4)
        XCTAssertEqual(player.names, ["C/E"])
        // 一直沒有三度音，才是強力和弦。
        player = Player()
        for _ in 0..<16 { player.play(keys([40, 47, 52]), for: 0.25) }
        XCTAssertEqual(player.names, ["E", "E5"])
    }

    func testBrokenChordsHighOnTheKeyboardAreNotMistakenForAMelody() {
        var player = Player()
        // 巴哈 C 大調前奏曲的開頭。
        for (notes, name) in [([60, 64, 67, 72, 76, 67, 72, 76], "C"), ([60, 62, 69, 74, 77, 69, 74, 77], "Dm7/C"), ([59, 62, 67, 74, 77, 67, 74, 77], "G7/B")] {
            for _ in 0..<2 { for note in notes { player.play(keys([note]), lifting: keys([note, 62, 64].filter { $0 == note } + Array(65...80)) + (note == notes[0] ? keys(Array(59...64)) : []), for: 0.2) } }
            XCTAssertEqual(player.reader.chord?.root, ["C": 0, "Dm7/C": 2, "G7/B": 7][name], "\(name) \(player.names)")
            XCTAssertGreaterThan(player.reader.presence, 0.9, name)
        }
    }

    func testBrokenChordsAreGatheredOneNoteAtATime() {
        var player = Player()
        // C、Am、F、G，左手分散：根音、五度、八度、三度。
        for (bar, notes) in [[36, 43, 48, 52], [33, 40, 45, 48], [29, 36, 41, 45], [31, 38, 43, 47]].enumerated() {
            for turn in 0..<2 {
                for note in notes { player.play(keys([note]), for: 0.25) }
                if turn == 0 { XCTAssertEqual(player.reader.chord?.name, ["C", "Am", "F", "G"][bar]) }
            }
            XCTAssertEqual(player.reader.chord?.name, ["C", "Am", "F", "G"][bar])
        }
        XCTAssertLessThanOrEqual(player.names.count, 6, "\(player.names)")
    }

    func testMelodyOverAHeldChordKeepsTheName() {
        var player = Player()
        player.play(keys([36, 43, 52, 55, 60]), for: 0.5)
        for note in [76, 74, 72, 74, 76, 77, 79, 81, 79, 77, 76, 74, 71, 72] { player.play(keys([note]), lifting: keys(Array(70...84)), for: 0.2) }
        XCTAssertEqual(player.names, ["C"])
    }

    func testScalesAreNotNamed() {
        var player = Player()
        for note in [36, 43, 48, 52, 55, 48, 52, 55] { player.play(keys([note]), for: 0.12) }
        XCTAssertEqual(player.reader.chord?.name, "C")
        XCTAssertGreaterThan(player.reader.presence, 0.9)
        for _ in 0..<2 { for note in [48, 50, 52, 53, 55, 57, 59, 60, 59, 57, 55, 53, 52, 50] { player.play(keys([note]), for: 0.12) } }
        XCTAssertLessThan(player.reader.presence, 0.05)
    }

    func testSilenceHidesTheNameAndForgets() {
        var player = Player()
        player.play(keys([45, 57, 60, 64]), for: 0.4)
        XCTAssertEqual(player.reader.chord?.name, "Am")
        player.play([], for: 3, isPlaying: false)
        XCTAssertEqual(player.reader.presence, 0)
        XCTAssertNil(player.reader.chord)
        // 只有一個音說不出是什麼和弦。
        player.play(keys([60]), for: 1)
        XCTAssertNil(player.reader.chord)
    }
}
