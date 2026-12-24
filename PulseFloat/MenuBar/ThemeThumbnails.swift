import AppKit
import PulseFloatCore
import PulseFloatScene

/// 主題選單的縮圖：用真正的 renderer 畫一張「副歌拍點」的畫面（合成示範音樂經過真實的特徵引擎），
/// 疊在深色圓角底上，128×48 pt @2x。只在主執行緒使用；工作切成小段，每用掉幾毫秒就讓出主執行緒，視窗的動畫不會停頓。
@MainActor
final class ThemeThumbnails {
    static let size = NSSize(width: 128, height: 48)
    static let pixels = (width: Int(size.width * scale), height: Int(size.height * scale))
    private static let background = RGB(red: 18, green: 21, blue: 32)
    private static let scale: CGFloat = 2
    private static let cornerRadius: CGFloat = 7
    /// 跑到副歌拍點的示範音樂（只留最後 4 秒，夠讓所有主題進入穩定狀態）；第一次用到時才算。
    private static var frames: [SpectrumFrame] = []

    private let look: VisualizerConfig.Look
    private let renderer = SceneRenderer()
    private var sliceStart = CACurrentMediaTime()

    /// 依目前的配色與雕塑色彩產生縮圖。
    init(look: VisualizerConfig.Look) { self.look = look }

    /// 這一小段已經用掉 4 ms 時，先讓主執行緒去畫下一幀。
    private func breathe() async {
        guard CACurrentMediaTime() - sliceStart > 0.004 else { return }
        try? await Task.sleep(for: .milliseconds(13))
        sliceStart = CACurrentMediaTime()
    }

    private func music() async -> [SpectrumFrame] {
        if Self.frames.isEmpty {
            // DemoAudio 每 8 秒切換主歌／副歌，12.53 秒是副歌的第 2 拍之後。
            let audio = DemoAudio(seed: 7)
            var made: [SpectrumFrame] = []
            made.reserveCapacity(760)
            while audio.seconds < 12.53 {
                made.append(audio.next(dt: 1.0 / 60))
                await breathe()
                if Task.isCancelled { return [] }
            }
            Self.frames = Array(made.suffix(240))
        }
        return Self.frames
    }

    /// 畫一張縮圖；Task 被取消時回傳 nil。
    func image(for theme: ThemeID) async -> NSImage? {
        // 更新後第一次啟動時 pipeline 還在背景編譯；不等的話會在主執行緒上重新編譯一次，動畫會停頓。
        await GPUContext.shared?.prewarmFinished()
        let frames = await music()
        guard let last = frames.last, !Task.isCancelled else { return nil }
        let (width, height) = Self.pixels
        guard theme.rendersOnGPU, let renderer else {
            return Self.rounded(Self.drawCoreGraphics(theme, frames: frames, look: look, width: width, height: height, scale: Self.scale))
        }
        Self.prepare(renderer, theme: theme, look: look)
        // GPU 模擬類的主題需要真的畫過幾幀才有內容；其他主題只前進狀態。
        var index = 0
        while index < frames.count - 1 {
            if index % 8 == 0 {
                _ = renderer.renderOffscreen(frame: frames[index], dt: 1.0 / 60, width: width, height: height)
            } else {
                renderer.advance(frame: frames[index], dt: 1.0 / 60)
            }
            index += 1
            await breathe()
            if Task.isCancelled { return nil }
        }
        return renderer.renderOffscreen(frame: last, dt: 1.0 / 60, width: width, height: height).flatMap(Self.framed)
    }

    /// 縮圖用的主題設定：3D 主題填滿畫面，畫質中等，跳動力度固定用標準。
    static func prepare(_ renderer: SceneRenderer, theme: ThemeID, look: VisualizerConfig.Look) {
        var settings = SceneSettings(look: look, aspect: Double(size.width / size.height))
        settings.presentation = .compact
        settings.quality = .medium
        settings.force = 1
        renderer.contentScale = Float(scale)
        renderer.setTheme(theme, settings: settings)
    }

    /// 還沒畫好時的空底圖；大小相同，圖片補上時選單的寬度不會跳。
    static let placeholder = NSImage(size: size, flipped: false) { rect in
        guard let context = NSGraphicsContext.current?.cgContext else { return false }
        context.setFillColor(background.cgColor())
        context.addPath(CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil))
        context.fillPath()
        return true
    }

    /// 疊上深色底、切圓角。
    static func framed(_ image: SceneImage) -> NSImage? { rounded(image.composited(top: background, bottom: background)) }

    private static func drawCoreGraphics(_ theme: ThemeID, frames: [SpectrumFrame], look: VisualizerConfig.Look,
                                         width: Int, height: Int, scale: CGFloat) -> CGImage? {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(background.cgColor())
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        let renderer = RendererFactory.make(theme: theme)
        var thumbLook = look
        thumbLook.theme = theme
        let options = RenderOptions(isThumbnail: true, fade: 1 - exp(-(1.0 / 60) / 0.07), scale: scale, dt: 1.0 / 60,
                                    sculptureStyle: look.sculptureStyle)
        // 讓有時間狀態的主題（脈衝、鏡頭）跑一小段再截圖；只畫最後一幀到圖上。
        var index = max(0, frames.count - 12)
        while index < frames.count {
            if index == frames.count - 1 {
                context.saveGState()
                renderer.draw(in: context, size: size, frame: frames[index], look: thumbLook, options: options)
                context.restoreGState()
            } else if let scratch = scratchContext(width: width, height: height, scale: scale) {
                renderer.draw(in: scratch, size: size, frame: frames[index], look: thumbLook, options: options)
            }
            index += 1
        }
        return context.makeImage()
    }

    private static var scratch: CGContext?
    private static func scratchContext(width: Int, height: Int, scale: CGFloat) -> CGContext? {
        if let scratch, scratch.width == width, scratch.height == height { return scratch }
        let made = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                             space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        made?.translateBy(x: 0, y: CGFloat(height))
        made?.scaleBy(x: scale, y: -scale)
        scratch = made
        return made
    }

    /// 圓角裁切成 NSImage（選單會依 size 以 pt 顯示）。
    private static func rounded(_ image: CGImage?) -> NSImage? {
        guard let image else { return nil }
        return NSImage(size: size, flipped: false) { rect in
            NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).addClip()
            NSGraphicsContext.current?.cgContext.draw(image, in: rect)
            return true
        }
    }
}
