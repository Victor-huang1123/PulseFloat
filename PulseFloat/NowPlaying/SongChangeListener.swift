import Foundation
import PulseFloatCore

/// 聽 Music 與 Spotify 換歌時自己送出的通知。沒有封面的主題也要演換歌的玻璃波，但不值得為此跳出自動化授權，
/// 所以只聽、不送 Apple event；瀏覽器沒有這種通知，不處理。
@MainActor
final class SongChangeListener {
    /// 播放中換成另一首歌時呼叫；啟動後聽到的第一首不算。
    var onSongChange: (() -> Void)?
    private var song: String?

    /// 和 App 同壽命，不必移除觀察者。
    init() {
        for name in NowPlayingMonitor.playerNotifications {
            DistributedNotificationCenter.default().addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] note in
                guard let song = NowPlayingParsing.playingSong(in: note.userInfo) else { return }
                MainActor.assumeIsolated { self?.hear(song) }
            }
        }
    }

    private func hear(_ next: String) {
        guard next != song else { return }
        let isFirst = song == nil
        song = next
        if !isFirst { onSongChange?() }
    }
}
