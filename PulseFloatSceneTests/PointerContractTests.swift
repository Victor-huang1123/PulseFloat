import PulseFloatCore
import PulseFloatScene
import simd
import XCTest

/// 碰得到的動畫的共同契約：第一幀就有反應，放開 3 秒內回到逐像素相同的靜止畫面。新的反應寫好之後把主題從 `waiting` 拿掉。
@MainActor
final class PointerContractTests: XCTestCase {
    /// 還沒有滑鼠反應的主題；寫好之後從這裡拿掉。
    private static let waiting: Set<ThemeID> = [
        .radial, .neon, .scope, .prism, .tunnel, .orbit, .constellation, .rocket, .snow, .jellyfish, .ink, .phoenix, .blossom, .ukiyo, .fluid,
        .liquid, .ferro, .cymatics, .fountain, .rose, .cover, .chip, .board, .mobius, .outrun, .concert, .watch, .train, .whale, .coaster, .roll
    ]
    /// 環境變數 `PULSEFLOAT_THEMES`：`koi,ink` 只檢查這幾個主題，`2/4` 是四份裡的第二份（`scripts/test.sh` 用它分頭跑）。
    private static let choice = ProcessInfo.processInfo.environment["PULSEFLOAT_THEMES"] ?? ""
    private static let named = choice.split(separator: ",").compactMap { ThemeID(rawValue: String($0)) }
    private static let checked: [ThemeID] = {
        let share = choice.split(separator: "/").compactMap { Int($0) }
        guard share.count == 2, share[1] > 0 else { return named.isEmpty ? ThemeID.selectable : named }
        return ThemeID.selectable.enumerated().filter { $0.offset % share[1] == share[0] - 1 }.map(\.element)
    }()
    /// 按下與劃過都要看得到反應的主題。
    private static let reactive = checked.filter { !waiting.contains($0) }
    private let width = 268, height = 104, dt = 1.0 / 60

    override func tearDown() async throws {
        let error = GPUContext.shared?.lastError
        XCTAssertNil(error, "shader 或 pipeline 建立失敗")
    }

    private func makeRenderer(_ theme: ThemeID, calm: Bool = false) throws -> SceneRenderer {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.contentScale = 1
        renderer.prefersReducedMotion = calm
        renderer.setTheme(theme, settings: SceneSettings())
        return renderer
    }

    @discardableResult
    private func draw(_ renderer: SceneRenderer, _ frame: SpectrumFrame) throws -> SceneImage {
        try XCTUnwrap(renderer.renderOffscreen(frame: frame, dt: dt, width: width, height: height))
    }

    /// 演完幾個同時進行的手勢，每一幀交給 `each`。
    private func play(_ gestures: [PointerGesture], on renderer: SceneRenderer, _ audio: DemoAudio, each: (Double, SceneImage) -> Void = { _, _ in }) throws {
        let start = gestures.contains(.press) ? -0.35 : 0, end = gestures.map(\.end).max() ?? 0
        var hands = gestures.map { PointerPlayer($0, startingAt: start) }, time = start
        while time < end + dt {
            for i in hands.indices { hands[i].advance(dt: dt, size: SIMD2(Float(width), Float(height)), on: renderer) }
            each(time, try draw(renderer, audio.next(dt: dt)))
            time += dt
        }
    }

    /// 靜止之後的最後一個畫面；一直用同一個音訊來源，停下來的音訊時鐘才會一樣。
    private func settle(_ renderer: SceneRenderer, _ audio: DemoAudio, seconds: Double) throws -> SceneImage {
        var left = Int(seconds / dt)
        while left > 0, !renderer.isAtRest { try draw(renderer, audio.next(dt: dt)); left -= 1 }
        return try draw(renderer, audio.next(dt: dt))
    }

    /// 同一張畫面。GPU 平行運算偶爾會讓十個左右的數值差 1/255，看不出來，不算不同；更多或更大就是真的不一樣。
    private func isSame(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a != b else { return true }
        guard a.count == b.count else { return false }
        let steps = zip(a, b).map { abs(Int($0) - Int($1)) }.filter { $0 > 0 }
        return steps.count <= 64 && steps.allSatisfy { $0 == 1 }
    }

    func testEveryThemeReturnsToTheSamePictureAfterATouch() throws {
        for theme in Self.checked {
            let renderer = try makeRenderer(theme), audio = DemoAudio(seed: 9)
            try play([.sweep], on: renderer, audio)
            audio.program = .silence
            let rest = try settle(renderer, audio, seconds: 5)
            guard renderer.isAtRest else { XCTFail("\(theme) 靜音 5 秒後應該靜止"); continue }
            try play([.sweep], on: renderer, audio)
            try play([.press, .shake], on: renderer, audio)
            let after = try settle(renderer, audio, seconds: 3)
            XCTAssertTrue(renderer.isAtRest, "\(theme) 滑鼠離開 3 秒後還在動")
            XCTAssertTrue(isSame(rest.pixels, after.pixels), "\(theme) 碰過之後回不到原本的靜止畫面")
        }
    }

