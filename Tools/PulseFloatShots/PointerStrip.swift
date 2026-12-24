import CoreGraphics
import Foundation
import PulseFloatCore
import PulseFloatScene

/// 一個手勢的 15 格：碰到之前 0.1 秒到之後約 2.4 秒（`hold` 看到放手為止）。最後印出靜音時多久回到靜止。
@MainActor
func pointerStrip(_ theme: ThemeID, _ gesture: PointerGesture) {
    let light = arguments.contains("--light"), suffix = light ? "-light" : ""
    let name = "\(theme.rawValue)-pointer-\(gesture.rawValue)\(suffix).png"
    let moments: [Double] = switch gesture {
    case .hold: [-0.1, 0, 0.1, 0.2, 0.35, 0.6, 1, 1.8, 2.6, 2.8, 2.95, 3.1, 3.3, 3.6, 4.2]
    case .circle: [-0.1, 0, 0.1, 0.25, 0.45, 0.65, 0.85, 1.05, 1.3, 1.55, 1.8, 2.05, 2.3, 2.7, 3.3]
    case .demo: (0..<15).map { Double($0) * 0.6 }
    default: [-0.1, 0, 0.05, 0.1, 0.2, 0.3, 0.45, 0.6, 0.75, 0.9, 1.1, 1.35, 1.65, 2, 2.4]
    }
    let start = kickFrame(after: stripStart)
    guard let (renderer, audio) = warmed(theme, until: start) else { return }
    let points = SIMD2(Float(width), Float(height)) / renderer.contentScale
    // 按下之前要先走過來，不能憑空出現在第一格。
    var hand = PointerPlayer(gesture, startingAt: gesture == .press ? -0.35 : moments.first ?? 0)
    var cells: [[CGImage?]] = [], captions: [[String]] = []
    for (i, moment) in moments.enumerated() {
        if i % 3 == 0 { cells.append([]); captions.append([]) }
        var hits = "", image: SceneImage?
        while hand.time < moment + dt / 2 {
            let frame = audio.next(dt: dt)
            if frame.features.kick > 0 { hits += String(format: "  K%.1f", frame.features.kick) }
            hand.advance(dt: dt, size: points, on: renderer)
            renderer.occasion = occasion(hand.time)
            image = renderer.renderOffscreen(frame: frame, dt: dt, width: width, height: height)
        }
        var cell = image?.composited(top: light ? lightTop : darkTop, bottom: light ? lightBottom : darkBottom)
        if arguments.contains("--cursor"), let plain = cell { cell = withCursor(plain, hand) }
        if arguments.contains("--cells"), let cell { save(cell, name.replacingOccurrences(of: ".png", with: String(format: "-%02d.png", i))) }
        cells[i / 3].append(cell)
        captions[i / 3].append(String(format: "%.0f ms", moment * 1000) + (renderer.pointer.isIdle ? "" : "  ●") + hits + (light ? " 淺色" : ""))
    }
    if let image = sheet(cells, captions: captions, cellWidth: width / 2, cellHeight: height / 2) { save(image, name) }
    print("wrote \(name)")
    if gesture != .demo { print("\(theme.rawValue) \(gesture.rawValue)：" + restReport(theme, gesture)) }
}

