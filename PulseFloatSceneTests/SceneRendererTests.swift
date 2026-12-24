import PulseFloatCore
import PulseFloatScene
import QuartzCore
import XCTest

/// 所有 GPU 主題的共同契約：畫得出東西、靜音時逐像素靜止並回報 isAtRest、
/// 所有風格／畫質／呈現方式都能套用、CPU 每幀工作量有上限。
@MainActor
final class SceneRendererTests: XCTestCase {
    private static let sceneThemes: [ThemeID] = [.blackHole, .particleSphere, .terrain]
    private static let metalThemes: [ThemeID] = ThemeID.selectable.filter { !$0.isScene }
    private static let themes = sceneThemes + metalThemes

    /// 只有立體主題區分精簡／雕塑。
    private func presentations(_ theme: ThemeID) -> [ScenePresentation] { theme.isScene ? ScenePresentation.allCases : [.compact] }

    override func tearDown() async throws {
        let error = GPUContext.shared?.lastError
        XCTAssertNil(error, "shader 或 pipeline 建立失敗")
    }
    private let width = 520, height = 200
    private let dt = 1.0 / 60

    private func makeRenderer(_ theme: ThemeID, _ settings: SceneSettings = SceneSettings()) throws -> SceneRenderer {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.setTheme(theme, settings: settings)
        XCTAssertTrue(renderer.hasTheme, "\(theme) 應該是 GPU 主題")
        return renderer
    }

    private func play(_ renderer: SceneRenderer, _ audio: DemoAudio, seconds: Double, program: DemoAudio.Program) {
        audio.program = program
        let end = audio.seconds + seconds
        while audio.seconds < end { renderer.advance(frame: audio.next(dt: dt), dt: dt) }
    }

    func testCoreGraphicsOnlyThemeHasNoGPUTheme() throws {
        let renderer = try XCTUnwrap(SceneRenderer())
        renderer.setTheme(.analysis, settings: SceneSettings())
        XCTAssertFalse(renderer.hasTheme)
        XCTAssertNil(renderer.renderOffscreen(frame: .silent(bandCount: 64), dt: dt, width: 10, height: 10))
        XCTAssertTrue(ThemeID.blackHole.isScene && ThemeID.particleSphere.isScene && ThemeID.terrain.isScene)
        XCTAssertFalse(ThemeID.mobius.isScene)
    }

    func testEveryThemeDrawsInBothPresentationsWithMusic() throws {
        for theme in Self.themes {
            for presentation in presentations(theme) {
                let renderer = try makeRenderer(theme, SceneSettings(presentation: presentation))
                let audio = DemoAudio(seed: 5)
                play(renderer, audio, seconds: 2, program: .music)
                let image = try XCTUnwrap(renderer.renderOffscreen(frame: audio.next(dt: dt), dt: dt, width: width, height: height))
                XCTAssertGreaterThan(image.visibleRatio, 0.02, "\(theme) \(presentation)")
                XCTAssertGreaterThan(image.timing.gpuMs, 0)
            }
        }
    }

    func testLiveLayerPathRendersWithMusicAndSkipsAtRest() throws {
        for theme in Self.themes {
            let renderer = try makeRenderer(theme)
            let layer = CAMetalLayer()
            layer.device = renderer.device
            layer.pixelFormat = .bgra8Unorm
            layer.drawableSize = CGSize(width: width, height: height)
            let audio = DemoAudio(seed: 3)
            play(renderer, audio, seconds: 1, program: .music)
            XCTAssertTrue(renderer.render(frame: audio.next(dt: dt), dt: dt, into: layer), "\(theme) 有聲音時要畫")
            play(renderer, audio, seconds: 4, program: .silence)
            XCTAssertTrue(renderer.render(frame: audio.next(dt: dt), dt: dt, into: layer), "\(theme) 進入靜止後還要畫最後一次")
            XCTAssertFalse(renderer.render(frame: audio.next(dt: dt), dt: dt, into: layer), "\(theme) 靜止時不應該重繪")
            XCTAssertGreaterThan(renderer.timing.skippedFrames, 0)
            renderer.invalidate()
            XCTAssertTrue(renderer.render(frame: audio.next(dt: dt), dt: dt, into: layer), "\(theme) invalidate 後要重繪一次")
        }
    }

