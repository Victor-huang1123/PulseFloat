import Foundation
import PulseFloatCore
import PulseFloatScene

/// 打字輸入的樂譜：`--score` 用它換掉分析器聽到的音，看琴鍵類主題時音符一定是對的。
/// 頻譜與能量不是編出來的：樂譜先合成成鋼琴似的聲音，再走和真實音樂同一條分析路徑，影片裡聽到的也是它。
struct Score {
    struct Note {
        /// 0 是 A0。
        let key: Int
        let start, length: Double
        let force: Float
    }

    private(set) var notes: [Note] = []
    /// 全長（秒）；播完接回開頭。
    private(set) var seconds: Double = 0

    static let names = ["prelude", "ballad", "storm"]

    static func named(_ name: String) -> Score? {
        switch name {
        case "prelude": prelude
        case "ballad": ballad
        case "storm": storm
        default: nil
        }
    }

    // MARK: - 樂曲

    /// 巴哈《平均律》第一冊 C 大調前奏曲 BWV 846：每小節五個音，前兩個按著不放，後三個來回分解。
    private static var prelude: Score {
        let bars = ["C4 E4 G4 C5 E5", "C4 D4 A4 D5 F5", "B3 D4 G4 D5 F5", "C4 E4 G4 C5 E5", "C4 E4 A4 E5 A5", "C4 D4 F#4 A4 D5", "B3 D4 G4 D5 G5",
                    "B3 C4 E4 G4 C5", "A3 C4 E4 G4 C5", "D3 A3 D4 F#4 C5", "G3 B3 D4 G4 B4", "G3 Bb3 E4 G4 C#5", "F3 A3 D4 A4 D5", "F3 Ab3 D4 F4 B4"]
        var score = Score()
        let step = 60.0 / 66 / 4
        for bar in bars {
            let keys = bar.split(separator: " ").compactMap(key)
            for half in 0..<2 {
                let start = score.seconds + Double(half * 8) * step
                score.add(keys[0], at: start, for: step * 7.8, force: 0.80)
                score.add(keys[1], at: start + step, for: step * 6.8, force: 0.62)
                for i in 0..<6 { score.add(keys[2 + i % 3], at: start + Double(2 + i) * step, for: step * 0.9, force: i % 3 == 2 ? 0.74 : 0.56) }
            }
            score.seconds += step * 16
        }
        return score
    }

    /// 右手唱旋律，左手低音加上每半拍重彈一次的同一個和弦。
    private static var ballad: Score {
        let chords = ["E3.A3.C4", "F3.A3.C4", "E3.G3.C4", "D3.G3.B3", "E3.A3.C4", "F3.A3.C4", "E3.G#3.B3", "E3.A3.C4"]
        var score = Score()
        let step = 60.0 / 100 / 2
        score.play("E5:3 D5 C5:2 E5:2 | A5:4 G5:2 F5:2 | G5:3 E5 C5:2 D5:2 | D5:4 B4:2 G4:2 | A4 B4 C5 D5 E5:2 A5:2 | C6:3 A5 F5:2 A5:2 | G#5:3 F#5 E5:2 G#5:2 | A5:6 _:2",
                   step: step, gate: 0.94, force: 0.92)
        score.play("A1.A2:4 E2:4 | F2:4 C2:4 | C2.C3:4 G2:4 | G1.G2:4 B2:4 | A1.A2:4 E2:4 | F2:4 A2:4 | E1.E2:4 B2:4 | A1.A2:8", step: step, gate: 0.96, force: 0.80)
        score.play(chords.map { [String](repeating: $0, count: 8).joined(separator: " ") }.joined(separator: " | "), step: step, gate: 0.72, force: 0.52)
        return score
    }

    /// 快速音群、兩手相距很遠、十個音一起落下。
    private static var storm: Score {
        let chords = ["C2.G2.C3.Eb3.G3.C5.Eb5.G5.C6.Eb6", "Ab1.Eb2.Ab2.C3.Eb3.C5.Eb5.Ab5.C6.Eb6", "G1.D2.G2.B2.F3.B4.D5.F5.G5.B5", "C2.G2.C3.Eb3.G3.C5.Eb5.G5.C6.G6"]
        var score = Score()
        let step = 60.0 / 132 / 4
        score.play("C5 D5 Eb5 F5 G5 Ab5 B5 C6 D6 Eb6 F6 G6 Ab6 B6 C7 D7 | Eb7 D7 C7 B6 Ab6 G6 F6 Eb6 D6 C6 B5 Ab5 G5 F5 Eb5 D5"
                   + " | _:16 | C5 C#5 D5 D#5 E5 F5 F#5 G5 G#5 A5 A#5 B5 C6 C#6 D6 D#6 | E6 D6 C6 B5 A5 G5 F5 E5 F5 G5 A5 B5 C6 D6 E6 F6"
                   + " | G5 G6 G5 G6 G5 G6 G5 G6 Ab5 Ab6 Ab5 Ab6 B5 B6 B5 B6 | _:32", step: step, gate: 0.92, force: 0.86)
        score.play("C1.C2:4 G1.G2:4 C1.C2:4 Eb2:4 | Ab1.Ab2:4 F1.F2:4 G1.G2:8 | _:16 | C2:2 C2:2 C2:2 C2:2 G1:2 G1:2 G1:2 G1:2"
                   + " | C3 D3 E3 F3 G3 A3 B3 C4 B3 A3 G3 F3 E3 D3 C3 B2 | C2 C2 C2 C2 C2 C2 C2 C2 F1 F1 F1 F1 G1 G1 G1 G1 | _:32", step: step, gate: 0.92, force: 0.90)
        score.play("_:32 | " + chords.map { $0 + ":4" }.joined(separator: " ") + " | _:48 | " + chords.map { $0 + ":2 " + $0 + ":2" }.joined(separator: " ") + " | " + chords[0] + ":16",
                   step: step, gate: 0.90, force: 1)
        return score
    }

