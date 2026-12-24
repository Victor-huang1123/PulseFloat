import AppKit
import PulseFloatCore
import PulseFloatScene

/// 顯示 FrameClock 分送的最新頻譜；所有狀態與繪圖均在主執行緒。
@MainActor
final class VisualizerView: NSView {
    private var renderer: any SpectrumRenderer
    private(set) var look: VisualizerConfig.Look
    private var latestFrame: SpectrumFrame
    // 記錄實際畫過的靜音時間。AppKit 合併或略過 draw 時，轉場不會提早結束。
    private var silentDrawTime: TimeInterval?
    private var latestFrameIsSilent = true

    var canReduceRefreshRate: Bool {
        guard isOnScreen else { return true }
        if sceneActive { return sceneHost.isResting }
        guard let silentDrawTime else { return false }
        // 直條與 LED 沒有內部動畫；其他 2D 主題要讓殘影、鏡頭與封面轉場收斂。
        let settlingTime: TimeInterval = look.theme == .bars || look.theme == .led ? 0 : 5
        return silentDrawTime >= settlingTime
    }

    /// 視窗開著，而且沒有被完全遮住、不在別的桌面空間、螢幕沒睡。看不到時整個畫面都不更新。
    var isOnScreen: Bool { window?.isVisible == true && window?.occlusionState.contains(.visible) == true }

    private var latestDT: TimeInterval = 0
    /// GPU 主題的 Metal 宿主；沒有 Metal 裝置時隱藏，改用 Core Graphics 備援。
    private let sceneHost = SceneHostView(frame: .zero)
    private var sceneActive: Bool { look.theme.rendersOnGPU && sceneHost.isAvailable }
    /// 滑鼠碰到畫面的入口；Core Graphics 備援沒有反應。
    var pointer: PointerInput { sceneHost.pointer }
    /// 最近一幀的 CPU／GPU 時間（Core Graphics 備援時為 nil）。
    var sceneTiming: SceneTiming? { sceneActive ? sceneHost.timing : nil }

    /// 正在播放的封面或 App 圖示：圓環放射、封面粒子兩種都用；黑洞只放歌曲封面。nil 時畫面與原本相同。
    var artwork: CenterArtwork? {
        didSet {
            guard artwork != oldValue else { return }
            silentDrawTime = nil
            needsDisplay = true
            sceneHost.setArtwork(artwork)
            onNeedsFullRate?()
        }
    }
    /// 浮動視窗看得到（可見且沒有被遮住、螢幕沒睡）且主題中央可以放封面（圓環放射、黑洞）時為 true。
    private(set) var isShowingRadial = false
    /// 看得到、而且主題要知道彈了哪些音時為 true；預覽時也算。
    private(set) var isShowingNotes = false
    /// isShowingNotes 改變時呼叫（App 層用來啟停聽音）。
    var onNotesVisibilityChange: ((Bool) -> Void)?
    /// 選單滑過時的預覽：轉場快一點，也不因此啟動「正在播放」偵測，免得只是滑過就跳出授權視窗。
    var isPreviewing = false { didSet { sceneHost.transitionSpeed = isPreviewing ? 1.6 : 1 } }
    /// isShowingRadial 改變時呼叫（App 層用來啟停「正在播放」偵測）。
    var onRadialVisibilityChange: ((Bool) -> Void)?
    /// 視窗重新露出、換主題、換封面或滑鼠碰到畫面時呼叫：FrameClock 立刻回到全速，不必等下一次待機刷新。
    var onNeedsFullRate: (() -> Void)?
    private var occlusionObserver: (any NSObjectProtocol)?

    init(config: VisualizerConfig) {
        let config = config.clamped()
        look = config.look
        renderer = RendererFactory.make(theme: config.look.theme)
        latestFrame = .silent(bandCount: config.bands.count)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.masksToBounds = true
        addSubview(sceneHost)
        updateSceneHost()
        pointer.onInput = { [weak self] in self?.onNeedsFullRate?() }
    }