    func testMusicChangesTheImageOverTime() throws {
        for theme in Self.themes {
            let renderer = try makeRenderer(theme)
            let audio = DemoAudio(seed: 8)
            play(renderer, audio, seconds: 1, program: .music)
            let a = try XCTUnwrap(renderer.renderOffscreen(frame: audio.next(dt: dt), dt: dt, width: width, height: height))
            play(renderer, audio, seconds: 0.37, program: .music)
            let b = try XCTUnwrap(renderer.renderOffscreen(frame: audio.next(dt: dt), dt: dt, width: width, height: height))
            XCTAssertFalse(a.pixels == b.pixels, "\(theme) 播放音樂時畫面應該隨聲音改變")
        }
    }

    func testSilenceAfterMusicIsPixelStaticAndReportsRest() throws {
        for theme in Self.themes {
            for presentation in presentations(theme) {
                let renderer = try makeRenderer(theme, SceneSettings(presentation: presentation))
                let audio = DemoAudio(seed: 9)
                play(renderer, audio, seconds: 3, program: .music)
                XCTAssertFalse(renderer.isAtRest, "\(theme) 播放中不應該回報靜止")
                play(renderer, audio, seconds: 4, program: .silence)
                XCTAssertTrue(renderer.isAtRest, "\(theme) \(presentation) 靜音 4 秒後應該靜止")
                let a = try XCTUnwrap(renderer.renderOffscreen(frame: audio.next(dt: dt), dt: dt, width: width, height: height))
                play(renderer, audio, seconds: 0.5, program: .silence)
                let b = try XCTUnwrap(renderer.renderOffscreen(frame: audio.next(dt: dt), dt: dt, width: width, height: height))
                XCTAssertTrue(isSamePicture(a.pixels, b.pixels), "\(theme) \(presentation) 靜音時畫面仍在變")
                XCTAssertGreaterThan(a.visibleRatio, 0.005, "\(theme) 靜音時保留靜止的畫面，不是全空")
            }
        }
    }

    func testIdleTicksNeverWakeARestingTheme() throws {
        // 靜止時 FrameClock 降到 10 fps，dt 夾在 0.05；有一次不靜止，更新率就會跳回全速。
        // 音樂也用 20 fps 播一次：彈簧在大步長下不能發散。
        for theme in Self.themes { for step in [dt, 0.05] {
            let renderer = try makeRenderer(theme)
            let audio = DemoAudio(seed: 9), silence = SpectrumFrame.silent(bandCount: 64)
            audio.program = .music
            while audio.seconds < 2 { renderer.advance(frame: audio.next(dt: step), dt: step) }
            for _ in 0..<80 { renderer.advance(frame: silence, dt: 0.05) }
            var awake = 0
            for _ in 0..<100 {
                renderer.advance(frame: silence, dt: 0.05)
                if !renderer.isAtRest { awake += 1 }
            }
            XCTAssertEqual(awake, 0, "\(theme) 以 \(step) 秒一幀播放後，靜止了又動起來")
        } }
    }

    func testResizingInSilenceEndsOnTheSamePictureAsOpeningAtThatSize() throws {
        // 黑膠唱機的底圖與沙畫的沙粒都依視窗比例預先算好，拖動縮放時沿用舊的，停下來要跟上。
        // 沙畫用窄視窗：寬視窗的板子比例已經到上限，縮放不會改變它。
        let drags: [(ThemeID, [(Int, Int)])] = [
            (.vinyl, [(520, 200), (530, 204), (545, 210), (560, 214)]),
            (.cymatics, [(300, 200), (302, 200), (304, 200), (306, 200), (308, 200), (310, 200)]),
        ]
        for (theme, sizes) in drags {
            let resized = try makeRenderer(theme), fresh = try makeRenderer(theme)
            let audio = DemoAudio(seed: 4), silence = SpectrumFrame.silent(bandCount: 64)
            var i = 0
            while i < 360 {
                audio.program = i < 120 ? .music : .silence
                let frame = audio.next(dt: dt)
                resized.advance(frame: frame, dt: dt)
                fresh.advance(frame: frame, dt: dt)
                i += 1
            }
            for (w, h) in sizes { _ = resized.renderOffscreen(frame: silence, dt: dt, width: w, height: h) }
            let end = try XCTUnwrap(sizes.last)
            i = 0
            while i < 8 { _ = resized.renderOffscreen(frame: silence, dt: dt, width: end.0, height: end.1); i += 1 }
            XCTAssertTrue(resized.isAtRest, "\(theme) 縮放結束後應該回到靜止")
            let a = try XCTUnwrap(resized.renderOffscreen(frame: silence, dt: dt, width: end.0, height: end.1))
            let b = try XCTUnwrap(fresh.renderOffscreen(frame: silence, dt: dt, width: end.0, height: end.1))
            XCTAssertTrue(isSamePicture(a.pixels, b.pixels), "\(theme) 縮放後的畫面和直接用這個尺寸打開不同")
        }
    }

