/// 一個和弦：根音、種類與最低音。音級 0...11，0 是 C。
struct Chord: Equatable {
    enum Kind: Int, CaseIterable {
        case major, minor, seventh, majorSeventh, minorSeventh, sixth, minorSixth, sus4, sus2, seventhSus4
        case diminished, diminishedSeventh, halfDiminished, augmented, addNinth, power

        /// 離根音幾個半音；前面是決定大小調的三個音，`colors` 個是後來加上去的。
        var steps: [Int] {
            switch self {
            case .major: [0, 4, 7]
            case .minor: [0, 3, 7]
            case .seventh: [0, 4, 7, 10]
            case .majorSeventh: [0, 4, 7, 11]
            case .minorSeventh: [0, 3, 7, 10]
            case .sixth: [0, 4, 7, 9]
            case .minorSixth: [0, 3, 7, 9]
            case .sus4: [0, 5, 7]
            case .sus2: [0, 2, 7]
            case .seventhSus4: [0, 5, 7, 10]
            case .diminished: [0, 3, 6]
            case .diminishedSeventh: [0, 3, 6, 9]
            case .halfDiminished: [0, 3, 6, 10]
            case .augmented: [0, 4, 8]
            case .addNinth: [0, 4, 7, 2]
            case .power: [0, 7]
            }
        }

        /// 不是一般大小三和弦的那幾個音：要真的在和聲裡彈過才算，不能只是旋律經過、也不能是上一個和弦留下來的。
        var colors: [Int] {
            switch self {
            case .major, .minor, .power: []
            case .sus4: [5]
            case .sus2: [2]
            case .seventhSus4: [5, 10]
            case .diminished: [6]
            case .augmented: [8]
            case .diminishedSeventh, .halfDiminished: [6, steps[3]]
            default: [steps[3]]
            }
        }

        var suffix: String {
            switch self {
            case .major: ""
            case .minor: "m"
            case .seventh: "7"
            case .majorSeventh: "maj7"
            case .minorSeventh: "m7"
            case .sixth: "6"
            case .minorSixth: "m6"
            case .sus4: "sus4"
            case .sus2: "sus2"
            case .seventhSus4: "7sus4"
            case .diminished: "dim"
            case .diminishedSeventh: "dim7"
            case .halfDiminished: "m7♭5"
            case .augmented: "aug"
            case .addNinth: "add9"
            case .power: "5"
            }
        }

        /// 三度音是小三度。
        fileprivate var isMinor: Bool { steps.contains(3) }
    }

    var root: Int
    var kind: Kind
    /// 最低的音；和根音不同時寫在斜線後面。
    var bass: Int

    /// 「Am7」「F♯m」「C/E」。
    var name: String {
        let root = Self.spell(self.root, isMinor: kind.isMinor)
        guard bass != self.root else { return root.text + kind.suffix }
        return root.text + kind.suffix + "/" + bassName(root)
    }

    // MARK: - 記名

    private static let letters: [(name: String, pitch: Int)] = [("C", 0), ("D", 2), ("E", 4), ("F", 5), ("G", 7), ("A", 9), ("B", 11)]
    private struct Spelling {
        /// 0 是 C、1 是 D…；accidental 是升降幾個半音。
        var letter: Int, accidental: Int
        var text: String { Chord.letters[letter].name + (accidental > 0 ? "♯" : accidental < 0 ? "♭" : "") }
    }

    /// 樂譜上最常見的寫法：大調的和弦多用降記號，小調多用升記號。
    private static func spell(_ pitch: Int, isMinor: Bool) -> Spelling {
        if let letter = letters.firstIndex(where: { $0.pitch == pitch }) { return Spelling(letter: letter, accidental: 0) }
        let isSharp = pitch == 6 || (isMinor && (pitch == 1 || pitch == 8))
        let neighbor = letters.firstIndex { $0.pitch == pitch + (isSharp ? -1 : 1) } ?? 0
        return Spelling(letter: neighbor, accidental: isSharp ? 1 : -1)
    }

    /// 最低音照它在和弦裡是第幾度來記：D 的三度音是 F♯，不是 G♭。
    private func bassName(_ root: Spelling) -> String {
        let step = (bass - self.root + 12) % 12, degree = [0, 1, 1, 2, 2, 3, 4, 4, 5, 5, 6, 6][step]
        let letter = (root.letter + degree) % 7
        let accidental = (bass - Self.letters[letter].pitch + 18) % 12 - 6
        return abs(accidental) <= 1 ? Spelling(letter: letter, accidental: accidental).text : Self.spell(bass, isMinor: false).text
    }
}
