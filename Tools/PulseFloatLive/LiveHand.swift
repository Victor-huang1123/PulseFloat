import AppKit
import PulseFloatScene
import QuartzCore

/// 在真正的浮動視窗上演一個固定的手勢：走和滑鼠事件相同的入口，只是位置與左鍵由手勢提供；不送系統事件，也不動真的滑鼠。
@MainActor
final class LiveHand {
    private let panel: FloatingPanel
    private let chrome: FloatingChromeView
    private var gesture = PointerGesture.sweep
    private var start = 0.0, last = 0.0
    private var origin = NSPoint.zero
    private var timer: Timer?
    private var isInside = false
    /// 手指最後在視窗裡的位置（pt）。
    private var place = SIMD2<Float>.zero

    init(panel: FloatingPanel, chrome: FloatingChromeView, pointer: PointerInput) {
        (self.panel, self.chrome) = (panel, chrome)
        pointer.source = PointerInput.Source(location: { [weak self] in self?.location ?? .zero }, isPressed: { [weak self] in self?.isPressed ?? false })
    }

    private var now: Double { CACurrentMediaTime() - start }
    /// 拖動視窗時左鍵一直按著；點一下約 80 ms。
    private var isPressed: Bool { gesture == .shake ? now < 0.65 : gesture == .press && (0...0.08).contains(now) }

    private var location: NSPoint {
        let size = SIMD2(Float(panel.frame.width), Float(panel.frame.height))
        // 離開之後停在最近的左右邊緣外面一點，和真的滑鼠一樣；拖動視窗時滑鼠跟著視窗走。
        let place = gesture == .shake ? size / 2 : gesture.position(at: now, in: size) ?? SIMD2(place.x < size.x / 2 ? -10 : size.x + 10, place.y)
        return NSPoint(x: panel.frame.minX + CGFloat(place.x), y: panel.frame.maxY - CGFloat(place.y))
    }

    /// 滑鼠事件大約每 8 ms 一個，和螢幕更新不同步。
    func play(_ gesture: PointerGesture) {
        stop()
        self.gesture = gesture
        start = CACurrentMediaTime() + (gesture == .press ? 0.35 : 0)
        (last, origin) = (now, panel.frame.origin)
        if gesture == .shake { press() }
        let timer = Timer(timeInterval: 0.008, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        tick()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        let now = now
        if gesture == .shake {
            let offset = gesture.windowOffset(at: now)
            panel.setFrameOrigin(NSPoint(x: origin.x + CGFloat(offset.x), y: origin.y - CGFloat(offset.y)))
        } else {
            let size = SIMD2(Float(panel.frame.width), Float(panel.frame.height)), position = gesture.position(at: now, in: size), touches = position != nil
            if let position { place = position }
            if let event = event(.mouseMoved) {
                if touches, !isInside { chrome.mouseEntered(with: event) } else if touches { chrome.mouseMoved(with: event) } else if isInside { chrome.mouseExited(with: event) }
            }
            isInside = touches
            for _ in gesture.presses(after: last, through: now) { press() }
        }
        last = now
        if now > min(gesture.end, 6) + 0.1 { stop() }
    }

    private func press() { panel.onMouseDown?(panel.convertPoint(fromScreen: location)) }

    /// 只直接交給 view，不經過系統的事件佇列。
    private func event(_ type: NSEvent.EventType) -> NSEvent? {
        NSEvent.mouseEvent(with: type, location: panel.convertPoint(fromScreen: location), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
    }
}
