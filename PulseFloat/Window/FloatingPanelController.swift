import AppKit
import PulseFloatCore

/// 管理浮動視窗與記憶體內設定；HUD、選單與 FrameClock 均在主執行緒操作。
@MainActor
final class FloatingPanelController {
    private(set) var config: VisualizerConfig
    private(set) var isLocked = false
    var isVisible: Bool { panel.isVisible }
    let visualizerView: VisualizerView
    private var pianoWatch = PianoWatch()
    /// 在視窗上按右鍵的選單。
    var contextMenu: NSMenu? {
        get { chromeView.menu }
        set { chromeView.menu = newValue }
    }

    private let panel = FloatingPanel()
    private let chromeView: FloatingChromeView

    init(config: VisualizerConfig = VisualizerConfig()) {
        self.config = config.clamped()
        visualizerView = VisualizerView(config: self.config)
        chromeView = FloatingChromeView(visualizerView: visualizerView, mode: self.config.look.windowMode)
        chromeView.hud.onCycleTheme = { [weak self] in self?.cycleTheme() }
        chromeView.hud.onToggleLock = { [weak self] in self?.toggleLock() }
        chromeView.hud.onHide = { [weak self] in self?.hide() }
        panel.alphaValue = self.config.look.opacity
        installContentView()
        observeFrame()
        updatePointerTracking()
    }

    // MARK: - 聽到鋼琴時琴譜自己浮出來

    /// 這一刻要不要聽是不是鋼琴；畫面時鐘每次更新前問一次。
    var listensForPiano: Bool { config.look.floatsRoll && visualizerView.isOnScreen && pianoWatch.isListening }
    /// 現在該在畫面上的主題：聽到鋼琴時借用琴譜；使用者選的主題本來就有琴鍵時不換。
    private var shownTheme: ThemeID { pianoWatch.isShowing && !config.look.theme.showsNotes ? .roll : config.look.theme }
    /// 現在畫面上的設定：琴譜浮出來時只有主題不同，不存檔。
    var shown: VisualizerConfig {
        var shown = config
        shown.look.theme = shownTheme
        return shown
    }

    /// 每一幀告訴它聽到了什麼；seconds 是真正經過的時間。
    func hear(_ frame: SpectrumFrame, seconds: TimeInterval) {
        guard config.look.floatsRoll else { return }
        let before = shownTheme
        // 使用者自己在看琴譜或鋼琴時也繼續判斷：他在鋼琴聲中換掉主題，才知道這次彈完之前不要再浮出來。
        if visualizerView.isOnScreen {
            pianoWatch.update(piano: frame.piano, isSilent: frame.features.isSilent, dt: seconds)
        } else {
            pianoWatch.wait(dt: seconds)
        }
        // 選單正在預覽別的樣子時不打斷，預覽結束自然會換過去。
        if shownTheme != before, !visualizerView.isPreviewing { visualizerView.update(config: shown) }
    }

    /// 聽到鋼琴時琴譜要不要自己浮出來。
    func setFloatsRoll(_ floats: Bool) {
        guard config.look.floatsRoll != floats else { return }
        config.look.floatsRoll = floats
        pianoWatch = PianoWatch()
        visualizerView.update(config: shown)
        onConfigChange?(config)
    }

    /// 琴譜要不要寫出和弦名稱。
    func setChords(_ chords: Bool) {
        guard config.look.chords != chords else { return }
        config.look.chords = chords
        visualizerView.update(config: shown)
        onConfigChange?(config)
    }

