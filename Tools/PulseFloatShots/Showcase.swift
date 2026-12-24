import AVFoundation
import CoreGraphics
import CoreText
import Foundation
import PulseFloatCore
import PulseFloatScene

/// 示範影片的一段：主題、秒數，以及這一段要用的配色、材質與爆點時間。
struct ShowcaseScene {
    let theme: ThemeID
    let seconds: Double
    let palette: PaletteID
    let style: SculptureStyle
    /// 這一段開始後幾秒放爆點（對齊最近的大鼓）；nil 時由偵測器從音樂判斷。
    let drop: Double?

    /// `主題:秒數[:配色[:材質[:爆點秒數]]]`，例如 `bars:5.6:glacier`、`mobius:6::amber`、`city:7.5:aurora::3.75`。
    init?(_ text: String) {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, let theme = ThemeID(rawValue: parts[0]), let seconds = Double(parts[1]), seconds > 0 else { return nil }
        self.theme = theme
        self.seconds = seconds
        self.palette = parts.count > 2 ? PaletteID(rawValue: parts[2]) ?? .aurora : .aurora
        self.style = parts.count > 3 ? SculptureStyle(rawValue: parts[3]) ?? defaultStyle(theme) : defaultStyle(theme)
        self.drop = parts.count > 4 ? Double(parts[4]) : nil
    }

    var title: String { theme.title }
}

/// 1920×1080、60 fps 的示範影片：桌布上一條置中的浮動視窗，下方是主題名稱。畫面用 App 的 SceneRenderer 逐格算出來，
/// 主題之間是 App 裡真正的轉場。回傳是否成功。
@MainActor
func exportShowcase(to url: URL, scenes: [ShowcaseScene]) async -> Bool {
    let canvasWidth = 1920, canvasHeight = 1080, viewWidth = 1760, viewHeight = 678
    let left = (canvasWidth - viewWidth) / 2, top = 150
    guard let renderer = SceneRenderer(), let first = scenes.first,
          let wallpaper = pixels(width: canvasWidth, height: canvasHeight, draw: { drawWallpaper($0, width: canvasWidth, height: canvasHeight) }) else { return false }
    let captions = scenes.map { scene in
        pixels(width: canvasWidth, height: 130) { label($0, scene.title, x: CGFloat(left + 8), y: 46, size: 50) } ?? []
    }

    // 視窗是 520×200 pt 左右的比例，只是用更高的像素密度算，線條粗細和 App 裡相同。
    renderer.contentScale = Float(viewWidth) / 520
    renderer.transitionsEnabled = true
    func settings(_ scene: ShowcaseScene) -> SceneSettings {
        SceneSettings(style: scene.style, palette: scene.palette, presentation: .compact, quality: .high,
                      aspect: Double(viewWidth) / Double(viewHeight), effects: effects)
    }
    renderer.setTheme(first.theme, settings: settings(first))
    renderer.setNowPlaying(nowPlaying)
    let starts = scenes.reduce(into: [0.0]) { $0.append(($0.last ?? 0) + $1.seconds) }
    let total = Int((starts.last ?? 0) * 60)
    var (frames, chunks) = analyse(makeAudio(), frames: total)
    for (scene, start) in zip(scenes, starts) {
        if let drop = scene.drop { stage(drop: start + drop, from: start, until: start + scene.seconds, in: &frames) }
    }
    guard let film = Film(url: url, width: canvasWidth, height: canvasHeight, megabits: 24, sound: chunks) else { return false }
    var index = 0, frame = 0, songs = 0, hand = gesture.map { PointerPlayer($0, startingAt: -0.5) }
    while frame < total {
        let time = Double(frame) / 60
        if index + 1 < scenes.count, time >= starts[index + 1] {
            index += 1
            renderer.setTheme(scenes[index].theme, settings: settings(scenes[index]))
        }
        // 封面粒子與黑膠唱機播到一半換歌，看得到粒子重組與換唱片；有爆點的段落等爆點演完再換。
        let change = starts[index] + (scenes[index].drop.map { $0 + 3 } ?? scenes[index].seconds * 0.5)
        if time >= change, time - 1.0 / 60 < change, scenes[index].theme == .cover || scenes[index].theme == .vinyl {
            songs += 1
            renderer.setNowPlaying(DemoArtwork.artwork(songs))
        }
        renderer.occasion = occasion(time)
        hand?.advance(dt: dt, size: SIMD2(Float(viewWidth), Float(viewHeight)) / renderer.contentScale, on: renderer)
        guard let image = renderer.renderOffscreen(frame: frames[frame], dt: dt, width: viewWidth, height: viewHeight) else { return false }
        // 標題淡入，換主題前淡出；影片開頭與結尾整個畫面淡入淡出。
        let inside = time - starts[index], remaining = starts[index + 1] - time
        let caption = min(1, max(0, (inside - 0.25) / 0.4)) * min(1, max(0, remaining / 0.3))
        let curtain = min(1, time / 0.5) * min(1, max(0, (Double(total) / 60 - time) / 0.8))
        let ok = await film.append { buffer, rowBytes in
            wallpaper.withUnsafeBufferPointer { source in
                guard let base = source.baseAddress else { return }
                var y = 0
                while y < canvasHeight { memcpy(buffer + y * rowBytes, base + y * canvasWidth * 4, canvasWidth * 4); y += 1 }
            }
            blend(image.pixels, width: viewWidth, height: viewHeight, onto: buffer + top * rowBytes + left * 4, rowBytes: rowBytes, amount: 1)
            blend(captions[index], width: canvasWidth, height: 130, onto: buffer + (top + viewHeight + 40) * rowBytes, rowBytes: rowBytes, amount: caption)
            if let hand, let ctx = frameContext(buffer, width: canvasWidth, height: canvasHeight, rowBytes: rowBytes) {
                // 畫面放大了三倍多，游標不必跟著那麼大。
                hand.draw(in: ctx, origin: CGPoint(x: left, y: top), canvasHeight: canvasHeight, scale: CGFloat(renderer.contentScale), size: 0.8)
            }
            if curtain < 1 { fade(buffer, width: canvasWidth, height: canvasHeight, rowBytes: rowBytes, amount: curtain) }
        }
        guard ok else { return false }
        frame += 1
    }
    return await film.finish()
}

