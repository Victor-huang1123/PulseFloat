import CoreGraphics
import Foundation
import PulseFloatCore
import PulseFloatScene

struct Capture {
    var verse: SceneImage?
    var chorus: SceneImage?
    var silent: SceneImage?
    var staticInSilence = false
    var restReported = false
}

/// 跑一段示範音樂並在主歌、副歌拍點、靜音三個時間點截圖。
@MainActor
func capture(_ theme: ThemeID, presentation: ScenePresentation, style: SculptureStyle, quality: RenderQuality = baseQuality,
             palette: PaletteID = palette) -> Capture {
    var result = Capture()
    guard let renderer = SceneRenderer() else { return result }
    renderer.setTheme(theme, settings: settings(theme, presentation: presentation, style: style, quality: quality, palette: palette))
    renderer.setNowPlaying(nowPlaying)
    let audio = makeAudio()
    // GPU 模擬類的主題每一幀都要真的畫，才會和 App 裡看到的一樣；SceneKit 主題只前進狀態就好。
    func step() {
        renderer.occasion = occasion(audio.seconds)
        if theme.isScene { renderer.advance(frame: audio.next(dt: dt), dt: dt) } else { _ = renderer.renderOffscreen(frame: audio.next(dt: dt), dt: dt, width: width, height: height) }
    }
    func advance(to seconds: Double) { while audio.seconds < seconds - 1e-6 { step() } }
    // 真實音樂：前段與後段各找一個重的大鼓；合成音樂的時間點是固定的。
    let length = Double(track.count / 2) / DemoAudio.sampleRate
    let moments = track.isEmpty ? (4.26, 12.53) : (Double(kickFrame(after: length * 0.3) + 12) * dt, Double(kickFrame(after: length * 0.6) + 3) * dt)
    advance(to: moments.0)
    result.verse = renderer.renderOffscreen(frame: audio.next(dt: dt), dt: dt, width: width, height: height)
    advance(to: moments.1)
    result.chorus = renderer.renderOffscreen(frame: audio.next(dt: dt), dt: dt, width: width, height: height)
    audio.program = .silence
    let silenceEnd = audio.seconds + 4
    while audio.seconds < silenceEnd { step() }
    result.silent = renderer.renderOffscreen(frame: audio.next(dt: dt), dt: dt, width: width, height: height)
    result.restReported = renderer.isAtRest
    let again = renderer.renderOffscreen(frame: audio.next(dt: dt), dt: dt, width: width, height: height)
    result.staticInSilence = again?.pixels == result.silent?.pixels
    return result
}

/// 舊的 Core Graphics renderer 在主歌、副歌拍點、靜音的畫面（深色／淺色桌布）。
@MainActor
func referenceSheet(_ theme: ThemeID) {
    let renderer = RendererFactory.make(theme: theme)
    let audio = makeAudio()
    var look = VisualizerConfig.Look(theme: theme, palette: palette)
    look.sculptureStyle = defaultStyle(theme)
    let pt = CGSize(width: Double(width) / 2, height: Double(height) / 2)
    guard let layer = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
    layer.translateBy(x: 0, y: CGFloat(height)); layer.scaleBy(x: 2, y: -2)
    func step() {
        renderer.draw(in: layer, size: pt, frame: audio.next(dt: dt), look: look,
                      options: RenderOptions(fade: 1 - exp(-dt / 0.07), scale: 2, dt: dt, sculptureStyle: look.sculptureStyle,
                                             artwork: nowPlaying))
    }
    var moments: [CGImage?] = []
    while audio.seconds < 4.26 { step() }
    moments.append(layer.makeImage())
    while audio.seconds < 12.53 { step() }
    moments.append(layer.makeImage())
    audio.program = .silence
    while audio.seconds < 16.5 { step() }
    moments.append(layer.makeImage())
    func over(_ image: CGImage?, _ top: RGB, _ bottom: RGB) -> CGImage? {
        guard let image, let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let gradient = CGGradient(colorsSpace: nil, colors: [top.cgColor(), bottom.cgColor()] as CFArray, locations: nil) else { return nil }
        ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: height), end: .zero, options: [])
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }
    let cells = [moments.map { over($0, darkTop, darkBottom) }, moments.map { over($0, lightTop, lightBottom) }]
    let captions = [["CG·深色·主歌", "CG·深色·副歌拍點", "CG·深色·靜音"], ["CG·淺色·主歌", "CG·淺色·副歌拍點", "CG·淺色·靜音"]]
    if let image = sheet(cells, captions: captions, cellWidth: width / 2, cellHeight: height / 2) { save(image, "\(theme.rawValue)-reference.png") }
    print("wrote \(theme.rawValue)-reference.png")
}
