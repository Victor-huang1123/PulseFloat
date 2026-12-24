import AppKit
import PulseFloatCore
import PulseFloatScene
import QuartzCore

/// GPU 主題的宿主：CAMetalLayer 背板＋`SceneRenderer`，由唯一的 FrameClock 經 VisualizerView 驅動。
/// 主題靜止時不重繪（GPU 也不工作）。3D 主題的雕塑模式可以 ⌥ 拖曳旋轉、捲動縮放、雙擊重設鏡頭（明確的使用者操作，靜音時也有效）。
/// 只在主執行緒使用。
@MainActor
final class SceneHostView: NSView {
    private let renderer: SceneRenderer?
    /// 滑鼠碰到畫面的入口。
    let pointer: PointerInput
    private var metalLayer: CAMetalLayer? { layer as? CAMetalLayer }
    private var occasionClock = OccasionClock()
    private var themeID: ThemeID?
    private var look = VisualizerConfig.Look()
    private var yaw: Float = 0, pitch: Float = 0, zoom: Float = 1
    private var dragStart: NSPoint?
    private var dragStartAngles: (Float, Float) = (0, 0)

    /// 沒有 Metal 裝置時為 false（VisualizerView 改用 Core Graphics 備援）。
    var isAvailable: Bool { renderer != nil }
    /// 最近一幀的 CPU／GPU 時間（選單顯示用）。
    var timing: SceneTiming? { renderer?.timing }

    override init(frame frameRect: NSRect) {
        renderer = SceneRenderer()
        pointer = PointerInput(renderer: renderer)
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        updateReducedMotion()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(updateReducedMotion),
                                                          name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    @objc private func updateReducedMotion() {
        renderer?.prefersReducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    required init?(coder: NSCoder) { nil }

    override func makeBackingLayer() -> CALayer {
        let layer = CAMetalLayer()
        layer.device = renderer?.device
        layer.pixelFormat = .bgra8Unorm
        // 主題輸出的是 sRGB；不標示的話，廣色域螢幕會把同樣的數值當成自己的原色，顏色比配色色票更飽和。
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.isOpaque = false
        layer.framebufferOnly = true
        layer.maximumDrawableCount = 3
        layer.allowsNextDrawableTimeout = true
        layer.presentsWithTransaction = false
        layer.backgroundColor = CGColor(gray: 0, alpha: 0)
        return layer
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    /// 只有 3D 主題的立體展示可以操作鏡頭；其他主題的滑鼠事件照常留給視窗。
    private var canOrbit: Bool { look.theme.isScene && look.presentation == .sculpture }
    /// 按住 ⌥ 時把拖曳留給鏡頭旋轉，其他時候照常拖動視窗。
    override var mouseDownCanMoveWindow: Bool {
        !(canOrbit && NSEvent.modifierFlags.contains(.option))
    }

    override func layout() {
        super.layout()
        updateDrawableSize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableSize()
    }

    private func updateDrawableSize() {
        guard let metalLayer else { return }
        let scale = window?.backingScaleFactor ?? 2
        renderer?.contentScale = Float(scale)
        metalLayer.contentsScale = scale
        let size = CGSize(width: max(1, bounds.width * scale), height: max(1, bounds.height * scale))
        if metalLayer.drawableSize != size {
            metalLayer.drawableSize = size
            applySettings()
            renderer?.invalidate()
        }
    }

    /// 轉場的速度倍率。
    var transitionSpeed: Double = 1 { didSet { renderer?.transitionSpeed = transitionSpeed } }

    /// 切換主題或外觀設定。
    func configure(theme: ThemeID, look: VisualizerConfig.Look) {
        self.look = look
        isResting = false
        // 隱藏時的改變直接套用，否則轉場會停在那裡，等視窗重新出現才從舊畫面開始播。
        renderer?.transitionsEnabled = window?.isVisible == true
        if themeID != theme {
            themeID = theme
            renderer?.setTheme(theme, settings: settings())
        } else {
            applySettings()
        }
        renderer?.invalidate()
    }

    private func settings() -> SceneSettings {
        let aspect = bounds.height > 0 ? Double(bounds.width / bounds.height) : 2.6
        return SceneSettings(look: look, aspect: aspect)
    }

    private func applySettings() {
        isResting = false
        renderer?.apply(settings())
    }

    /// 前進一幀並繪製（靜止時略過）。
    func show(frame: SpectrumFrame, dt: TimeInterval) {
        guard let metalLayer, window?.isVisible == true, !isHidden else { return }
        renderer?.occasion = occasionClock.occasion(at: Date(), calendar: .autoupdatingCurrent)
        pointer.update(in: self)
        isResting = renderer?.render(frame: frame, dt: dt, into: metalLayer) == false && renderer?.isAtRest == true
    }

    /// 主題已靜止而且最後一個畫面已經輸出：可以降低更新頻率。
    private(set) var isResting = false

    /// 正在播放的封面或 App 圖示（圓環、黑洞、封面粒子會用；其他主題忽略）。
    func setArtwork(_ artwork: CenterArtwork?) { renderer?.setNowPlaying(artwork) }

    /// 換歌的玻璃波（封面換成另一首歌時會自己演，不必呼叫）。
    func startSongWave() { renderer?.startSongWave() }

    /// 下一幀一定重繪（視窗重新顯示時）。
    func invalidate() {
        isResting = false
        renderer?.invalidate()
    }

    /// 左鍵按在 `point`（視窗座標）；按住 ⌥ 是要轉鏡頭，不算碰到畫面。
    func pointerPressed(at point: NSPoint) {
        if mouseDownCanMoveWindow { pointer.pressed(at: convert(point, from: nil)) }
    }

    // MARK: - 雕塑模式的鏡頭操作

    override func scrollWheel(with event: NSEvent) {
        guard canOrbit else { return super.scrollWheel(with: event) }
        let delta = Float(event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.004 : event.scrollingDeltaY * 0.04)
        zoom = min(1.8, max(0.6, zoom * (1 - delta)))
        renderer?.setUserCamera(yaw: yaw, pitch: pitch, zoom: zoom)
    }

    override func mouseDown(with event: NSEvent) {
        if canOrbit && event.clickCount == 2 {
            yaw = 0; pitch = 0; zoom = 1
            renderer?.setUserCamera(yaw: yaw, pitch: pitch, zoom: zoom)
            return
        }
        guard canOrbit, event.modifierFlags.contains(.option) else { return super.mouseDown(with: event) }
        dragStart = NSEvent.mouseLocation
        dragStartAngles = (yaw, pitch)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragStart else { return super.mouseDragged(with: event) }
        let location = NSEvent.mouseLocation
        yaw = dragStartAngles.0 - Float(location.x - dragStart.x) * 0.5
        pitch = min(60, max(-30, dragStartAngles.1 - Float(location.y - dragStart.y) * 0.3))
        renderer?.setUserCamera(yaw: yaw, pitch: pitch, zoom: zoom)
    }

    override func mouseUp(with event: NSEvent) {
        if dragStart == nil { super.mouseUp(with: event) }
        dragStart = nil
    }
}
