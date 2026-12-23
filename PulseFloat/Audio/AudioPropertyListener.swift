import CoreAudio
import Foundation
import OSLog

/// 監聽一個 Core Audio 屬性；改變時在主執行緒呼叫 handler，直到 `remove()`。
///
/// 用 C 函式版的 API：block 版在 Swift 每次呼叫都會橋接成新的 block，移除時 HAL 找不到對應的 listener，
/// 卻仍回傳 noErr，等於永遠移除不掉。
@MainActor
final class AudioPropertyListener {
    private static var handlers: [UInt: @MainActor () -> Void] = [:]
    private static var lastID: UInt = 0

    private let object: AudioObjectID
    private let selector: AudioObjectPropertySelector
    private let id: UInt

    /// 註冊失敗時（例如裝置剛好消失）回傳 nil。
    init?(object: AudioObjectID, selector: AudioObjectPropertySelector, handler: @escaping @MainActor () -> Void) {
        Self.lastID += 1
        id = Self.lastID
        self.object = object
        self.selector = selector
        var address = Self.address(selector)
        let status = AudioObjectAddPropertyListener(object, &address, Self.listenerProc, UnsafeMutableRawPointer(bitPattern: id))
        guard status == noErr else {
            Logger(subsystem: "com.victorhuang.PulseFloat", category: "audio")
                .error("Cannot observe audio property \(selector, privacy: .public): \(status, privacy: .public)")
            return nil
        }
        Self.handlers[id] = handler
    }

    /// 移除監聽；已經排進主執行緒、還沒執行的通知也不會再呼叫 handler。
    func remove() {
        guard Self.handlers.removeValue(forKey: id) != nil else { return }
        var address = Self.address(selector)
        AudioObjectRemovePropertyListener(object, &address, Self.listenerProc, UnsafeMutableRawPointer(bitPattern: id))
    }

    /// 在 HAL 的執行緒上呼叫。clientData 是編號而不是物件指標，所以移除時遇到正在執行的回呼也不會碰到已釋放的物件。
    private nonisolated static let listenerProc: AudioObjectPropertyListenerProc = { _, _, _, clientData in
        let id = UInt(bitPattern: clientData)
        DispatchQueue.main.async {
            MainActor.assumeIsolated { AudioPropertyListener.handlers[id]?() }
        }
        return noErr
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }
}
