import AVFoundation
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PulseFloatCore
import PulseFloatScene
import UniformTypeIdentifiers

// PulseFloatShots：用真正的 SceneRenderer 產生設計探索截圖與效能數據。
// 用法：PulseFloatShots <輸出資料夾> [--themes bars,fluid,blackhole | all] [選項…]
//   （預設）每個主題一張總表 <theme>-sheet.png：列＝深色／淺色桌布（3D 主題另有雕塑模式），欄＝主歌、副歌拍點、靜音，以及各別 PNG。
//   --strip            <theme>-strip.png：從一個重的大鼓開始、每 50 ms 一格的 12 格連續動作（看動畫最重要的一張）。
//                      每格標出這段時間偵測到的打擊：K 大鼓、S 小鼓／hi-hat，後面是強度。--at <秒數> 從哪裡開始找大鼓。
//   --rest             <theme>-rest.png：音樂停止到完全靜止、再重新開始的 12 格。
//   --drop             <theme>-drop.png：在 --at 之後的大鼓上放一次爆點，15 格看完整個大場面（爆點前 1 秒與前 50 ms 各一格，之後到 2.4 秒）。
//                      爆點前 3 秒張力由 0 升到 1；格子上的毫秒數以爆點為 0，標記 D。
//   --song             換到下一首歌的動畫。
//   --step <毫秒>      --strip 每兩格相隔多久（預設 50）；--silence 從頭到尾沒有音樂。
//   --occasion christmas | newyear:<秒數>  節日（雪夜、城市煙火）；秒數是第一格在午夜之前多久，負的是之後。連續動作、影片與效能都適用。
//   --light            上面幾種影格改疊在淺色桌布上。--cells 另外把每一格存成原尺寸的 PNG。
//   --styles           <theme>-styles.png：所有材質色彩（雕塑類主題）或所有配色（其他主題）。
//   --video <秒數>     <theme>.mp4：60 fps、含示範音樂。--reel <秒數> 把所有 --themes 接成 reel.mp4（含轉場與換封面）。
//   --showcase "bars:5.6:glacier,mobius:6::amber"  showcase.mp4：1080p 桌布上的示範影片，每段是 主題:秒數[:配色[:材質[:爆點秒數]]]。
//   --reference        <theme>-reference.png：舊的 Core Graphics 版本在同樣時間點的畫面（移植時對照用）。
//   --transition a,b   transition-a-b.png：主題 a → b 的 12 格轉場。
//   --perf             report.md／perf.json：CPU、GPU 每幀時間。--quick 減少取樣；--perf-drop 每 2.5 秒放一次爆點，量大場面進行中的時間。
//   --audio <音檔>     用真實音樂取代合成的示範音樂（總表、影格、影片、效能都適用）。
//   --palette ember --style amber --effects vivid --quality high --size 804x310
//   --artwork <圖檔>（預設是程式畫的示範封面；--artwork app 是 App 圖示；--no-artwork 不放）
//   --pipelines <檔案>  （取代輸出資料夾）重新產生 PipelineCatalog.swift：背景預先編譯的 pipeline 清單。
// 效能：每個主題 × 畫質 × 呈現方式，量 CPU update、CPU encode、GPU（離屏，等 GPU 完成，精確到該幀）。

let arguments = CommandLine.arguments
if arguments.count == 3, arguments[1] == "--pipelines" {
    guard let source = PipelineSurvey.catalogSource() else { print("pipeline 清單產生失敗"); exit(1) }
    try source.write(toFile: arguments[2], atomically: true, encoding: .utf8)
    print("wrote \(arguments[2])")
    exit(0)
}
guard arguments.count >= 2, !arguments[1].hasPrefix("-") else {
    print("usage: PulseFloatShots <outDir> [--themes a,b|all] [--strip] [--rest] [--drop] [--song] [--light] [--styles] [--video s] [--reel s] [--showcase a:s,b:s] [--transition a,b] [--cells] [--perf] [--perf-drop] [--no-sheet]")
    print("       [--audio file] [--at s] [--palette id] [--style id] [--effects id] [--quality id] [--size WxH] [--artwork file|app] [--no-artwork] [--step ms] [--silence] [--occasion christmas|newyear:s]（說明見 main.swift 開頭）")
    print("       PulseFloatShots --pipelines <PipelineCatalog.swift>")
    exit(2)
}
let outDir = URL(fileURLWithPath: arguments[1], isDirectory: true)
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