    func testEveryStyleQualityAndPaletteApplies() throws {
        for theme in Self.themes {
            let renderer = try makeRenderer(theme)
            let audio = DemoAudio(seed: 2)
            play(renderer, audio, seconds: 1, program: .music)
            for quality in RenderQuality.allCases {
                for style in SculptureStyle.allCases {
                    renderer.apply(SceneSettings(style: style, palette: .neotokyo, presentation: .sculpture, quality: quality))
                    let image = try XCTUnwrap(renderer.renderOffscreen(frame: audio.next(dt: dt), dt: dt, width: 260, height: 100))
                    XCTAssertGreaterThan(image.visibleRatio, 0.01, "\(theme) \(quality) \(style)")
                }
            }
        }
    }

    func testMalformedFramesAndDegenerateSizesAreSafe() throws {
        let frames = [
            SpectrumFrame(values: [], peaks: [], bass: 0),
            SpectrumFrame(values: [1], peaks: [1], bass: 1),
            SpectrumFrame(values: [Float](repeating: .nan, count: 64), peaks: [Float](repeating: .infinity, count: 64), bass: .nan),
        ]
        for theme in Self.themes {
            let renderer = try makeRenderer(theme)
            for frame in frames {
                for step in [0, dt, 5, -1, .nan] {
                    renderer.advance(frame: frame, dt: step)
                }
                XCTAssertNil(renderer.renderOffscreen(frame: frame, dt: dt, width: 0, height: 10))
                XCTAssertNotNil(renderer.renderOffscreen(frame: frame, dt: dt, width: 8, height: 4))
            }
        }
    }

    func testUserCameraChangesTheImageEvenWhenSilent() throws {
        for theme in Self.sceneThemes {
            let renderer = try makeRenderer(theme, SceneSettings(presentation: .sculpture))
            let audio = DemoAudio(seed: 6)
            play(renderer, audio, seconds: 1, program: .music)
            play(renderer, audio, seconds: 4, program: .silence)
            let before = try XCTUnwrap(renderer.renderOffscreen(frame: audio.next(dt: dt), dt: dt, width: width, height: height))
            renderer.setUserCamera(yaw: 40, pitch: 10, zoom: 1.2)
            let after = try XCTUnwrap(renderer.renderOffscreen(frame: audio.next(dt: dt), dt: dt, width: width, height: height))
            XCTAssertFalse(before.pixels == after.pixels, "\(theme) 使用者鏡頭操作應該改變畫面")
            XCTAssertTrue(renderer.isAtRest, "鏡頭操作不會讓主題離開靜止狀態")
        }
    }

    /// 平穩的音樂裡只打一下（爆點之前先累積張力），after 幀之後的畫面。
    private func hit(_ theme: ThemeID, force: Double, kick: Float = 0, drop: Float = 0, after: Int) throws -> SceneImage {
        let renderer = try makeRenderer(theme, SceneSettings(palette: .glacier, force: force)), at = 24
        var i = 0
        while true {
            let frame = Self.steady(i, kick: i == at ? kick : 0, drop: i == at ? drop : 0, tension: drop > 0 && i < at ? Float(i) / Float(at) : 0)
            if i == at + after { return try XCTUnwrap(renderer.renderOffscreen(frame: frame, dt: dt, width: 402, height: 156)) }
            renderer.advance(frame: frame, dt: dt)
            i += 1
        }
    }

    private static func steady(_ index: Int, kick: Float = 0, drop: Float = 0, tension: Float = 0) -> SpectrumFrame {
        var features = AudioFeatures()
        (features.activity, features.energy, features.time) = (1, 0.5, Double(index) / 60)
        (features.kick, features.drop, features.tension) = (kick, drop, tension)
        let values = [Float](repeating: 0.4, count: 48)
        return SpectrumFrame(values: values, peaks: values, bass: 0.3, features: features)
    }