    // MARK: - 讀譜

    /// 音名的索引（A0 是 0）；`#` 升、`b` 降。
    private static func key(_ name: some StringProtocol) -> Int? {
        guard let letter = name.first, let octave = name.last?.wholeNumberValue,
              let base = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11][letter] else { return nil }
        let index = base + (name.contains("#") ? 1 : 0) - (name.dropFirst().contains("b") ? 1 : 0) + octave * 12 - 9
        return (0..<88).contains(index) ? index : nil
    }

    /// 一個聲部：以空白分開的音，`C4.E4` 是同時彈，`:3` 是幾格長，`_` 是休止，`|` 只是方便讀。
    private mutating func play(_ text: String, step: Double, gate: Double, force: Float) {
        var at = 0
        for token in text.split(separator: " ") where token != "|" {
            let parts = token.split(separator: ":"), length = parts.count > 1 ? Int(parts[1]) ?? 1 : 1
            for name in parts[0].split(separator: ".") {
                guard name != "_", let key = Self.key(name) else { continue }
                // 拍點上的音重一點。
                add(key, at: Double(at) * step, for: Double(length) * step * gate, force: force * (at % 4 == 0 ? 1 : 0.86))
            }
            at += length
        }
        seconds = max(seconds, Double(at) * step)
    }

    private mutating func add(_ key: Int, at start: Double, for length: Double, force: Float) {
        notes.append(Note(key: key, start: start, length: length, force: force))
    }

    // MARK: - 給每一幀

    /// 換上 now 這一刻正在響的音，以及剛過去的 dt 秒裡按下的鍵。
    func fill(_ frame: inout SpectrumFrame, now: Double, dt: Double) {
        var sounding = [Float](repeating: 0, count: 88), struck = sounding
        // 差一點點就在這一幀邊界上的音，只算一次。
        let time = (now + 1e-6).truncatingRemainder(dividingBy: seconds)
        for note in notes {
            let age = time - note.start
            guard age >= 0, age < note.length else { continue }
            sounding[note.key] = max(sounding[note.key], max(0.10, note.force * Float(exp(-age / Self.decay(note.key)))))
            if age < dt, time - dt < note.start { struck[note.key] = max(struck[note.key], note.force) }
        }
        (frame.notes, frame.strikes) = (sounding, struck)
    }

    /// 低音響得久，高音很快就弱下來。
    private static func decay(_ key: Int) -> Double { 1.9 * pow(2, -Double(key - 39) / 30) }

    /// 合成成 48 kHz 交錯立體聲：每個音八個泛音，低音偏左、高音偏右。
    func render() -> [Float] {
        let rate = DemoAudio.sampleRate, count = Int(seconds * rate)
        var samples = [Float](repeating: 0, count: count * 2)
        for note in notes {
            let pitch = 27.5 * pow(2, Double(note.key) / 12), first = Int(note.start * rate), pan = 0.3 + 0.4 * Float(note.key) / 87
            var partial = 1
            while partial <= 8, pitch * Double(partial) < 16_000 {
                let turn = 2 * Double.pi * pitch * Double(partial) * (1 + 0.0002 * Double(partial * partial)) / rate
                let fade = exp(-(1 + 0.35 * Double(partial)) / Self.decay(note.key) / rate), gain = Double(note.force) * 0.11 / pow(Double(partial), 1.15)
                var i = 0, level = gain
                let held = Int(note.length * rate), end = min(count - first, held + Int(0.09 * rate))
                while i < end {
                    level *= fade * (i > held ? 0.9992 : 1)
                    let value = Float(sin(turn * Double(i)) * level * min(1, Double(i) / 96))
                    samples[(first + i) * 2] += value * (1 - pan)
                    samples[(first + i) * 2 + 1] += value * pan
                    i += 1
                }
                partial += 1
            }
        }
        return samples.map { max(-1, min(1, $0 * 1.6)) }
    }
}