func option(_ name: String) -> String? {
    guard let i = arguments.firstIndex(of: name), i + 1 < arguments.count else { return nil }
    return arguments[i + 1]
}
let themeNames = option("--themes") ?? "all"
let themes: [ThemeID] = themeNames == "all" ? ThemeID.selectable : themeNames.split(separator: ",").map { name in
    guard let theme = ThemeID(rawValue: String(name)) else { print("沒有這個主題：\(name)"); exit(2) }
    return theme
}
let palette = option("--palette").flatMap(PaletteID.init(rawValue:)) ?? .aurora
let effects = option("--effects").flatMap(EffectLevel.init(rawValue:)) ?? .standard
let baseQuality = option("--quality").flatMap(RenderQuality.init(rawValue:)) ?? .high
let baseStyle = option("--style").flatMap(SculptureStyle.init(rawValue:))
let quick = arguments.contains("--quick")
let artworkImage: CGImage? = option("--artwork").flatMap { path in
    CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
} ?? (arguments.contains("--no-artwork") ? nil : DemoArtwork.image(0))
let nowPlaying: CenterArtwork? = option("--artwork") == "app" ? DemoArtwork.appIcon()
    : artworkImage.map { CenterArtwork(id: "shots", image: $0, kind: .cover) }
/// `--audio` 的音樂（48 kHz 交錯立體聲）；沒有時為空，用合成的示範音樂。
let track: [Float] = option("--audio").map { path in
    let made = decodeAudio(path)
    if made.isEmpty { print("讀不到音檔：\(path)"); exit(2) }
    return made
} ?? []
let sizeParts = (option("--size") ?? "1040x400").split(separator: "x").compactMap { Int($0) }
let width = sizeParts.count == 2 ? max(16, sizeParts[0]) : 1040, height = sizeParts.count == 2 ? max(8, sizeParts[1]) : 400
let dt = 1.0 / 60

let darkTop = RGB(red: 30, green: 36, blue: 54), darkBottom = RGB(red: 9, green: 11, blue: 19)
let lightTop = RGB(red: 243, green: 241, blue: 236), lightBottom = RGB(red: 216, green: 212, blue: 204)

func defaultStyle(_ theme: ThemeID) -> SculptureStyle {
    if let baseStyle { return baseStyle }
    switch theme {
    case .blackHole: return .amber
    case .particleSphere: return .aurora
    default: return .porcelain
    }
}

func save(_ image: CGImage, _ name: String) {
    let url = outDir.appendingPathComponent(name)
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
    CGImageDestinationAddImage(destination, image, nil)
    CGImageDestinationFinalize(destination)
}

func label(_ ctx: CGContext, _ text: String, x: CGFloat, y: CGFloat, size: CGFloat = 22, dark: Bool = true) {
    let font = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
    let color = dark ? CGColor(gray: 1, alpha: 0.85) : CGColor(gray: 0, alpha: 0.75)
    let attributed = NSAttributedString(string: text, attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
    ])
    let line = CTLineCreateWithAttributedString(attributed)
    ctx.textPosition = CGPoint(x: x, y: y)
    CTLineDraw(line, ctx)
}

