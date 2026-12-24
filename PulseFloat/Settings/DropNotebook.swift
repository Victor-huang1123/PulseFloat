import AppKit
import PulseFloatCore

/// 「爆點筆記」：聽歌時覺得漏了或多了爆點，按一下就把剛才兩三分鐘的音量起伏與判斷存成檔案，之後用來把爆點調準。
/// 沒有錄下聲音，也不會上傳。只在主執行緒使用；存檔在背景。
@MainActor
final class DropNotebook {
    nonisolated static let folder = URL.applicationSupportDirectory.appending(path: "PulseFloat/爆點筆記", directoryHint: .isDirectory)

    private let tape: () -> DropTape?
    private let song: () -> String?

    init(tape: @escaping () -> DropTape?, song: @escaping () -> String?) {
        self.tape = tape
        self.song = song
    }

    /// 記了幾筆。
    var count: Int {
        let files = try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)
        return files?.count { $0.pathExtension == "json" } ?? 0
    }

    func add(_ kind: DropNote.Kind) {
        guard let tape = tape() else { return }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let note = DropNote(kind: kind, date: .now, version: version ?? "", song: song(), tape: tape)
        Task.detached(priority: .utility) {
            do {
                try Self.write(note)
            } catch {
                await MainActor.run { _ = NSAlert(error: error).runModal() }
            }
        }
    }

    func showInFinder() {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(Self.folder)
    }

    private nonisolated static func write(_ note: DropNote) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let time = note.date.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)",
                                                 timeZone: .current, calendar: Calendar(identifier: .gregorian)))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let name = "\(time) \(note.kind == .missed ? "漏了" : "不該爆").json"
        try encoder.encode(note).write(to: folder.appending(path: name), options: .atomic)
    }
}
