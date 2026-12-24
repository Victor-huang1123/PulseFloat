import AppKit
import PulseFloatCore
import PulseFloatScene
import QuartzCore

/// 實機檢查用的 App：真正的浮動視窗、選單列圖示、FrameClock 與 CAMetalLayer，但由示範音樂推動。
/// 不收系統音訊（不需要錄音權限），bundle id 也和正式 App 不同，不會動到使用者的設定。
///
///     PulseFloatLive "bars:4,fluid:4,silence:7,music:2,hide:2,show:2,occlude:2,reveal:2" [--palette glacier] [--style graphite] [--opacity 0.77] [--size 402x155] [--audio 音檔] [--mono-icon] [--icon out.png] [--hold]
///
/// 有 `--audio` 時改用那個音檔（不會放出聲音），彈了哪些音、是不是鋼琴都是真的用聽的。
/// drop 先累積 1.5 秒張力再放一次爆點；song 換到下一首歌。
/// 滑鼠用 sweep、circle、press、hold、shake（拖動視窗）：走和真的滑鼠相同的入口，不動真的滑鼠；lock、touch 切換鎖定與「滑鼠互動」。
/// 選單預覽用 menu（真的打開選單）、menu-0（直接打開第一組主題的子選單，看即時縮圖）、hover-fluid（滑過某個主題，也可以是配色或材質，例如 hover-ember）、leave（離開選單）、click（選下滑過的主題）檢查。
///
/// 每一段結束印出：每秒更新次數、最長的更新間隔（掉幀）、每幀 CPU／GPU 時間、行程的 CPU 使用率與記憶體、主題是否已經靜止。
@main
@MainActor
final class LiveCheck: NSObject, NSApplicationDelegate {
    private var panel: FloatingPanelController?
    private var statusItem: StatusItemController?
    private var clock: FrameClock?
    private let source = DemoSource()
    private var hand: LiveHand?
    private var steps: [(name: String, seconds: Double)] = []
    private var iconPath: String?
    private var curtain: NSWindow?
    private var hovered: NSMenuItem?
    private var songs = 0
    private var group: NSMenu?

    static func main() {
        let app = NSApplication.shared
        let delegate = LiveCheck()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setvbuf(stdout, nil, _IOLBF, 0)
        let arguments = CommandLine.arguments
        func option(_ name: String) -> String? {
            guard let i = arguments.firstIndex(of: name), i + 1 < arguments.count else { return nil }
            return arguments[i + 1]
        }
        steps = (arguments.count > 1 ? arguments[1] : "bars:4").split(separator: ",").compactMap {
            let parts = $0.split(separator: ":")
            guard parts.count == 2, let seconds = Double(parts[1]) else { return nil }
            return (String(parts[0]), seconds)
        }
        let size = (option("--size") ?? "402x155").split(separator: "x").compactMap { Double($0) }
        if size.count == 2 {
            let visible = NSScreen.main?.visibleFrame ?? .zero
            ConfigStore.saveWindowFrame(NSRect(x: visible.midX - size[0] / 2, y: visible.minY + 80, width: size[0], height: size[1]))
        }
        iconPath = option("--icon")
        if let path = option("--audio") { source.audio.track = decodeAudio(path) }
        GPUContext.shared?.prewarm(GPUThemeFactory.shaders)
        var config = VisualizerConfig.default
        config.look.windowMode = .bare
        config.look.quality = .high
        config.menubar.colored = !arguments.contains("--mono-icon")
        config.look.palette = option("--palette").flatMap(PaletteID.init(rawValue:)) ?? .glacier
        config.look.sculptureStyle = option("--style").flatMap(SculptureStyle.init(rawValue:)) ?? .graphite
        config.look.opacity = option("--opacity").flatMap(Double.init) ?? 1
        config.look.theme = steps.lazy.compactMap { ThemeID(rawValue: $0.name) }.first ?? .bars
        let panel = FloatingPanelController(config: config)
        let status = StatusItemController(panelController: panel, audioStatus: { "音訊：示範音樂" }, isDockIconVisible: { false }, setDockIconVisible: { _ in },
                                          isNowPlayingArtworkEnabled: { true }, setNowPlayingArtworkEnabled: { _ in }, nowPlayingSummary: { nil },
                                          dropNotes: DropNotesMenu(notebook: DropNotebook(tape: { nil }, song: { nil })))
        let clock = FrameClock(source: source, panel: panel, statusItemController: status, isCapturing: { false })
        panel.visualizerView.artwork = DemoArtwork.artwork(0)
        self.panel = panel
        statusItem = status
        self.clock = clock
        panel.show()
        clock.start()
        if let window = NSApp.windows.lazy.compactMap({ $0 as? FloatingPanel }).first, let screen = NSScreen.screens.first {
            // 滑鼠事件的接收者：透明樣式時就是視窗的內容。
            hand = (window.contentView as? FloatingChromeView).map { LiveHand(panel: window, chrome: $0, pointer: panel.visualizerView.pointer) }
            // region 是 screencapture -R 用的座標（主螢幕左上角為原點），連同後面真正的桌布一起截。
            let frame = window.frame
            print(String(format: "window %d  region %.0f,%.0f,%.0f,%.0f", window.windowNumber, frame.minX, screen.frame.maxY - frame.maxY, frame.width, frame.height))
        }
        Task { await run(hold: arguments.contains("--hold")) }
    }