    override func layout() {
        super.layout()
        if sceneHost.frame != bounds {
            sceneHost.frame = bounds
            silentDrawTime = nil
            needsDisplay = true
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        silentDrawTime = nil
        needsDisplay = true
    }

    private func updateSceneHost() {
        sceneHost.isHidden = !sceneActive
        if sceneActive { sceneHost.configure(theme: look.theme, look: look) }
    }

    required init?(coder: NSCoder) { nil }

    /// 螢幕睡眠、視窗在別的桌面空間或被完全遮住時 FrameClock 不一定還有 tick，所以另外跟著遮蔽狀態更新。
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let occlusionObserver {
            NotificationCenter.default.removeObserver(occlusionObserver)
            self.occlusionObserver = nil
        }
        guard let window else { return }
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshNeeds()
                self?.onNeedsFullRate?()
            }
        }
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var mouseDownCanMoveWindow: Bool { true }

    /// 接收秒為單位的 dt；隱藏時不儲存 frame，也不要求重畫。
    func show(frame: SpectrumFrame, dt: TimeInterval, isSilent: Bool) {
        refreshNeeds()
        guard isOnScreen else { return pointer.reset() }
        latestFrame = frame
        latestFrameIsSilent = isSilent
        if !isSilent { silentDrawTime = nil }
        latestDT = dt.isFinite ? min(max(dt, 0), 0.05) : 0
        if sceneActive {
            sceneHost.show(frame: frame, dt: latestDT)
            return
        }
        if !canReduceRefreshRate { needsDisplay = true }
    }

    func update(config: VisualizerConfig) {
        silentDrawTime = nil
        let nextLook = config.clamped().look
        if look.theme != nextLook.theme {
            // 每次切換建立新 renderer，丟棄 neon 的 offscreen 殘影。
            renderer = RendererFactory.make(theme: nextLook.theme)
        }
        look = nextLook
        updateSceneHost()
        needsDisplay = true
        refreshNeeds()
        onNeedsFullRate?()
    }

    /// 換歌了，但這個主題不讀封面：直接演玻璃波。看不到畫面時略過，免得重新露出才補演。
    func songChanged() {
        guard isOnScreen, sceneActive else { return }
        sceneHost.startSongWave()
        onNeedsFullRate?()
    }

    /// 左鍵按在畫面上（視窗座標）。
    func pointerPressed(at point: NSPoint) {
        if sceneActive { sceneHost.pointerPressed(at: point) }
    }

    /// 隱藏時丟棄殘影；恢復顯示後由下一個共用 tick 提供最新資料。
    func resetRendering() {
        renderer = RendererFactory.make(theme: look.theme)
        latestFrame = .silent(bandCount: latestFrame.bandCount)
        latestDT = 0
        latestFrameIsSilent = true
        silentDrawTime = nil
        sceneHost.invalidate()
        pointer.reset()
        needsDisplay = true
        refreshNeeds()
    }

    /// 每個 tick 都會呼叫，只比較兩個值；狀態真的改變才通知。
    /// 切換視窗樣式時 view 會短暫離開視窗，但那發生在兩個 tick 之間，不會誤判成隱藏。
    private func refreshNeeds() {
        let hears = isOnScreen && look.theme.showsNotes
        if hears != isShowingNotes {
            isShowingNotes = hears
            onNotesVisibilityChange?(hears)
        }
        guard !isPreviewing else { return }
        let showing = isOnScreen && look.theme.showsCenterArtwork
        guard showing != isShowingRadial else { return }
        isShowingRadial = showing
        onRadialVisibilityChange?(showing)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.clear(bounds)
        guard !sceneActive else { return }
        if latestFrameIsSilent { silentDrawTime = (silentDrawTime ?? 0) + latestDT }
        renderer.draw(
            in: context,
            size: bounds.size,
            frame: latestFrame,
            look: look,
            options: RenderOptions(
                fade: 1 - exp(-latestDT / 0.07),
                scale: window?.backingScaleFactor ?? 2,
                dt: latestDT,
                sculptureStyle: look.sculptureStyle,
                artwork: artwork
            )
        )
    }
}
