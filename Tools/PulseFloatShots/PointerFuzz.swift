import Foundation
import PulseFloatCore
import PulseFloatScene
import simd

/// 亂碰：移動、按下、離開、拖動視窗、隱藏視窗、開關「減少動態效果」全部隨機（固定種子，每次都一樣），抓固定的手勢碰不到的順序。
/// 每一輪先碰靜止的畫面，放手後要和沒碰過的逐像素相同；再邊放音樂、爆點、改變尺寸與畫質邊碰，音樂停了要停得下來。
@MainActor
func pointerFuzz(_ theme: ThemeID, rounds: Int) {
    var problems: [String] = [], slowest = 0.0
    for number in 0..<rounds {
        guard let round = FuzzRound(theme, number: number) else { return print("沒有 Metal") }
        switch round.touchAtRest() {
        case .success(let seconds): slowest = max(slowest, seconds)
        case .failure(let problem): problems.append("第 \(number) 輪碰靜止的畫面，\(problem.text)")
        }
        if let problem = round.touchWithMusic() { problems.append("第 \(number) 輪邊放音樂邊碰，\(problem.text)") }
    }
    print("\(theme.rawValue) 亂碰 \(rounds) 輪：" + (problems.isEmpty ? String(format: "都停得下來，和沒碰過的靜止畫面逐像素相同，放手後最慢 %.2f 秒", slowest)
                                                    : "\(problems.count) 個問題\n  " + problems.joined(separator: "\n  ")))
}

private struct FuzzProblem: Error { let text: String }

@MainActor
private final class FuzzRound {
    private static let sizes = [(804, 310), (480, 186), (1040, 400), (360, 360), (300, 620)]
    private let theme: ThemeID, touched: SceneRenderer, plain: SceneRenderer
    private let audio: DemoAudio
    private var look: SceneSettings
    private var state: UInt64
    private var size: (width: Int, height: Int)
    private var place = SIMD2<Float>(repeating: 40)

    init?(_ theme: ThemeID, number: Int) {
        guard let touched = SceneRenderer(), let plain = SceneRenderer() else { return nil }
        (self.theme, self.touched, self.plain) = (theme, touched, plain)
        (audio, look, state) = (makeAudio(seed: UInt32(number + 1)), settings(theme), UInt64(number + 1) &* 0x9E37_79B9)
        size = Self.sizes[number % Self.sizes.count]
        look.quality = RenderQuality.allCases[number % RenderQuality.allCases.count]
        for renderer in [touched, plain] {
            renderer.setTheme(theme, settings: look)
            renderer.setNowPlaying(nowPlaying)
        }
    }

    /// 回傳放手後幾秒回到靜止；滑鼠停在那裡沒有離開時，從放手（2.5 秒）算起。
    func touchAtRest() -> Result<Double, FuzzProblem> {
        audio.program = .music
        for _ in 0..<(30 + pick(60)) { step() }
        audio.program = .silence
        guard settle(plain, seconds: 8) != nil else { return .failure(FuzzProblem(text: "沒碰的時候 8 秒後也還在動")) }
        for _ in 0..<(60 + pick(180)) { poke(); step(dt: anyInterval()) }
        let leaves = pick(3) > 0
        if leaves { touched.pointerExited() }
        guard let seconds = settle(touched, seconds: 8), settle(plain, seconds: 1) != nil else { return .failure(FuzzProblem(text: "放手 8 秒後還在動")) }
        guard let (a, b) = step() else { return .failure(FuzzProblem(text: "畫不出來")) }
        let differing = zip(a.pixels, b.pixels).lazy.filter { $0 != $1 }.count
        // SceneKit 重畫同一個場景偶爾差一兩階。
        guard differing <= (theme.isScene ? 40 : 0) else { return .failure(FuzzProblem(text: "靜止畫面和沒碰過的不同（\(differing) 個值）")) }
        return .success(seconds - (leaves ? 0 : 2.5))
    }

    func touchWithMusic() -> FuzzProblem? {
        audio.program = .music
        for i in 0..<240 {
            if i % 80 == 50 {
                size = Self.sizes[pick(Self.sizes.count)]
                (look.quality, look.mirror) = (RenderQuality.allCases[pick(RenderQuality.allCases.count)], pick(2) == 0)
                for renderer in [touched, plain] { renderer.setTheme(theme, settings: look) }
            }
            poke()
            step(dt: anyInterval()) { features in
                features.tension = i < 120 ? Float(i) / 120 : 0
                features.drop = i == 120 ? 1 : 0
            }
        }
        touched.pointerExited()
        audio.program = .silence
        if settle(touched, seconds: 12) == nil { return FuzzProblem(text: "音樂停止 12 秒後還在動") }
        return GPUContext.shared?.lastError.map { FuzzProblem(text: $0) }
    }

    @discardableResult
    private func step(dt: Double = 1 / 60, tune: (inout AudioFeatures) -> Void = { _ in }) -> (SceneImage, SceneImage)? {
        var frame = audio.next(dt: 1 / 60)
        tune(&frame.features)
        guard let a = touched.renderOffscreen(frame: frame, dt: dt, width: size.width, height: size.height),
              let b = plain.renderOffscreen(frame: frame, dt: dt, width: size.width, height: size.height) else { return nil }
        return (a, b)
    }

    private func settle(_ renderer: SceneRenderer, seconds: Double) -> Double? {
        var elapsed = 0.0
        while elapsed < seconds {
            step()
            elapsed += 1 / 60
            if renderer.isAtRest { return elapsed }
        }
        return nil
    }

    /// 這一幀之前來的 0...3 個事件。
    private func poke() {
        let points = SIMD2(Float(size.width), Float(size.height)) / touched.contentScale
        for _ in 0..<pick(4) {
            place += SIMD2(spread(), spread()) * (pick(5) == 0 ? 300 : 30)
            switch pick(48) {
            case 0...3: touched.pointerPressed(at: place)
            case 4...7: touched.pointerExited(); place = SIMD2(spread() + 1, spread() + 1) / 2 * points
            case 8...11: touched.windowMoved(by: SIMD2(spread(), spread()) * 150)
            case 12: touched.pointerMoved(to: SIMD2(.nan, .infinity))
            case 13: touched.resetPointer()
            case 14: for renderer in [touched, plain] { renderer.prefersReducedMotion.toggle() }
            default: touched.pointerMoved(to: place)
            }
        }
    }

    private func anyInterval() -> Double { [1.0 / 60, 1.0 / 60, 1.0 / 60, 0.05, 0.004, 0][pick(6)] }
    private func spread() -> Float { Float(pick(2001)) / 1000 - 1 }

    private func pick(_ count: Int) -> Int {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((state >> 33) % UInt64(count))
    }
}