    func testReactionsStartOnTheFirstFrameAndLeaveNoTrace() throws {
        for theme in Self.reactive { for calm in [false, true] {
            let touched = try makeRenderer(theme, calm: calm), plain = try makeRenderer(theme, calm: calm), audio = DemoAudio(seed: 9)
            for i in 0..<360 {
                if i == 90 { audio.program = .silence }
                let frame = audio.next(dt: dt)
                let (a, b) = (try draw(touched, frame), try draw(plain, frame))
                if i % 60 == 0 { XCTAssertTrue(isSame(a.pixels, b.pixels), "\(theme)\(calm ? "（減少動態）" : "") 沒有碰過的兩份在第 \(i) 幀不一樣") }
            }
            XCTAssertTrue(touched.isAtRest && plain.isAtRest, "\(theme)")
            let rest = try draw(plain, audio.next(dt: dt))
            for gesture in [PointerGesture.sweep, .press] {
                var first: Double?
                try play([gesture], on: touched, audio) { time, image in
                    XCTAssertFalse(touched.isAtRest, "\(theme) \(gesture)")
                    if first == nil, !isSame(image.pixels, rest.pixels) { first = time }
                }
                XCTAssertLessThan(first ?? .infinity, (gesture == .press ? -0.35 : 0) + dt * 1.5, "\(theme) \(gesture) 第一幀就要看得到")
                let after = try settle(touched, audio, seconds: 3)
                XCTAssertTrue(touched.isAtRest, "\(theme) \(gesture) 滑鼠離開 3 秒後還在動")
                XCTAssertTrue(isSame(after.pixels, rest.pixels), "\(theme) \(gesture) calm=\(calm) 回不到原本的靜止畫面")
            }
            // 反應到一半才切換「減少動態效果」：已經在動的東西一樣要收完。
            try play([.press, .shake], on: touched, audio)
            touched.prefersReducedMotion.toggle()
            let after = try settle(touched, audio, seconds: 3)
            XCTAssertTrue(touched.isAtRest && isSame(after.pixels, rest.pixels), "\(theme) 反應到一半切換「減少動態效果」就回不到靜止畫面")
        } }
    }

    func testStrangeInputNeverBreaksAReaction() throws {
        let sizes = [(8, 4), (960, 368), (268, 104), (90, 260)], odd: [Float] = [.nan, .infinity, -1e38, -5, 3, 60, 1e38]
        for theme in Self.reactive {
            let renderer = try makeRenderer(theme)
            for i in 0..<32 {
                let (width, height) = sizes[i / 4 % sizes.count], point = SIMD2(odd[i % 7], odd[(i * 3 + 2) % 7])
                renderer.pointerMoved(to: point)
                renderer.windowMoved(by: point)
                for press in 0..<(i % 12 == 0 ? 100 : 0) { renderer.pointerPressed(at: SIMD2(Float(press % width), 2)) }
                if i % 9 == 8 { renderer.pointerExited() }
                if i % 16 == 15 { renderer.prefersReducedMotion.toggle() }
                let frame = SpectrumFrame.silent(bandCount: [0, 128, 1, 64][i / 8])
                XCTAssertNotNil(renderer.renderOffscreen(frame: frame, dt: [0, 0.05, .nan, 1.0 / 60][i % 4], width: width, height: height))
            }
            renderer.pointerExited()
            for _ in 0..<240 where !renderer.isAtRest { renderer.advance(frame: .silent(bandCount: 64), dt: dt) }
            XCTAssertTrue(renderer.isAtRest, "\(theme) 停不下來")
            let after = try draw(renderer, .silent(bandCount: 64)), plain = try makeRenderer(theme)
            for _ in 0..<240 { plain.advance(frame: .silent(bandCount: 64), dt: dt) }
            XCTAssertGreaterThan(after.visibleRatio, 0.5 * (try draw(plain, .silent(bandCount: 64))).visibleRatio, "\(theme) 畫面壞掉了")
        }
    }

    func testChangingThemesAndHidingForgetThePointer() throws {
        let renderer = try makeRenderer(.bars), frame = SpectrumFrame.silent(bandCount: 64)
        for _ in 0..<300 { renderer.advance(frame: frame, dt: dt) }
        XCTAssertTrue(renderer.isAtRest)
        renderer.pointerMoved(to: SIMD2(100, 50))
        XCTAssertFalse(renderer.isAtRest, "有事件等著處理就不能略過這一幀")
        renderer.advance(frame: frame, dt: dt)
        XCTAssertGreaterThan(renderer.pointer.presence, 0)
        renderer.resetPointer()
        XCTAssertFalse(renderer.isAtRest, "主題還沒有看到中性狀態")
        renderer.advance(frame: frame, dt: dt)
        XCTAssertTrue(renderer.pointer.isIdle)
        renderer.pointerPressed(at: SIMD2(100, 50))
        renderer.advance(frame: frame, dt: dt)
        renderer.setTheme(.led, settings: SceneSettings())
        XCTAssertTrue(renderer.pointer.isIdle && renderer.pointer.pressCount == 0)
    }
}