/// 音樂停了、畫面靜止之後演一次手勢，和沒有滑鼠的同一個主題比：多久回到靜止，是不是逐像素相同。
@MainActor
private func restReport(_ theme: ThemeID, _ gesture: PointerGesture) -> String {
    guard let touched = SceneRenderer(), let plain = SceneRenderer() else { return "沒有 Metal" }
    let audio = makeAudio(), points = SIMD2(Float(width), Float(height)) / touched.contentScale
    for renderer in [touched, plain] {
        renderer.prefersReducedMotion = arguments.contains("--calm")
        renderer.setTheme(theme, settings: settings(theme))
        renderer.setNowPlaying(nowPlaying)
        renderer.occasion = occasion(-1)
    }
    func step() -> (SceneImage?, SceneImage?) {
        let frame = audio.next(dt: dt)
        return (touched.renderOffscreen(frame: frame, dt: dt, width: width, height: height),
                plain.renderOffscreen(frame: frame, dt: dt, width: width, height: height))
    }
    while audio.seconds < 1.5 { _ = step() }
    audio.program = .silence
    var waited = 0
    while waited < 60 || (!plain.isAtRest && waited < 480) { _ = step(); waited += 1 }
    guard plain.isAtRest else { return "沒有滑鼠時 8 秒內也不會靜止" }
    // 一直沒有動作的時候也要有反應：記下手勢進行中有多少幀和沒碰過的不同。
    // 平復前的最後一幀還差很多的話，回到靜止時就會看到畫面跳一下。
    var hand = PointerPlayer(gesture), changed = 0, pop = 0, pictures = step()
    while hand.time < gesture.end + 6 {
        hand.advance(dt: dt, size: points, on: touched)
        pictures = step()
        let gap = largestDifference(pictures.0?.pixels ?? [], pictures.1?.pixels ?? [])
        if gap > 0 { (changed, pop) = (changed + 1, gap) }
        if hand.time > gesture.end, touched.isAtRest { break }
    }
    guard touched.isAtRest else { return "滑鼠離開 6 秒後還沒有靜止" }
    let same = pictures.0?.pixels == pictures.1?.pixels
    return String(format: "最後一個動作後 %.2f 秒回到靜止，", hand.time - gesture.end) + (same ? "和沒碰過的畫面逐像素相同" : "但畫面和沒碰過的不同")
        + (changed == 0 ? "（靜音時沒有反應）" : "，平復前一幀最多差 \(pop)/255")
}

/// 碰著的時候每幀多花多少：碰著的和沒碰的輪流畫，逐幀相減再取中位數，不受 GPU 時脈忽高忽低影響。
@MainActor
func pointerCost(_ theme: ThemeID, _ gesture: PointerGesture, quality: RenderQuality) {
    guard let touched = SceneRenderer(), let plain = SceneRenderer() else { return }
    let audio = makeAudio(seed: 3), points = SIMD2(Float(width), Float(height)) / touched.contentScale
    for renderer in [touched, plain] {
        renderer.setTheme(theme, settings: settings(theme, quality: quality))
        renderer.setNowPlaying(nowPlaying)
    }
    var hand = PointerPlayer(gesture), gpu: [(Double, Double)] = [], cpu: [(Double, Double)] = []
    for i in 0..<480 {
        let frame = audio.next(dt: dt)
        if hand.time > gesture.end + 0.3 { hand = PointerPlayer(gesture) }
        hand.advance(dt: dt, size: points, on: touched)
        func draw(_ renderer: SceneRenderer) -> (gpu: Double, cpu: Double) {
            let timing = renderer.renderOffscreen(frame: frame, dt: dt, width: width, height: height)?.timing
            return (timing?.gpuMs ?? 0, timing?.cpuMs ?? 0)
        }
        let first = draw(i % 2 == 0 ? touched : plain), second = draw(i % 2 == 0 ? plain : touched)
        let (a, b) = i % 2 == 0 ? (first, second) : (second, first)
        if i >= 120 { gpu.append((a.gpu, b.gpu)); cpu.append((a.cpu, b.cpu)) }
    }
    func middle(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
    func line(_ pairs: [(Double, Double)]) -> String {
        let plain = middle(pairs.map(\.1)), more = middle(pairs.map { $0.0 - $0.1 })
        return String(format: "%.2f ms，每幀多 %.2f（%.0f%%）", plain, more, more / max(0.001, plain) * 100)
    }
    print("\(theme.rawValue) \(quality.rawValue) \(width)×\(height) 觸碰的成本：GPU 沒碰時 \(line(gpu))；CPU 沒碰時 \(line(cpu))")
}

/// 兩張圖每個通道最多差多少。
private func largestDifference(_ a: [UInt8], _ b: [UInt8]) -> Int {
    guard a != b, a.count == b.count else { return a == b ? 0 : 255 }
    var i = 0, most: UInt8 = 0
    a.withUnsafeBufferPointer { a in
        b.withUnsafeBufferPointer { b in
            while i < a.count {
                most = max(most, a[i] > b[i] ? a[i] - b[i] : b[i] - a[i])
                i += 1
            }
        }
    }
    return Int(most)
}

/// 疊上游標；影格的像素密度固定是 2。
@MainActor
func withCursor(_ image: CGImage, _ hand: PointerPlayer) -> CGImage? {
    guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return image }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    hand.draw(in: ctx, canvasHeight: image.height, scale: 2)
    return ctx.makeImage()
}