/// 把 rows × cols 張圖拼成一張（CG 座標原點在左下，第一列放最上面）。
func sheet(_ cells: [[CGImage?]], captions: [[String]], cellWidth: Int, cellHeight: Int) -> CGImage? {
    let rows = cells.count, cols = cells.first?.count ?? 0
    let gap = 8
    let w = cols * cellWidth + (cols + 1) * gap, h = rows * cellHeight + (rows + 1) * gap
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
    ctx.setFillColor(CGColor(gray: 0.5, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    var r = 0
    while r < rows {
        var c = 0
        while c < cols {
            let x = gap + c * (cellWidth + gap), y = h - (r + 1) * (cellHeight + gap)
            if let image = cells[r][c] {
                ctx.draw(image, in: CGRect(x: x, y: y, width: cellWidth, height: cellHeight))
            }
            let caption = captions[r][c]
            label(ctx, caption, x: CGFloat(x + 14), y: CGFloat(y + 14), dark: !caption.contains("淺色"))
            c += 1
        }
        r += 1
    }
    return ctx.makeImage()
}

/// 讀進音檔並轉成 48 kHz 交錯立體聲；失敗回傳空陣列。
func decodeAudio(_ path: String) -> [Float] {
    guard let file = try? AVAudioFile(forReading: URL(fileURLWithPath: path)),
          let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)), (try? file.read(into: input)) != nil,
          let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: DemoAudio.sampleRate, channels: 2, interleaved: false),
          let converter = AVAudioConverter(from: file.processingFormat, to: format),
          let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Double(input.frameLength) * DemoAudio.sampleRate / file.processingFormat.sampleRate) + 64)
    else { return [] }
    nonisolated(unsafe) var pending: AVAudioPCMBuffer? = input
    converter.convert(to: output, error: nil) { _, status in
        defer { pending = nil }
        status.pointee = pending == nil ? .endOfStream : .haveData
        return pending
    }
    guard let channels = output.floatChannelData else { return [] }
    var samples = [Float](repeating: 0, count: Int(output.frameLength) * 2)
    var i = 0
    while i < samples.count { samples[i] = channels[i % 2][i / 2]; i += 1 }
    return samples
}

/// 這次要用的音樂：`--audio` 的音檔，或合成的示範音樂。
@MainActor
func makeAudio(seed: UInt32 = 7) -> DemoAudio {
    let audio = DemoAudio(seed: seed)
    audio.track = track
    if arguments.contains("--silence") { audio.program = .silence }
    return audio
}

/// start 秒之後第一個夠重的大鼓是第幾幀（沒有就回傳 start 那一幀）。
@MainActor
func kickFrame(after start: Double) -> Int {
    let audio = makeAudio()
    var frame = 0
    while audio.seconds < start + 8 {
        let kick = audio.next(dt: dt).features.kick
        if audio.seconds > start, kick > 0.7 { return frame }
        frame += 1
    }
    return Int(start / dt)
}

struct Capture {
    var verse: SceneImage?
    var chorus: SceneImage?
    var silent: SceneImage?
    var staticInSilence = false
    var restReported = false
}

func settings(_ theme: ThemeID, presentation: ScenePresentation = .compact, style: SculptureStyle? = nil, quality: RenderQuality = baseQuality,
              palette: PaletteID = palette) -> SceneSettings {
    SceneSettings(style: style ?? defaultStyle(theme), palette: palette, presentation: presentation, quality: quality,
                  aspect: Double(width) / Double(height), effects: effects)
}