/// 把 start…end 這一段的爆點改成只發生在 time 附近的那一下大鼓，張力由段落開頭（最多 4 秒前）往上升。
private func stage(drop time: Double, from start: Double, until end: Double, in frames: inout [SpectrumFrame]) {
    let first = max(0, Int(start * 60)), last = min(frames.count, Int(end * 60)), wanted = Int(time * 60)
    let near = max(first, wanted - 15)..<min(last, wanted + 16)
    guard let hit = near.max(by: { frames[$0].features.kick < frames[$1].features.kick }) else { return }
    let ramp = Float(min(240, max(1, hit - first)))
    for index in first..<last {
        frames[index].features.drop = index == hit ? 1 : 0
        frames[index].features.tension = index < hit ? max(0, 1 - Float(hit - index) / ramp) : 0
    }
    frames[hit].features.kick = 1
}

/// 深色的抽象桌布：斜向漸層加上幾團柔和的光。
private func drawWallpaper(_ ctx: CGContext, width: Int, height: Int) {
    let space = CGColorSpace(name: CGColorSpace.sRGB)
    func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a) }
    if let gradient = CGGradient(colorsSpace: space, colors: [color(17, 20, 38), color(10, 12, 22), color(7, 8, 14)] as CFArray, locations: [0, 0.55, 1]) {
        ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: height), end: CGPoint(x: width, y: 0), options: [])
    }
    for (x, y, radius, tint) in [(0.18, 0.86, 900.0, color(46, 72, 150, 0.26)), (0.86, 0.72, 820.0, color(96, 48, 140, 0.20)), (0.55, 0.02, 980.0, color(20, 92, 110, 0.18))] {
        guard let clear = tint.copy(alpha: 0), let glow = CGGradient(colorsSpace: space, colors: [tint, clear] as CFArray, locations: nil) else { continue }
        let center = CGPoint(x: Double(width) * x, y: Double(height) * y)
        ctx.drawRadialGradient(glow, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
    }
}

/// 用 Core Graphics 畫一張預乘 BGRA 圖。
private func pixels(width: Int, height: Int, draw: (CGContext) -> Void) -> [UInt8]? {
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let ok = bytes.withUnsafeMutableBytes { raw in
        guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
        draw(ctx)
        return true
    }
    return ok ? bytes : nil
}

/// 視窗合成用的公式：結果 = 前景 + (1 − alpha) × 背景。
private func blend(_ source: [UInt8], width: Int, height: Int, onto target: UnsafeMutablePointer<UInt8>, rowBytes: Int, amount: Double) {
    let gain = Int((min(1, max(0, amount)) * 256).rounded())
    guard gain > 0, source.count >= width * height * 4 else { return }
    source.withUnsafeBufferPointer { pixels in
        var y = 0
        while y < height {
            let row = target + y * rowBytes
            var i = y * width * 4
            let end = i + width * 4
            var o = 0
            while i < end {
                let rest = 255 - (Int(pixels[i + 3]) * gain) >> 8
                row[o] = UInt8(min(255, (Int(pixels[i]) * gain) >> 8 + Int(row[o]) * rest / 255))
                row[o + 1] = UInt8(min(255, (Int(pixels[i + 1]) * gain) >> 8 + Int(row[o + 1]) * rest / 255))
                row[o + 2] = UInt8(min(255, (Int(pixels[i + 2]) * gain) >> 8 + Int(row[o + 2]) * rest / 255))
                i += 4
                o += 4
            }
            y += 1
        }
    }
}

private func fade(_ target: UnsafeMutablePointer<UInt8>, width: Int, height: Int, rowBytes: Int, amount: Double) {
    let gain = Int((min(1, max(0, amount)) * 256).rounded())
    var y = 0
    while y < height {
        let row = target + y * rowBytes
        var x = 0
        while x < width * 4 { row[x] = UInt8((Int(row[x]) * gain) >> 8); x += 1 }
        y += 1
    }
}
