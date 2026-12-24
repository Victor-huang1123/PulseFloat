import Metal
import PulseFloatCore
import QuartzCore
import SceneKit
import Synchronization

/// 每幀耗時（毫秒）。CPU 與 GPU 分開量：CPU 是主執行緒上的 update + SceneKit encode，
/// GPU 是 command buffer 的 gpuEndTime − gpuStartTime（即時畫面會落後 1–2 幀回報）。
public struct SceneTiming: Sendable, Equatable {
    public var cpuUpdateMs: Double = 0
    public var cpuEncodeMs: Double = 0
    public var gpuMs: Double = 0
    public var renderedFrames = 0
    public var skippedFrames = 0
    public var cpuMs: Double { cpuUpdateMs + cpuEncodeMs }
}

/// 離屏渲染的結果：BGRA8、premultiplied alpha（光暈可能是 alpha 0 的加法光）。
public struct SceneImage: Sendable {
    public let width: Int
    public let height: Int
    /// 每列 width × 4 bytes，B G R A。
    public let pixels: [UInt8]
    public let timing: SceneTiming

    /// 疊在純色或上下漸層背景上（premultiplied over：out = src + bg × (1 − α)），回傳不透明的 CGImage。
    public func composited(top: RGB, bottom: RGB) -> CGImage? {
        var out = [UInt8](repeating: 255, count: width * height * 4)
        var y = 0
        while y < height {
            let t = height > 1 ? Double(y) / Double(height - 1) : 0
            let bg = SculptureStyleColors.mix(top, bottom, t)
            var x = 0
            while x < width {
                let i = (y * width + x) * 4
                let a = Double(pixels[i + 3]) / 255
                out[i] = UInt8(min(255, Double(pixels[i]) + Double(bg.blue) * (1 - a)))
                out[i + 1] = UInt8(min(255, Double(pixels[i + 1]) + Double(bg.green) * (1 - a)))
                out[i + 2] = UInt8(min(255, Double(pixels[i + 2]) + Double(bg.red) * (1 - a)))
                out[i + 3] = 255
                x += 1
            }
            y += 1
        }
        let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let provider = CGDataProvider(data: Data(out) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: SceneMaterials.sRGB, bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// 不透明（alpha > 0）或發光（RGB > 0）像素的比例。
    public var visibleRatio: Double {
        var count = 0
        var i = 0
        while i < pixels.count {
            if pixels[i + 3] > 0 || pixels[i] > 4 || pixels[i + 1] > 4 || pixels[i + 2] > 4 { count += 1 }
            i += 4
        }
        return pixels.isEmpty ? 0 : Double(count) / Double(pixels.count / 4)
    }
}

/// 把 GPU 主題（SceneKit 主題經 `SCNRenderer`，Metal 主題直接編碼）畫進 CAMetalLayer（即時）或離屏貼圖（測試、截圖、預覽）。
/// 即時畫面切換主題時由 `TransitionPass` 做轉場；換歌時由 `SongWavePass` 疊上一圈玻璃波。
/// 由 App 唯一的畫面時鐘在主執行緒驅動；主題回報靜止且沒有任何改變時不重繪（GPU 也不工作）。
@MainActor
public final class SceneRenderer {
    public let device: any MTLDevice
    /// 共用的 shader 與 pipeline 快取。
    public let context: GPUContext
    private let queue: any MTLCommandQueue
    private let renderer: SCNRenderer
    public private(set) var themeID: ThemeID?
    /// SceneKit 主題（目前是 Metal 主題時為 nil）。
    public private(set) var theme: (any SceneTheme)?
    /// Metal 主題（目前是 SceneKit 主題時為 nil）。
    public private(set) var gpuTheme: (any GPUTheme)?
    /// 目前有可以繪製的主題。
    public var hasTheme: Bool { theme != nil || gpuTheme != nil }
    /// 每 pt 的像素數；宿主依螢幕設定，離屏繪製預設 2。
    public var contentScale: Float = 2
    /// 切換主題與外觀時是否做轉場（即時畫面開啟；測試、截圖、縮圖預設關閉）。
    public var transitionsEnabled = false
    /// 轉場的速度倍率；在選單裡一個個滑過預覽時快一點。
    public var transitionSpeed: Double = 1
    /// 「減少動態效果」：換主題只做短淡化，歌曲的爆點也不演大場面。
    public var prefersReducedMotion = false
    /// 今天的節日與倒數；宿主每一幀都從時鐘設定（平常是 nil），換主題後會自動帶到新主題。
    public var occasion: Occasion? {
        didSet {
            // 節日開始或結束時畫面可能正靜止著：重畫一次才會換上（或拿掉）裝飾。
            if occasion?.isSameDay(as: oldValue) != true, occasion != nil || oldValue != nil { needsRender = true }
        }
    }
    public private(set) var settings = SceneSettings()
    public private(set) var timing = SceneTiming()
    private var needsRender = true
    /// 最後一次真正畫出來的畫面是否已經是靜止狀態；否則即使主題已靜止也要再畫一次最終的靜止畫面。
    private var renderedAtRest = false
    private var colorTexture: (any MTLTexture)?
    private var depthTexture: (any MTLTexture)?
    private var targetKey = ""
    private var offscreenTarget: (any MTLTexture)?
    private let gpuClock = GPUClock()

    private struct Transition {
        var from: any MTLTexture
        var style: TransitionPass.Style
        var elapsed: Double = 0
        var seed: Float
    }
    private var transition: Transition?
    private lazy var transitionPass = TransitionPass(context: context)
    private var stageTexture: (any MTLTexture)?
    private var transitionCount = 0
    private var lastKick: Float = 0
    /// 正在演的換歌玻璃波。
    private var songWave = BeatPulse()
    private var songWaveCount = 0
    private lazy var songWavePass = SongWavePass(context: context)
    /// 最近一次輸出的像素尺寸；還沒畫過時為 nil（沒有舊畫面，不做轉場）。
    private var lastLiveSize: (width: Int, height: Int)?

    /// 沒有 Metal 裝置時回傳 nil（呼叫端改用 Core Graphics 備援）。
    public init?(context: GPUContext? = .shared) {
        guard let context else { return nil }
        self.context = context
        device = context.device
        // 所有 GPU 工作走同一個佇列，貼圖上傳、模擬與繪製的先後順序才有保證。
        queue = context.queue
        renderer = SCNRenderer(device: context.device, options: nil)
        renderer.autoenablesDefaultLighting = false
        renderer.isJitteringEnabled = false
        renderer.isTemporalAntialiasingEnabled = false
        renderer.isPlaying = false
    }

    /// MSAA 取樣數：LOW 1、MEDIUM/HIGH 4。
    public static func sampleCount(_ quality: RenderQuality) -> Int { quality == .low ? 1 : 4 }

    /// 切換主題（不是 GPU 主題時清空）並套用設定。
    public func setTheme(_ id: ThemeID, settings: SceneSettings) {
        if themeID != id {
            beginTransition(prefersReducedMotion ? .fade : .entering(id))
            themeID = id
            theme = SceneThemeFactory.make(id)
            gpuTheme = theme == nil ? GPUThemeFactory.make(id, context: context) : nil
            theme?.stage.setUserCamera(yaw: userCamera.yaw, pitch: userCamera.pitch, zoom: userCamera.zoom)
            forwardArtwork()
            self.settings = settings
            theme?.apply(settings)
            gpuTheme?.apply(settings)
            renderer.scene = theme?.scene
            renderer.pointOfView = theme?.pointOfView
            timing = SceneTiming()
            needsRender = true
        } else {
            apply(settings)
        }
    }

    /// 設定有變才重新套用。
    public func apply(_ settings: SceneSettings) {
        guard settings != self.settings else { return }
        // 只有顏色、材質改變時淡化；尺寸、畫質改變直接套用（拖曳縮放時不能一直重來）。
        if settings.palette != self.settings.palette || settings.style != self.settings.style
            || settings.terrainSurface != self.settings.terrainSurface || settings.presentation != self.settings.presentation {
            beginTransition(.fade)
        }
        self.settings = settings
        theme?.apply(settings)
        gpuTheme?.apply(settings)
        renderer.pointOfView = theme?.pointOfView
        needsRender = true
    }

    /// 下一幀一定重繪（例如視窗重新顯示、尺寸改變）。
    public func invalidate() { needsRender = true }

    /// 正在播放的封面或 App 圖示（換主題時會帶到新主題）；改變時重繪一次。
    public private(set) var artwork: CenterArtwork?

    public func setNowPlaying(_ artwork: CenterArtwork?) {
        guard artwork != self.artwork else { return }
        // 封面晚到（先顯示 App 圖示再換成封面）不是換歌。
        let isNextSong = self.artwork?.kind == .cover && artwork?.kind == .cover
        self.artwork = artwork
        forwardArtwork()
        needsRender = true
        if isNextSong { startSongWave() }
    }

    /// 換歌：一圈玻璃波由中央掃過整個畫面。音樂停著、轉場中或「減少動態效果」時不演。拿不到封面的主題由宿主直接呼叫。
    public func startSongWave() {
        guard hasTheme, !isAtRest, !prefersReducedMotion, transition == nil, gpuTheme?.ownsSongChange != true else { return }
        songWaveCount &+= 1
        songWave = BeatPulse(strength: Self.songWaveStrength, seed: (Float(songWaveCount) * 0.618_034).truncatingRemainder(dividingBy: 1))
    }

    private static let songWaveStrength: Float = 0.8

    /// 只有圖片時（測試、截圖工具）當成封面。
    public func setArtwork(_ image: CGImage?) {
        setNowPlaying(image.map { CenterArtwork(id: "image-\(ObjectIdentifier($0).hashValue)", image: $0, kind: .cover) })
    }

    /// SceneKit 主題（黑洞）只放歌曲封面；Metal 主題也接受 App 圖示。
    private func forwardArtwork() {
        theme?.setArtwork(artwork?.kind == .cover ? artwork?.image : nil)
        gpuTheme?.setArtwork(artwork)
    }

    /// 使用者設定的鏡頭；中間換過 Metal 主題（例如選單預覽）再換回 3D 主題也要保留。
    private var userCamera: (yaw: Float, pitch: Float, zoom: Float) = (0, 0, 1)

    /// 使用者在雕塑模式旋轉／縮放鏡頭（明確的操作，靜音時也會重繪一次）。
    public func setUserCamera(yaw: Float, pitch: Float, zoom: Float) {
        userCamera = (yaw, pitch, zoom)
        theme?.stage.setUserCamera(yaw: yaw, pitch: pitch, zoom: zoom)
        needsRender = true
    }

    /// 前進一幀並畫進 layer 的下一個 drawable；畫面靜止時略過並回傳 false。
    @discardableResult
    public func render(frame: SpectrumFrame, dt: Double, into layer: CAMetalLayer) -> Bool {
        guard hasTheme else { return false }
        step(frame: frame, dt: dt)
        let width = Int(layer.drawableSize.width), height = Int(layer.drawableSize.height)
        guard width > 0, height > 0 else { return false }
        if isAtRest && renderedAtRest && !needsRender {
            timing.skippedFrames += 1
            timing.cpuEncodeMs = 0
            return false
        }
        guard let drawable = layer.nextDrawable(), let commandBuffer = queue.makeCommandBuffer() else { return false }
        let encodeStart = CACurrentMediaTime()
        encode(commandBuffer, target: drawable.texture)
        lastLiveSize = (drawable.texture.width, drawable.texture.height)
        commandBuffer.present(drawable)
        let gpu = gpuClock
        commandBuffer.addCompletedHandler { buffer in
            let ms = (buffer.gpuEndTime - buffer.gpuStartTime) * 1000
            if ms.isFinite, ms >= 0 { gpu.value.withLock { $0 = ms } }
        }
        commandBuffer.commit()
        timing.cpuEncodeMs = (CACurrentMediaTime() - encodeStart) * 1000
        timing.gpuMs = gpuClock.value.withLock { $0 }
        timing.renderedFrames += 1
        needsRender = false
        renderedAtRest = isAtRest
        return true
    }

    /// 前進一幀並離屏繪製，等 GPU 完成後讀回像素（GPU 時間是這一幀的精確值）。測試、截圖、主題預覽用。
    public func renderOffscreen(frame: SpectrumFrame, dt: Double, width: Int, height: Int) -> SceneImage? {
        guard hasTheme, width > 0, height > 0 else { return nil }
        step(frame: frame, dt: dt)
        guard let target = offscreenTexture(width: width, height: height), let commandBuffer = queue.makeCommandBuffer() else { return nil }
        let encodeStart = CACurrentMediaTime()
        encode(commandBuffer, target: target)
        lastLiveSize = (width, height)
        timing.cpuEncodeMs = (CACurrentMediaTime() - encodeStart) * 1000
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        let ms = (commandBuffer.gpuEndTime - commandBuffer.gpuStartTime) * 1000
        timing.gpuMs = ms.isFinite ? ms : 0
        timing.renderedFrames += 1
        needsRender = false
        renderedAtRest = isAtRest
        return image(of: target)
    }

    /// 把目前的狀態離屏畫一次，等待 GPU 時不佔用主執行緒；完成之前不要對同一個 renderer 再畫。狀態由 `advance` 前進，選單的即時縮圖用。
    public func snapshot(width: Int, height: Int) async -> SceneImage? {
        guard hasTheme, width > 0, height > 0, let target = offscreenTexture(width: width, height: height),
              let commandBuffer = queue.makeCommandBuffer() else { return nil }
        encode(commandBuffer, target: target)
        await withCheckedContinuation { done in
            commandBuffer.addCompletedHandler { _ in done.resume() }
            commandBuffer.commit()
        }
        return image(of: target)
    }

    private func offscreenTexture(width: Int, height: Int) -> (any MTLTexture)? {
        if let offscreenTarget, offscreenTarget.width == width, offscreenTarget.height == height { return offscreenTarget }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        // 與 App 的 CAMetalLayer（framebufferOnly）一樣不能取樣，主題誤讀輸出畫面時驗證層會抓到。
        descriptor.usage = .renderTarget
        descriptor.storageMode = .shared
        offscreenTarget = device.makeTexture(descriptor: descriptor)
        return offscreenTarget
    }

    private func image(of target: any MTLTexture) -> SceneImage {
        let width = target.width, height = target.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            target.getBytes(base, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        return SceneImage(width: width, height: height, pixels: pixels, timing: timing)
    }

    /// 只前進主題狀態、不繪製（量 CPU update 用）。
    public func advance(frame: SpectrumFrame, dt: Double) {
        guard hasTheme else { return }
        step(frame: frame, dt: dt)
    }

    /// 主題目前是否靜止（轉場進行中不算）。
    public var isAtRest: Bool { transition == nil && songWave.strength == 0 && (theme?.isAtRest ?? gpuTheme?.isAtRest ?? true) }

    private func step(frame: SpectrumFrame, dt rawDT: Double) {
        let start = CACurrentMediaTime()
        let wasAtRest = isAtRest
        let dt = Self.clampDT(rawDT)
        var frame = frame
        if prefersReducedMotion { (frame.features.drop, frame.features.tension) = (0, 0) }
        theme?.update(frame: frame, dt: dt)
        gpuTheme?.setOccasion(occasion, calm: prefersReducedMotion)
        gpuTheme?.update(frame: frame, dt: dt)
        lastKick = max(BeatField.unit(frame.features.kick), lastKick * exp(-Float(dt) / 0.11))
        if var active = transition {
            active.elapsed += dt * transitionSpeed
            transition = active.elapsed < active.style.duration ? active : nil
        }
        if songWave.strength > 0 {
            songWave.age += Float(dt)
            if songWave.age >= SongWavePass.duration { songWave = BeatPulse() }
        }
        timing.cpuUpdateMs = (CACurrentMediaTime() - start) * 1000
        if !wasAtRest || !isAtRest { renderedAtRest = false }
    }

    // MARK: - 轉場

    /// 把目前的畫面（可能本身就在轉場）凍結成貼圖，接著由新狀態淡入。還沒有即時畫面時不做事。
    private func beginTransition(_ style: TransitionPass.Style) {
        guard transitionsEnabled else {
            // 視窗隱藏時換主題：隱藏前還沒跑完的轉場也作廢，下次顯示直接是新主題。
            transition = nil
            return
        }
        guard hasTheme, let size = lastLiveSize else { return }
        songWave = BeatPulse()
        guard let snapshot = context.texture(width: size.width, height: size.height, format: .bgra8Unorm, label: "transition from"),
              let commandBuffer = queue.makeCommandBuffer() else { return }
        encode(commandBuffer, target: snapshot)
        commandBuffer.commit()
        // 換主題的粒子轉場進行中又換配色：維持粒子轉場的樣子，只從目前畫面重新開始。
        transitionCount &+= 1
        let seed = (Float(transitionCount) * 0.618_034).truncatingRemainder(dividingBy: 1)
        transition = Transition(from: snapshot, style: style, seed: seed)
        renderedAtRest = false
        needsRender = true
    }

    private static func clampDT(_ dt: Double) -> Double { dt.isFinite ? min(0.05, max(0, dt)) : 0 }

    /// 目前的完整畫面：轉場或換歌的玻璃波進行中先畫進中繼貼圖再合成，否則直接畫到 target。
    private func encode(_ commandBuffer: any MTLCommandBuffer, target: any MTLTexture) {
        guard transition != nil || songWave.strength > 0 else {
            if stageTexture != nil {
                stageTexture = nil
                transitionPass.releaseTextures()
                songWavePass.releaseTextures()
            }
            encodeTheme(commandBuffer, target: target)
            return
        }
        if stageTexture?.width != target.width || stageTexture?.height != target.height {
            stageTexture = context.texture(width: target.width, height: target.height, format: .bgra8Unorm, label: "stage")
        }
        guard let stageTexture else { return encodeTheme(commandBuffer, target: target) }
        encodeTheme(commandBuffer, target: stageTexture)
        guard let transition else {
            songWavePass.encode(commandBuffer, from: stageTexture, target: target, pulse: songWave, scale: contentScale,
                                amount: settings.effects.amount, accent: accent)
            return
        }
        transitionPass.encode(commandBuffer, from: transition.from, to: stageTexture, target: target, style: transition.style,
                              progress: Float(transition.elapsed / transition.style.duration), scale: contentScale, seed: transition.seed,
                              kick: lastKick, amount: settings.effects.amount, accent: accent)
    }

    /// 轉場的光用配色的主色；材質主題沒有用配色時用中性的冷白。
    private var accent: SIMD3<Float> {
        guard themeID?.usesSculptureStyle != true || settings.style == .palette else { return SIMD3(0.80, 0.87, 0.98) }
        return Palette(settings.palette).simd.1
    }

    private func encodeTheme(_ commandBuffer: any MTLCommandBuffer, target: any MTLTexture) {
        if let gpuTheme {
            gpuTheme.encode(GPUPass(context: context, commandBuffer: commandBuffer, target: target, scale: contentScale))
        } else {
            encodeScene(commandBuffer, target: target, width: target.width, height: target.height)
        }
    }

    private func encodeScene(_ commandBuffer: any MTLCommandBuffer, target: any MTLTexture, width: Int, height: Int) {
        let samples = Self.sampleCount(settings.quality)
        let key = "\(width)x\(height)x\(samples)"
        if key != targetKey { makeTargets(width: width, height: height, samples: samples, key: key) }
        let pass = MTLRenderPassDescriptor()
        if samples > 1, let colorTexture {
            pass.colorAttachments[0].texture = colorTexture
            pass.colorAttachments[0].resolveTexture = target
            pass.colorAttachments[0].storeAction = .multisampleResolve
        } else {
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].storeAction = .store
        }
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.depthAttachment.texture = depthTexture
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        pass.depthAttachment.clearDepth = 1
        renderer.pointOfView = theme?.pointOfView
        // 節點的修改先停在隱式交易裡，要等 run loop 結束才會進入呈現樹；我們在同一個時鐘回呼裡就要畫，所以先套用。
        SCNTransaction.flush()
        renderer.render(withViewport: CGRect(x: 0, y: 0, width: width, height: height), commandBuffer: commandBuffer, passDescriptor: pass)
    }

    private func makeTargets(width: Int, height: Int, samples: Int, key: String) {
        targetKey = key
        // 多重取樣的貼圖是 memoryless（見 `GPUContext.texture`）：SCNRenderer 會一直留住最後一次的附件，換成 Metal 主題後也放不掉。
        colorTexture = samples > 1 ? context.texture(width: width, height: height, format: .bgra8Unorm, samples: samples, label: "scene color") : nil
        depthTexture = context.texture(width: width, height: height, format: .depth32Float, usage: .renderTarget, samples: samples, label: "scene depth")
    }
}

/// Metal 完成回呼（其他執行緒）寫入、主執行緒讀取的最近一幀 GPU 時間。
private final class GPUClock: Sendable {
    let value = Mutex<Double>(0)
}
