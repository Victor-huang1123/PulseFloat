import Foundation
import PulseFloatCore

/// 看爆點判斷得對不對：重做使用者存下的「爆點筆記」，或從頭聽一個音檔。
enum DropReport {
    /// 每筆筆記最後 seconds 秒裡的每一下大鼓：當時的分數與門檻，以及現在的程式會給幾分。
    static func printNotes(in folder: URL, seconds: Double = 25) throws {
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        for file in files {
            let note = try decoder.decode(DropNote.self, from: Data(contentsOf: file))
            print("\n\(file.deletingPathExtension().lastPathComponent)  \(note.song ?? "（不知道歌名）")  版本 \(note.version)  \(Int(note.tape.seconds)) 秒")
            print("   按下前   力度   當時 分數／門檻        現在 分數／門檻")
            for (event, now) in zip(note.tape.events, DropDetector.replay(note.tape)) {
                let ago = note.tape.seconds - Double(event.block) * DropTape.blockSeconds
                guard ago <= seconds else { continue }
                guard event.kick > 0 else { print(String(format: "%7.2f 秒  （聲音中斷）", ago)); continue }
                print(String(format: "%7.2f 秒  %.2f  ", ago, event.kick) + describe(event.verdict) + "   " + describe(now))
            }
        }
        print("\n\(files.count) 筆")
    }

    /// 一首歌裡找到的爆點。
    static func printDrops(in samples: [Float], rate: Double) {
        let mono = stride(from: 0, to: samples.count - 1, by: 2).map { (samples[$0] + samples[$0 + 1]) / 2 }
        var drums = DrumDetector(sampleRate: rate), detector = DropDetector(sampleRate: rate), start = 0
        mono.withUnsafeBufferPointer { all in
            while start < all.count {
                let chunk = UnsafeBufferPointer(rebasing: all[start..<min(all.count, start + 800)])
                start += 800
                let arc = detector.process(chunk, kick: drums.process(chunk).kick)
                let time = Double(start) / rate
                if arc.drop > 0 { print(String(format: "%d:%05.2f  強度 %.2f", Int(time) / 60, time.truncatingRemainder(dividingBy: 60), arc.drop)) }
            }
        }
    }

    private static func describe(_ verdict: DropTape.Verdict) -> String {
        let bar = verdict.bar == DropTape.Verdict.unreachable ? "   不可能" : String(format: "%7.2f", verdict.bar)
        return String(format: "%6.2f／", verdict.score) + bar + (verdict.drop > 0 ? "  爆" : "    ")
    }
}