    private func run(hold: Bool) async {
        guard let panel else { return }
        try? await Task.sleep(for: .seconds(0.5))
        // 選單列由系統行程代管，截不到；改把圖示那個視窗的圖層樹畫成 PNG。
        if let path = iconPath, let view = NSApp.windows.first(where: { String(describing: type(of: $0)).contains("StatusBar") })?.contentView,
           let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            print("wrote \(path)")
        }
        for step in steps {
            switch step.name {
            case "silence": source.audio.program = .silence
            case "music": source.audio.program = .music
            case "drop": source.startDrop()
            case "song":
                songs += 1
                panel.visualizerView.artwork = DemoArtwork.artwork(songs)
            case "hide": panel.hide()
            case "show": panel.show()
            case "occlude": occlude()
            case "reveal": curtain?.orderOut(nil); curtain = nil
            case "lock": panel.toggleLock()
            case "touch": panel.setTouch(!panel.config.look.touch)
            // 由計時器打開：在 main queue 的工作裡打開會卡住其他工作，和真的點擊不一樣。
            case "menu": statusItem?.statusItem.button?.perform(#selector(NSButton.performClick(_:)), with: nil, afterDelay: 0)
            case let name where name.hasPrefix("menu-"): openGroup(Int(name.dropFirst(5)) ?? 0)
            case "leave": leaveMenu()
            case "click":
                leaveMenu()
                if let item = hovered, let action = item.action { NSApp.sendAction(action, to: item.target, from: item) }
            case let name where name.hasPrefix("hover-"):
                hovered = Self.item(String(name.dropFirst(6)), in: statusItem?.statusItem.menu)
                if let menu = hovered?.menu { statusItem?.menu(menu, willHighlight: hovered) }
            default: ThemeID(rawValue: step.name).map { panel.setTheme($0) }
            }
            source.resetStatistics()
            let gesture = PointerGesture(rawValue: step.name)
            if let gesture { hand?.play(gesture) }
            let cpu = Self.cpuSeconds(), start = CACurrentMediaTime()
            try? await Task.sleep(for: .seconds(step.seconds))
            let elapsed = CACurrentMediaTime() - start
            let timing = panel.visualizerView.sceneTiming
            print(String(format: "%@  %5.1f fps  最長間隔 %5.1f ms  >25 ms %d 次  CPU %.2f ms  GPU %.2f ms  行程 CPU %.1f%%  記憶體 %.0f MB%@%@",
                         (step.name + " → " + panel.visualizerView.look.theme.rawValue).padding(toLength: 26, withPad: " ", startingAt: 0), Double(source.ticks) / elapsed, source.longestGap * 1000, source.lateTicks,
                         timing?.cpuMs ?? 0, timing?.gpuMs ?? 0, (Self.cpuSeconds() - cpu) / elapsed * 100, Self.megabytes(),
                         gesture == nil ? "" : String(format: "  第一次更新在 %.0f ms 後", source.firstGap * 1000),
                         panel.visualizerView.canReduceRefreshRate ? "  （已靜止）" : ""))
        }
        if !hold { NSApp.terminate(nil) }
    }