    /// 移動或縮放後記住位置與大小；螢幕配置改變（接上／拔掉外接螢幕、改解析度）時夾回可用範圍。
    private func observeFrame() {
        let center = NotificationCenter.default
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            center.addObserver(forName: name, object: panel, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self.map { ConfigStore.saveWindowFrame($0.panel.frame) } }
            }
        }
        center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self.map { $0.panel.restoreFrame($0.panel.frame) } }
        }
    }

    func show() {
        panel.orderFrontRegardless()
        chromeView.refreshHover()
    }

    func hide() {
        chromeView.setHovered(false, animated: false)
        panel.orderOut(nil)
        visualizerView.resetRendering()
    }

    func toggleVisibility() {
        if isVisible { hide() } else { show() }
    }

    func toggleLock() {
        isLocked.toggle()
        panel.isMovableByWindowBackground = !isLocked
        panel.ignoresMouseEvents = isLocked
        chromeView.setLocked(isLocked)
        updatePointerTracking()
    }

    /// 關掉或鎖定時完全不追蹤滑鼠；正在進行的反應原地淡出。
    private func updatePointerTracking() {
        let tracks = config.look.touch && !isLocked && visualizerView.pointer.isAvailable
        chromeView.tracksPointer = tracks
        panel.onMouseDown = tracks ? { [weak self] in self?.chromeView.pointerPressed(at: $0) } : nil
    }

    func cycleTheme() {
        let themes = ThemeID.selectable
        guard let index = themes.firstIndex(of: config.look.theme) else { return }
        setTheme(themes[(index + 1) % themes.count])
    }

    /// 設定改變時通知 App 層（用來存檔）；只在主執行緒呼叫。
    var onConfigChange: ((VisualizerConfig) -> Void)?

    /// 暫時用另一組外觀畫（選單滑過時的預覽），不改設定也不存檔；nil 換回目前的設定。
    func preview(_ look: VisualizerConfig.Look?) {
        // 視窗隱藏時沒有人看得到，不必建立主題；nil 仍要處理，隱藏前就開始的預覽才換得回來。
        guard look == nil || isVisible else { return }
        var next = shown
        if let look { next.look = look }
        visualizerView.isPreviewing = look != nil
        visualizerView.update(config: next)
    }

    func setTheme(_ theme: ThemeID) {
        visualizerView.isPreviewing = false
        pianoWatch.dismiss()
        config.look.theme = theme
        config = config.clamped()
        visualizerView.update(config: config)
        onConfigChange?(config)
    }

    func setPalette(_ palette: PaletteID) {
        guard config.look.palette != palette else { return }
        config.look.palette = palette
        visualizerView.update(config: shown)
        onConfigChange?(config)
    }

    /// 3D 雕塑主題（無限、解析）的材質色彩；其他主題不受影響。
    func setSculptureStyle(_ style: SculptureStyle) {
        guard config.look.sculptureStyle != style else { return }
        config.look.sculptureStyle = style
        visualizerView.update(config: shown)
        onConfigChange?(config)
    }

    /// 立體主題的呈現方式（精簡／雕塑）。
    func setPresentation(_ presentation: ScenePresentation) {
        guard config.look.presentation != presentation else { return }
        config.look.presentation = presentation
        visualizerView.update(config: shown)
        onConfigChange?(config)
    }

    /// GPU 主題的畫質。
    func setQuality(_ quality: RenderQuality) {
        guard config.look.quality != quality else { return }
        config.look.quality = quality
        visualizerView.update(config: shown)
        onConfigChange?(config)
    }

    /// 跳動力度 0...2（大鼓與爆點讓畫面跳多大）；所有主題共用，即時套用並存檔。
    func setForce(_ force: Double) {
        var next = config
        next.look.force = force
        next = next.clamped()
        guard next.look.force != config.look.force else { return }
        config = next
        visualizerView.update(config: shown)
        onConfigChange?(config)
    }

    /// 畫面會不會回應滑鼠。
    func setTouch(_ touch: Bool) {
        guard config.look.touch != touch else { return }
        config.look.touch = touch
        updatePointerTracking()
        onConfigChange?(config)
    }

    /// 音訊地形的外觀（線框／半透明曲面）。
    func setTerrainSurface(_ surface: TerrainSurface) {
        guard config.look.terrainSurface != surface else { return }
        config.look.terrainSurface = surface
        visualizerView.update(config: shown)
        onConfigChange?(config)
    }

    /// 浮動視窗整體不透明度（0.3...1，超出會被夾住）；即時套用並存檔。
    func setOpacity(_ opacity: Double) {
        var next = config
        next.look.opacity = opacity
        next = next.clamped()
        guard next.look.opacity != config.look.opacity else { return }
        config = next
        panel.alphaValue = config.look.opacity
        onConfigChange?(config)
    }

    /// 選單列圖示是否使用配色（關閉時是跟隨系統的單色 template 圖示）。
    func setMenuBarColored(_ colored: Bool) {
        guard config.menubar.colored != colored else { return }
        config.menubar.colored = colored
        onConfigChange?(config)
    }

    func setWindowMode(_ mode: WindowMode) {
        guard config.look.windowMode != mode else { return }
        config.look.windowMode = mode
        config = config.clamped()
        chromeView.mode = config.look.windowMode
        installContentView()
        visualizerView.update(config: shown)
        chromeView.refreshHover()
        onConfigChange?(config)
    }

    private func installContentView() {
        // 先解除舊 contentView，避免 AppKit 在換 root 時再把已搬移的 chrome 移走。
        panel.contentView = nil
        chromeView.removeFromSuperview()
        chromeView.frame = NSRect(origin: .zero, size: panel.frame.size)
        chromeView.autoresizingMask = [.width, .height]
        switch config.look.windowMode {
        case .card:
            let effectView = NSVisualEffectView(frame: chromeView.frame)
            effectView.material = .hudWindow
            effectView.blendingMode = .behindWindow
            effectView.state = .active
            effectView.maskImage = Self.roundedMaskImage()
            effectView.addSubview(chromeView)
            panel.contentView = effectView
            panel.hasShadow = true
        case .bare:
            panel.contentView = chromeView
            panel.hasShadow = false
        }
        chromeView.needsLayout = true
        panel.invalidateShadow()
    }

    private static func roundedMaskImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 29, height: 29), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 14, yRadius: 14).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        image.resizingMode = .stretch
        return image
    }
}
