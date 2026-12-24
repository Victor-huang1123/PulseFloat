import AppKit
import PulseFloatCore
import PulseFloatScene

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItemController: StatusItemController?
    private var floatingPanelController: FloatingPanelController?
    private var frameClock: FrameClock?
    private var audioTap: SystemAudioTap?
    private var nowPlayingMonitor: NowPlayingMonitor?
    private let songChanges = SongChangeListener()

    /// UserDefaults key：是否在 Dock 顯示圖示（預設顯示；可從選單列關閉，變成純選單列 App）。
    private static let dockIconKey = "showDockIcon"
    /// UserDefaults key：圓環放射中央是否顯示正在播放的封面（預設開啟）。
    private static let nowPlayingArtworkKey = "pulsefloat.nowPlayingArtwork"

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: [Self.dockIconKey: true, Self.nowPlayingArtworkKey: true])
        NSApp.mainMenu = makeMainMenu()
        applyDockIconPreference()
        // 其他主題的 shader 與 pipeline 在背景編譯；更新後第一次啟動時系統還沒有快取，不先編譯會讓動畫明顯停頓。
        GPUContext.shared?.prewarm(GPUThemeFactory.shaders)
        // 先讀使用者上次的設定；沒有的話用 App 預設（透明視窗）。VisualizerConfig.default 維持原型參數。
        var appDefault = VisualizerConfig.default
        appDefault.look.windowMode = .bare
        let floatingPanel = FloatingPanelController(config: ConfigStore.load() ?? appDefault)
        floatingPanel.onConfigChange = { ConfigStore.save($0) }
        let ring = SampleRingBuffer()
        let source = LiveSpectrumSource(config: floatingPanel.config, ring: ring)
        let tap = SystemAudioTap(ring: ring)
        // 正在播放的封面：只在功能開啟、浮動視窗看得到且主題中央可以放封面（圓環放射、黑洞）時偵測。
        let visualizer = floatingPanel.visualizerView
        let nowPlaying = NowPlayingMonitor()
        nowPlaying.onArtworkChange = { [weak visualizer] artwork in visualizer?.artwork = artwork }
        visualizer.onRadialVisibilityChange = { [weak self] _ in self?.updateNowPlayingActivity() }
        songChanges.onSongChange = { [weak self] in
            // 正在讀封面時，波等新封面到了才由繪圖器自己演。
            guard let self, !usesNowPlayingArtwork else { return }
            floatingPanelController?.visualizerView.songChanged()
        }
        let dropNotes = DropNotesMenu(notebook: DropNotebook(tape: { [weak source] in source?.dropTape }, song: { [weak nowPlaying] in nowPlaying?.summary }))
        floatingPanel.contextMenu = dropNotes.context
        let statusItem = StatusItemController(
            panelController: floatingPanel,
            audioStatus: { [weak source, weak tap] in
                Self.audioStatusTitle(mode: source?.mode, tapState: tap?.state)
            },
            isDockIconVisible: { UserDefaults.standard.bool(forKey: Self.dockIconKey) },
            setDockIconVisible: { [weak self] visible in self?.setDockIconVisible(visible) },
            isNowPlayingArtworkEnabled: { UserDefaults.standard.bool(forKey: Self.nowPlayingArtworkKey) },
            setNowPlayingArtworkEnabled: { [weak self] enabled in self?.setNowPlayingArtworkEnabled(enabled) },
            nowPlayingSummary: { [weak nowPlaying] in nowPlaying?.summary },
            dropNotes: dropNotes
        )
        let clock = FrameClock(
            source: source,
            visualizerView: floatingPanel.visualizerView,
            statusItemController: statusItem,
            isCapturing: { if case .running = tap.state { true } else { false } }
        )
        tap.onFormatChange = { [weak clock, weak source] sampleRate in
            source?.setSampleRate(sampleRate)
            clock?.resumeFullRate()
        }
        floatingPanelController = floatingPanel
        statusItemController = statusItem
        frameClock = clock
        audioTap = tap
        nowPlayingMonitor = nowPlaying
        floatingPanel.show()
        clock.start()
        tap.start()
        updateNowPlayingActivity()
    }

    /// 點 Dock 圖示、或在 Finder／Launchpad 再次打開時，把浮動視窗叫回來。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        floatingPanelController?.show()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        frameClock?.stop()
        audioTap?.stop()
        nowPlayingMonitor?.setActive(false)
    }

    private func setNowPlayingArtworkEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: Self.nowPlayingArtworkKey)
        updateNowPlayingActivity()
    }

    /// 功能開關、視窗顯示或主題改變時重新判斷是否要偵測正在播放的內容；關閉時不送任何 Apple event。
    private func updateNowPlayingActivity() {
        nowPlayingMonitor?.setActive(usesNowPlayingArtwork)
    }

    private var usesNowPlayingArtwork: Bool {
        UserDefaults.standard.bool(forKey: Self.nowPlayingArtworkKey) && floatingPanelController?.visualizerView.isShowingRadial == true
    }

    private func setDockIconVisible(_ visible: Bool) {
        UserDefaults.standard.set(visible, forKey: Self.dockIconKey)
        applyDockIconPreference()
    }

    /// Info.plist 仍是 LSUIElement（啟動時不會先閃出 Dock 圖示），執行時再依偏好切換。
    private func applyDockIconPreference() {
        let visible = UserDefaults.standard.bool(forKey: Self.dockIconKey)
        NSApp.setActivationPolicy(visible ? .regular : .accessory)
    }

    @objc private func showFloatingPanel() {
        floatingPanelController?.show()
    }

    /// 顯示 Dock 圖示時，App 變成前景 App 會有自己的選單列；提供最小的標準選單。
    private func makeMainMenu() -> NSMenu {
        let mainMenu = NSMenu()
        let appMenu = NSMenu(title: "PulseFloat")
        appMenu.addItem(withTitle: "關於 PulseFloat", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隱藏 PulseFloat", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "結束 PulseFloat", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let appItem = NSMenuItem()
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let windowMenu = NSMenu(title: "視窗")
        let showItem = windowMenu.addItem(withTitle: "顯示浮動視窗", action: #selector(showFloatingPanel), keyEquivalent: "1")
        showItem.target = self
        let windowItem = NSMenuItem()
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)
        return mainMenu
    }

    private static func audioStatusTitle(mode: LiveSpectrumSource.Mode?, tapState: SystemAudioTap.State?) -> String {
        if case .failed = tapState { return "音訊：無法擷取" }
        switch mode {
        case .live: return "音訊：播放中"
        case .silent, nil: return "音訊：沒有聲音"
        }
    }
}