    /// 選單裡（含子選單）代表這個主題、配色或材質的項目。
    private static func item(_ name: String, in menu: NSMenu?) -> NSMenuItem? {
        for item in menu?.items ?? [] {
            if item.representedObject as? String == name { return item }
            if let found = Self.item(name, in: item.submenu) { return found }
        }
        return nil
    }

    private func leaveMenu() {
        if let menu = hovered?.menu { statusItem?.menuDidClose(menu) }
        statusItem?.statusItem.menu?.cancelTracking()
        group?.cancelTracking()
        group = nil
    }

    /// 子選單要滑鼠停在上面才會打開；檢查時單獨把它彈出來。和 menu 一樣要由計時器打開。
    private func openGroup(_ index: Int) {
        guard let items = statusItem?.themeMenu?.groupItems, items.indices.contains(index), let menu = items[index].submenu else { return }
        group = menu
        perform(#selector(popUpGroup), with: nil, afterDelay: 0)
    }

    @objc private func popUpGroup() {
        guard let screen = NSScreen.main?.visibleFrame else { return }
        group?.popUp(positioning: nil, at: NSPoint(x: screen.midX, y: screen.maxY - 20), in: nil)
    }

    /// 用一個不透明的視窗把浮動視窗完全蓋住，看繪圖有沒有停下來。
    private func occlude() {
        guard let frame = NSApp.windows.first(where: { $0 is FloatingPanel })?.frame else { return }
        let window = NSWindow(contentRect: frame.insetBy(dx: -20, dy: -20), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = true
        window.backgroundColor = .darkGray
        window.level = .statusBar
        window.orderFrontRegardless()
        curtain = window
    }

    /// 記憶體用量（活動監視器顯示的那個數字，含 GPU 貼圖）。
    private static func megabytes() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    /// 這個行程到目前為止用掉的 CPU 秒數（使用者＋系統）。
    private static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    }
}

/// 把示範音樂接到 FrameClock，並記錄每次更新的真實間隔。
@MainActor
private final class DemoSource: SpectrumSource {
    let audio = DemoAudio(seed: 7)
    private(set) var ticks = 0, lateTicks = 0, longestGap = 0.0
    /// `resetStatistics` 之後隔多久才更新第一次：滑鼠一碰，靜止的畫面多快醒來。
    private(set) var firstGap = 0.0
    private var last: CFTimeInterval?, reset = 0.0
    /// 距離排定的爆點還有幾秒；沒有排定時為 nil。
    private var countdown: Double?

    var listensForNotes: Bool {
        get { audio.listensForNotes }
        set { audio.listensForNotes = newValue }
    }

    func startDrop() { countdown = 1.5 }

    func resetStatistics() { (ticks, lateTicks, longestGap, reset) = (0, 0, 0, CACurrentMediaTime()) }

    func nextFrame(dt: TimeInterval) -> SpectrumFrame {
        let now = CACurrentMediaTime()
        if let last {
            longestGap = max(longestGap, now - last)
            if now - last > 0.025 { lateTicks += 1 }
        }
        last = now
        if ticks == 0 { firstGap = now - reset }
        ticks += 1
        var frame = audio.next(dt: dt)
        if let left = countdown {
            let now = left - dt
            countdown = now > 0 ? now : nil
            frame.features.tension = Float(max(0, 1 - now / 1.5))
            if now <= 0 { (frame.features.tension, frame.features.drop, frame.features.kick) = (0, 1, 1) }
        }
        return frame
    }
}
