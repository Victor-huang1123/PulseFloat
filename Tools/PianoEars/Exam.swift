import Foundation

/// 用 App 裡的 `NoteBank` 考沒練過的合成曲子：抓到幾成、報的有幾成是真的。
struct Exam {
    struct Score {
        var hit = 0, truth = 0, found = 0, late: [Double] = []
        var precision: Double { Double(hit) / Double(max(1, found)) }
        var recall: Double { Double(hit) / Double(max(1, truth)) }
        var f1: Double { Double(2 * hit) / Double(max(1, truth + found)) }
        static func + (a: Score, b: Score) -> Score { Score(hit: a.hit + b.hit, truth: a.truth + b.truth, found: a.found + b.found, late: a.late + b.late) }
    }

    /// 訓練用的種子從 1 << 40 開始，這裡的都沒有用過。
    static func songs(perStyle: Int) -> [(String, Song)] {
        let studio = Studio()
        var list: [(String, Song)] = []
        for (i, style) in Composer.Style.allCases.enumerated() {
            for n in 0..<perStyle { list.append(("\(style)", studio.record(seed: UInt64(i * 1_000 + n), scene: .solo(style), keepsAudio: true))) }
        }
        for (i, scene) in [("other", Studio.Scene.other), ("band", .band), ("empty", .empty)].enumerated() {
            for n in 0..<perStyle * 3 { list.append((scene.0, studio.record(seed: UInt64(50_000 + i * 1_000 + n), scene: scene.1, keepsAudio: true))) }
        }
        return list
    }

    /// 用 App 的 `NoteBank` 從頭聽一遍。
    static func listen(_ song: Song, _ net: NoteNet, _ tuning: NoteTracker.Tuning) -> [(Double, Int)] {
        var bank = NoteBank(sampleRate: NoteSpectrum.rate, net: net, tuning: tuning), found: [(Double, Int)] = []
        song.audio.withUnsafeBufferPointer { audio in
            for frame in 0..<Song.frames {
                bank.process(UnsafeBufferPointer(rebasing: audio[frame * NoteSpectrum.hop..<(frame + 1) * NoteSpectrum.hop]))
                for key in 0..<88 where bank.strikes[key] > 0 { found.append((Double(frame + 1) / 100, key)) }
                bank.clearStrikes()
            }
        }
        return found
    }

    /// 網路每一格的分數；換門檻時不必重算。
    static func scores(_ song: Song, _ net: NoteNet) -> [[Float]] {
        var net = net
        let wide = NoteSpectrum.frameCount
        return (0..<Song.frames).map { frame in
            net.step(song.features[frame * wide..<(frame + 1) * wide].map { Float($0) / 255 })
            return Array(net.result.prefix(NoteNet.heads * 88))
        }
    }

    static func decide(_ scores: [[Float]], _ tuning: NoteTracker.Tuning) -> [(Double, Int)] {
        var tracker = NoteTracker(), notes = [Float](repeating: 0, count: 88), strikes = notes, found: [(Double, Int)] = []
        tracker.tuning = tuning
        for (frame, row) in scores.enumerated() {
            tracker.update(row, spectrum: nil, notes: &notes, strikes: &strikes)
            for key in 0..<88 where strikes[key] > 0 { found.append((Double(frame + 1) / 100, key)); strikes[key] = 0 }
        }
        return found
    }

    static func mark(_ song: Song, _ found: [(Double, Int)]) -> Score {
        var score = Score()
        var used = [Bool](repeating: false, count: found.count)
        func claim(_ time: Double, _ key: Int, _ until: Double) -> Int? {
            guard let i = found.indices.first(where: { !used[$0] && found[$0].1 == key && found[$0].0 > time - 0.02 && found[$0].0 < time + until }) else { return nil }
            used[i] = true
            return i
        }
        // 最後 0.1 秒來不及回報。
        for strike in song.strikes where strike.time < Song.seconds - 0.1 {
            score.truth += 1
            if let i = claim(strike.time, strike.key, 0.15) { score.hit += 1; score.late.append(found[i].0 - strike.time) }
        }
        for strike in song.optional { _ = claim(strike.time, strike.key, 0.4) }
        score.found = score.hit + used.filter { !$0 }.count
        return score
    }

    static func report(_ net: NoteNet, _ songs: [(String, Song)], _ tuning: NoteTracker.Tuning) -> Score {
        var all = Score(), names: [String] = [], byName: [String: Score] = [:]
        for (name, song) in songs {
            if byName[name] == nil { names.append(name) }
            let score = mark(song, listen(song, net, tuning))
            byName[name, default: Score()] = byName[name, default: Score()] + score
            all = all + score
        }
        for name in names {
            guard let s = byName[name] else { continue }
            print("  " + name.padding(toLength: 10, withPad: " ", startingAt: 0) + String(format: "P %5.1f  R %5.1f  F1 %5.1f  真正 %4d  回報 %4d", s.precision * 100, s.recall * 100, s.f1 * 100, s.truth, s.found))
        }
        let late = all.late.sorted()
        print(String(format: "  全部       P %5.1f  R %5.1f  F1 %5.1f  延遲中位 %.0f ms、p90 %.0f ms", all.precision * 100, all.recall * 100, all.f1 * 100,
                     (late.isEmpty ? 0 : late[late.count / 2]) * 1000, (late.isEmpty ? 0 : late[late.count * 9 / 10]) * 1000))
        return all
    }
}

/// 在合成曲子上輪流調整每個門檻，每次只動一個，留下平均分數最高的。
struct Tuner {
    private let songs: [(Song, [[Float]], Int)]
    private let groups: Int

    init(_ list: [(String, Song)], _ net: NoteNet) {
        let names = Array(Set(list.map(\.0))).sorted()
        groups = names.count
        songs = list.map { ($0.1, Exam.scores($0.1, net), names.firstIndex(of: $0.0) ?? 0) }
    }

    /// 各種寫法的 F1 平均；沒有音符的曲子每亂報一下扣一點。
    func value(_ tuning: NoteTracker.Tuning) -> Double {
        var sums = [Exam.Score](repeating: Exam.Score(), count: groups)
        for (song, scores, group) in songs { sums[group] = sums[group] + Exam.mark(song, Exam.decide(scores, tuning)) }
        return sums.reduce(0) { $0 + ($1.truth == 0 ? 1 - Double($1.found) * 0.02 : $1.f1) } / Double(groups)
    }

    func run() -> NoteTracker.Tuning {
        var best = NoteTracker.Tuning(), top = value(best)
        print(String(format: "開始 %.4f", top))
        func search<T>(_ name: String, _ path: WritableKeyPath<NoteTracker.Tuning, T>, _ values: [T]) {
            for value in values {
                var next = best
                next[keyPath: path] = value
                let score = self.value(next)
                if score > top { top = score; best = next; print(String(format: "  \(name) = \(value) → %.4f", score)) }
            }
        }
        for _ in 0..<2 {
            search("strike", \.strike, stride(from: 0.3, through: 0.75, by: 0.05).map { Float($0) })
            search("again", \.again, stride(from: 0.3, through: 0.9, by: 0.05).map { Float($0) })
            search("sure", \.sure, [0, 0.6, 0.7, 0.8, 0.85, 0.9, 0.95, 0.98])
            search("rearm", \.rearm, [0.05, 0.1, 0.15, 0.2, 0.3, 0.4])
            search("gap", \.gap, [4, 5, 6, 7, 8, 9])
            search("swell", \.swell, [0.8, 0.85, 0.9, 0.95, 0.98])
            search("swellTime", \.swellTime, [10, 14, 20, 30])
        }
        return best
    }
}
