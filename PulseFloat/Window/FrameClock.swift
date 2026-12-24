import AppKit
import QuartzCore
import PulseFloatCore

/// App 唯一的畫面時鐘；在主執行緒產生一次頻譜，再分送同一幀給兩個呈現端。
@MainActor
final class FrameClock {
    private let source: any SpectrumSource
    private let panel: FloatingPanelController
    private let visualizerView: VisualizerView
    private let statusItemController: StatusItemController
    private let isCapturing: () -> Bool
    /// 更新頻率分三級，只在需要時才全速。
    private enum Rate: Equatable {
        /// 浮動視窗看得到而且畫面在動：60 fps。
        case full
        /// 只剩選單列圖示要更新（視窗隱藏或被遮住），或靜音但仍在收音：30 fps，聲音一來 33 ms 內就有反應。
        case light
        /// 靜音、畫面已靜止、也沒有在收音：10 fps。
        case idle

        var range: CAFrameRateRange {
            switch self {
            case .full: CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            case .light: CAFrameRateRange(minimum: 30, maximum: 30, preferred: 30)
            case .idle: CAFrameRateRange(minimum: 10, maximum: 10, preferred: 10)
            }
        }
    }
    private var rate = Rate.full
    private let target = FrameClockTarget()
    private var displayLink: CADisplayLink?
    private var previousTimestamp: CFTimeInterval?
    private var displayID: CGDirectDisplayID?
    private var screenObserver: (any NSObjectProtocol)?

    init(
        source: any SpectrumSource,
        panel: FloatingPanelController,
        statusItemController: StatusItemController,
        isCapturing: @escaping () -> Bool
    ) {
        self.source = source
        self.isCapturing = isCapturing
        self.panel = panel
        visualizerView = panel.visualizerView
        self.statusItemController = statusItemController
        target.clock = self
        visualizerView.onNeedsFullRate = { [weak self] in self?.resumeFullRate() }
    }

    func start() {
        guard displayLink == nil else { return }
        // 即使暫時沒有螢幕也保留觀察者，之後接上螢幕即可恢復唯一的 tick 來源。
        if screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                // NotificationCenter 已明確指定 main queue，可同步進入 MainActor。
                MainActor.assumeIsolated {
                    self?.screenParametersDidChange()
                }
            }
        }
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        previousTimestamp = nil
        displayID = Self.displayID(for: screen)
        let link = screen.displayLink(target: target, selector: #selector(FrameClockTarget.tick(_:)))
        rate = .full
        link.preferredFrameRateRange = rate.range
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    /// App 結束時由擁有者呼叫；隱藏浮動視窗不停止時鐘，選單列仍需更新。
    func stop() {
        displayLink?.invalidate()
        displayLink = nil
        previousTimestamp = nil
        displayID = nil
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
    }

    private func screenParametersDidChange() {
        let sourceDisplayExists = displayID.map { currentID in
            NSScreen.screens.contains { Self.displayID(for: $0) == currentID }
        } ?? false
        guard displayLink == nil || !sourceDisplayExists else { return }
        stop()
        start()
    }

    private static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    /// 收音裝置接上、視窗重新露出、換主題時立即恢復完整更新頻率，不必等下一次待機刷新。
    func resumeFullRate() {
        setRate(.full)
    }

    private func setRate(_ next: Rate) {
        guard rate != next else { return }
        rate = next
        displayLink?.preferredFrameRateRange = next.range
    }

    fileprivate func tick(_ link: CADisplayLink) {
        let timestamp = link.targetTimestamp
        let elapsed = previousTimestamp.map { timestamp - $0 } ?? 0
        previousTimestamp = timestamp
        let dt = elapsed.isFinite ? min(0.05, max(0, elapsed)) : 0
        // 聽出彈了哪些音最費力：只在視窗或打開的選單裡有琴鍵、或輪到聽是不是鋼琴的那一小段才做。
        source.listensForNotes = visualizerView.showsNotes || statusItemController.showsNotes || panel.listensForPiano
        let frame = source.nextFrame(dt: dt)
        // 靜音時更新得很慢，要用真正經過的時間。
        panel.hear(frame, seconds: elapsed)
        let isSilent = frame.isVisuallySilent
        visualizerView.show(frame: frame, dt: dt, isSilent: isSilent)
        statusItemController.show(frame: frame, dt: dt, isSilent: isSilent)
        if !visualizerView.canReduceRefreshRate {
            setRate(.full)
        } else if isSilent && !isCapturing() {
            setRate(.idle)
        } else {
            // 視窗看得到時只有靜音才會走到這裡；看不到時選單列圖示仍以 30 fps 跟著音樂。
            setRate(isSilent || !visualizerView.isOnScreen ? .light : .full)
        }
    }
}

/// CADisplayLink 會保留 target；以弱參照轉送，避免 link 與時鐘形成 retain cycle。
@MainActor
private final class FrameClockTarget: NSObject {
    weak var clock: FrameClock?

    @objc func tick(_ link: CADisplayLink) {
        clock?.tick(link)
    }
}