/// 一組連續動作，每列 3 格。strides[i] 是第 i 格之前要前進幾幀（第一格是 1 就是下一幀）；origin 是標成 0 ms 的那一格；
/// before 在每格開始前呼叫，tune 可以改寫每一幀的音訊特徵。
@MainActor
func filmstrip(_ renderer: SceneRenderer, _ audio: DemoAudio, name: String, strides: [Int], origin: Int = 0,
               before: (Int) -> Void = { _ in }, tune: (inout SpectrumFrame) -> Void = { _ in }) {
    let light = arguments.contains("--light")
    var cells: [[CGImage?]] = [], captions: [[String]] = []
    var i = 0, elapsed = origin > 0 ? -strides[1...origin].reduce(0, +) : 0, shown = 0
    while i < strides.count {
        if i % 3 == 0 { cells.append([]); captions.append([]) }
        before(i)
        var k = 0, hits = ""
        var image: SceneImage?
        while k < strides[i] {
            var frame = audio.next(dt: dt)
            tune(&frame)
            if frame.features.drop > 0 { hits += String(format: "  D%.1f", frame.features.drop) }
            if frame.features.kick > 0 { hits += String(format: "  K%.1f", frame.features.kick) }
            if frame.features.snap > 0 { hits += String(format: "  S%.1f", frame.features.snap) }
            renderer.occasion = occasion(Double(shown) * dt)
            image = renderer.renderOffscreen(frame: frame, dt: dt, width: width, height: height)
            shown += 1
            k += 1
        }
        if i > 0 { elapsed += strides[i] }
        let cell = image?.composited(top: light ? lightTop : darkTop, bottom: light ? lightBottom : darkBottom)
        if arguments.contains("--cells"), let cell { save(cell, name.replacingOccurrences(of: ".png", with: String(format: "-%02d.png", i))) }
        cells[i / 3].append(cell)
        captions[i / 3].append(String(format: "%.0f ms", Double(elapsed) * dt * 1000) + hits + (light ? " 淺色" : ""))
        i += 1
    }
    if let image = sheet(cells, captions: captions, cellWidth: width / 2, cellHeight: height / 2) { save(image, name) }
    print("wrote \(name)")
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

var report: [String] = ["# PulseFloat themes — design exploration", ""]

for theme in themes {
    let style = defaultStyle(theme)
    var cells: [[CGImage?]] = []
    var captions: [[String]] = []
    if arguments.contains("--reference") { referenceSheet(theme) }
    if ["--strip", "--rest", "--drop", "--song"].contains(where: arguments.contains) {
        let start = kickFrame(after: option("--at").flatMap(Double.init) ?? (track.isEmpty ? 11.9 : Double(track.count / 2) / DemoAudio.sampleRate * 0.6))
        func warmed(until start: Int, tune: (inout SpectrumFrame) -> Void = { _ in }) -> (SceneRenderer, DemoAudio)? {
            guard let renderer = SceneRenderer() else { return nil }
            renderer.setTheme(theme, settings: settings(theme))
            renderer.setNowPlaying(nowPlaying)
            let audio = makeAudio()
            var frame = 0
            while frame < start {
                var next = audio.next(dt: dt)
                tune(&next)
                renderer.occasion = occasion(Double(frame - start) * dt)
                _ = renderer.renderOffscreen(frame: next, dt: dt, width: width, height: height)
                frame += 1
            }
            return (renderer, audio)
        }
        let suffix = arguments.contains("--light") ? "-light" : ""
        if arguments.contains("--strip"), let (renderer, audio) = warmed(until: start) {
            let stride = max(1, Int(((option("--step").flatMap(Double.init) ?? 50) * 0.06).rounded()))
            filmstrip(renderer, audio, name: "\(theme.rawValue)-strip\(suffix).png", strides: [1] + [Int](repeating: stride, count: 11))
        }
        if arguments.contains("--rest"), let (renderer, audio) = warmed(until: start) {
            // 第 2 格開始靜音，第 10 格音樂回來。
            filmstrip(renderer, audio, name: "\(theme.rawValue)-rest\(suffix).png", strides: [1, 3, 6, 9, 12, 18, 24, 36, 90, 6, 12, 30]) {
                if $0 == 1 { audio.program = .silence } else if $0 == 9 { audio.program = .music }
            }
        }
        if arguments.contains("--song"), let (renderer, audio) = warmed(until: start) {
            // 第 2 格換下一首歌。
            filmstrip(renderer, audio, name: "\(theme.rawValue)-song\(suffix).png", strides: [1, 1, 3, 3, 3, 3, 6, 6, 9, 12, 18, 24]) {
                if $0 == 1 { renderer.setNowPlaying(DemoArtwork.artwork(1)) }
            }
        }
        if arguments.contains("--drop") {
            var index = 0
            func tune(_ frame: inout SpectrumFrame) {
                let left = start - index
                frame.features.tension = left > 0 && left <= 180 ? Float(180 - left) / 180 : 0
                frame.features.drop = left == 0 ? 1 : 0
                if left == 0 { frame.features.kick = 1 }
                index += 1
            }
            if let (renderer, audio) = warmed(until: max(0, start - 60), tune: tune) {
                filmstrip(renderer, audio, name: "\(theme.rawValue)-drop\(suffix).png", strides: [1, 57, 3, 3, 3, 6, 9, 9, 12, 15, 15, 18, 18, 18, 18], origin: 2, tune: tune)
            }
        }
    }
    if arguments.contains("--styles") {
        // 雕塑類主題列出 8 種材質（4 欄），其他主題列出 10 種配色（5 欄）。
        let columns = theme.usesSculptureStyle ? 4 : 5
        let variants: [(String, SculptureStyle, PaletteID)] = theme.usesSculptureStyle
            ? SculptureStyle.allCases.map { ($0.rawValue, $0, palette) } : PaletteID.allCases.map { ($0.rawValue, style, $0) }
        var styleCells: [[CGImage?]] = [[], []]
        var styleCaptions: [[String]] = [[], []]
        for (index, variant) in variants.enumerated() {
            let shot = capture(theme, presentation: .compact, style: variant.1, quality: .medium, palette: variant.2)
            styleCells[index / columns].append(shot.chorus?.composited(top: darkTop, bottom: darkBottom))
            styleCaptions[index / columns].append(variant.0)
        }
        if let image = sheet(styleCells, captions: styleCaptions, cellWidth: width / 2, cellHeight: height / 2) {
            save(image, "\(theme.rawValue)-styles.png")
        }
        print("wrote \(theme.rawValue)-styles.png")
    }
    guard !arguments.contains("--no-sheet") else { continue }
    for presentation in theme.isScene ? [ScenePresentation.compact, .sculpture] : [.compact] {
        let shot = capture(theme, presentation: presentation, style: style)
        report.append("- \(theme.rawValue) \(presentation.rawValue) \(style.rawValue): silence static = \(shot.staticInSilence), isAtRest = \(shot.restReported)")
        for (bgName, top, bottom) in [("深色桌布", darkTop, darkBottom), ("淺色桌布", lightTop, lightBottom)] {
            let images = [shot.verse, shot.chorus, shot.silent].map { $0?.composited(top: top, bottom: bottom) }
            cells.append(images)
            let mode = presentation == .compact ? "精簡" : "雕塑"
            captions.append(["\(mode)·\(bgName)·主歌", "\(mode)·\(bgName)·副歌拍點", "\(mode)·\(bgName)·靜音"])
            let suffix = "\(theme.rawValue)-\(presentation.rawValue)-\(bgName == "深色桌布" ? "dark" : "light")"
            if let chorus = images[1] { save(chorus, "\(suffix)-chorus.png") }
            if let silent = images[2] { save(silent, "\(suffix)-silent.png") }
        }
    }
    if let image = sheet(cells, captions: captions, cellWidth: width / 2, cellHeight: height / 2) {
        save(image, "\(theme.rawValue)-sheet.png")
    }
    print("wrote \(theme.rawValue)-sheet.png")
}

if let pair = option("--transition")?.split(separator: ",").compactMap({ ThemeID(rawValue: String($0)) }), pair.count == 2,
   let renderer = SceneRenderer() {
    renderer.transitionsEnabled = true
    renderer.setTheme(pair[0], settings: settings(pair[0]))
    renderer.setNowPlaying(nowPlaying)
    let audio = makeAudio()
    while audio.seconds < 12.4 { _ = renderer.renderOffscreen(frame: audio.next(dt: dt), dt: dt, width: width, height: height) }
    renderer.setTheme(pair[1], settings: settings(pair[1]))
    filmstrip(renderer, audio, name: "transition-\(pair[0].rawValue)-\(pair[1].rawValue).png", strides: [1] + [Int](repeating: 6, count: 11))
}

if let seconds = option("--video").flatMap(Double.init) {
    for theme in themes {
        let url = outDir.appendingPathComponent("\(theme.rawValue).mp4")
        let ok = await exportVideo(to: url, themes: [theme], secondsEach: seconds)
        print(ok ? "wrote \(url.lastPathComponent)" : "video failed: \(theme.rawValue)")
    }
}
if let seconds = option("--reel").flatMap(Double.init) {
    let ok = await exportVideo(to: outDir.appendingPathComponent("reel.mp4"), themes: themes, secondsEach: seconds)
    print(ok ? "wrote reel.mp4" : "reel failed")
}

if let scenes = option("--showcase")?.split(separator: ",").map({ ShowcaseScene(String($0)) }) {
    let valid = scenes.compactMap { $0 }
    let ok = valid.count == scenes.count ? await exportShowcase(to: outDir.appendingPathComponent("showcase.mp4"), scenes: valid) : false
    print(ok ? "wrote showcase.mp4" : "showcase failed（格式：主題:秒數[:配色[:材質[:爆點秒數]]]，以逗號分隔）")
}

if arguments.contains("--perf") {
    report.append("")
    report.append("## Performance (\(width)×\(height) px, offscreen, median / p95 ms)")
    report.append("")
    report.append("| theme | quality | presentation | CPU update | CPU encode | CPU total | GPU | silent CPU |")
    report.append("|---|---|---|---|---|---|---|---|")
    var json: [[String: Any]] = []
    func stats(_ values: [Double]) -> (Double, Double) {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return (0, 0) }
        return (sorted[sorted.count / 2], sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))])
    }
    for theme in themes {
        for quality in RenderQuality.allCases {
            for presentation in theme.isScene ? [ScenePresentation.compact, .sculpture] : [.compact] {
                guard let renderer = SceneRenderer() else { continue }
                renderer.setTheme(theme, settings: settings(theme, presentation: presentation, quality: quality))
                renderer.setNowPlaying(nowPlaying)
                let audio = makeAudio(seed: 3)
                var warm = 0
                renderer.occasion = occasion(-1)
                _ = renderer.renderOffscreen(frame: audio.next(dt: dt), dt: dt, width: width, height: height)
                while warm < 180 { renderer.advance(frame: audio.next(dt: dt), dt: dt); warm += 1 }
                var update: [Double] = [], encode: [Double] = [], total: [Double] = [], gpu: [Double] = []
                let frames = quick ? 60 : 240, drops = arguments.contains("--perf-drop")
                var i = 0
                while i < frames {
                    var frame = audio.next(dt: dt)
                    if drops {
                        (frame.features.drop, frame.features.tension) = (i % 150 == 0 ? 1 : 0, 0)
                        if i % 150 == 0 { frame.features.kick = 1 }
                    }
                    renderer.occasion = occasion(Double(i) * dt)
                    if let image = renderer.renderOffscreen(frame: frame, dt: dt, width: width, height: height) {
                        update.append(image.timing.cpuUpdateMs)
                        encode.append(image.timing.cpuEncodeMs)
                        total.append(image.timing.cpuMs)
                        gpu.append(image.timing.gpuMs)
                    }
                    i += 1
                }
                audio.program = .silence
                var s = 0
                while s < 300 { renderer.advance(frame: audio.next(dt: dt), dt: dt); s += 1 }
                var silent: [Double] = []
                s = 0
                while s < 60 { renderer.advance(frame: audio.next(dt: dt), dt: dt); silent.append(renderer.timing.cpuUpdateMs); s += 1 }
                let (u50, u95) = stats(update), (e50, e95) = stats(encode), (t50, t95) = stats(total), (g50, g95) = stats(gpu), (s50, _) = stats(silent)
                func f(_ v: Double) -> String { String(format: "%.2f", v) }
                report.append("| \(theme.rawValue) | \(quality.rawValue) | \(presentation.rawValue) | \(f(u50)) / \(f(u95)) | \(f(e50)) / \(f(e95)) | \(f(t50)) / \(f(t95)) | \(f(g50)) / \(f(g95)) | \(f(s50)) |")
                json.append(["theme": theme.rawValue, "quality": quality.rawValue, "presentation": presentation.rawValue,
                             "cpuUpdateMedian": u50, "cpuUpdateP95": u95, "cpuEncodeMedian": e50, "cpuEncodeP95": e95,
                             "cpuTotalMedian": t50, "cpuTotalP95": t95, "gpuMedian": g50, "gpuP95": g95, "silentCpuMedian": s50])
                print("perf \(theme.rawValue) \(quality.rawValue) \(presentation.rawValue): cpu \(f(t50)) ms, gpu \(f(g50)) ms")
            }
        }
    }
    if let data = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]) {
        try? data.write(to: outDir.appendingPathComponent("perf.json"))
    }
}

if let error = GPUContext.shared?.lastError { report.append(""); report.append("GPU ERROR: \(error)") }
try? report.joined(separator: "\n").write(to: outDir.appendingPathComponent("report.md"), atomically: true, encoding: .utf8)
print(report.joined(separator: "\n"))