    private func distance(_ a: SceneImage, _ b: SceneImage) -> Int { zip(a.pixels, b.pixels).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) } }

    func testForceScalesBeatsAndDropsForEveryThemeAndZeroSwitchesThemOff() throws {
        for theme in Self.themes {
            let still = try hit(theme, force: 0, after: 6)
            XCTAssertTrue(isSamePicture(try hit(theme, force: 0, kick: 0.7, drop: 0.8, after: 6).pixels, still.pixels), "\(theme) 關掉力度後仍跟著鼓點跳")
            // 低於一半：沒有大場面，和同樣重的一下大鼓一模一樣。
            let light = try hit(theme, force: 0.4, drop: 0.8, after: 45)
            XCTAssertTrue(isSamePicture(light.pixels, try hit(theme, force: 0.4, kick: 0.8, after: 45).pixels), "\(theme) 力度 40% 還在演爆點")
            XCTAssertGreaterThan(distance(try hit(theme, force: 1, drop: 0.8, after: 45), light), 0, "\(theme) 力度 100% 沒有演爆點")
        }
        for theme in [ThemeID.bars, .train, .radial] {
            func reaction(_ force: Double) throws -> Int { distance(try hit(theme, force: force, kick: 0.7, after: 6), try hit(theme, force: force, after: 6)) }
            let soft = try reaction(0.4), normal = try reaction(1)
            XCTAssertTrue(soft > 0 && soft < normal, "\(theme) \(soft) \(normal)")
        }
    }

    func testBelowFullForceTheDropFadesInAndStillComesToRest() throws {
        // 第一格就整個換掉畫面的主題。
        for theme in [ThemeID.phoenix, .dragon, .cover, .popup] {
            func jump(_ force: Double) throws -> (Int, SceneRenderer) {
                let renderer = try makeRenderer(theme, SceneSettings(palette: .glacier, force: force))
                for i in 0..<30 { renderer.advance(frame: Self.steady(i), dt: dt) }
                let before = try XCTUnwrap(renderer.renderOffscreen(frame: Self.steady(30), dt: dt, width: 402, height: 156))
                let after = try XCTUnwrap(renderer.renderOffscreen(frame: Self.steady(31, drop: 0.9), dt: dt, width: 402, height: 156))
                return (distance(before, after), renderer)
            }
            let full = try jump(1).0, (soft, renderer) = try jump(0.6)
            XCTAssertLessThan(Double(soft), 0.6 * Double(full), "\(theme) \(soft) \(full)")
            for _ in 0..<200 { renderer.advance(frame: .silent(bandCount: 48), dt: dt) }
            XCTAssertTrue(renderer.isAtRest, "\(theme)")
        }
    }

    func testUserCameraSurvivesPreviewingAnotherTheme() throws {
        let settings = SceneSettings(presentation: .sculpture)
        func rest(turned: Bool, previewing: Bool) throws -> SceneImage {
            let renderer = try makeRenderer(.terrain, settings), audio = DemoAudio(seed: 6)
            if turned { renderer.setUserCamera(yaw: 90, pitch: 20, zoom: 1.5) }
            if previewing { for theme in [ThemeID.bars, .terrain] { renderer.setTheme(theme, settings: settings) } }
            audio.program = .silence
            return try XCTUnwrap(renderer.renderOffscreen(frame: audio.next(dt: dt), dt: dt, width: width, height: height))
        }
        let turned = try rest(turned: true, previewing: false), plain = try rest(turned: false, previewing: false)
        XCTAssertFalse(turned.pixels == plain.pixels, "轉過鏡頭的畫面應該不同")
        XCTAssertTrue(isSamePicture(try rest(turned: true, previewing: true).pixels, turned.pixels), "預覽別的主題再回來，鏡頭要留在原處")
    }

    /// Debug build 的寬鬆上限；Release 數字由 PulseFloatShots --perf 量。
    func testCPUWorkPerFrameIsBounded() throws {
        for theme in Self.themes {
            let renderer = try makeRenderer(theme, SceneSettings(quality: .high))
            let audio = DemoAudio(seed: 4)
            play(renderer, audio, seconds: 1, program: .music)
            // 第一次繪製會編譯 shader／建立 pipeline，不計入每幀預算。
            _ = renderer.renderOffscreen(frame: audio.next(dt: dt), dt: dt, width: 1040, height: 400)
            var total = 0.0
            var i = 0
            while i < 60 {
                _ = renderer.renderOffscreen(frame: audio.next(dt: dt), dt: dt, width: 1040, height: 400)
                total += renderer.timing.cpuMs
                i += 1
            }
            let average = total / 60
            print("SceneRendererTests \(theme): CPU \(String(format: "%.2f", average)) ms/frame (Debug, update + encode)")
            XCTAssertLessThan(average, 8, "\(theme)")
        }
    }
}
