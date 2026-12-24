import Metal
import PulseFloatCore
@testable import PulseFloatScene
import simd
import XCTest

/// Metal 地基：鼓點狀態、畫布、光暈、火花與轉場。
@MainActor
final class GPUFoundationTests: XCTestCase {
    private let dt = 1.0 / 60

    private func context() throws -> GPUContext { try XCTUnwrap(GPUContext.shared, "這台機器沒有 Metal 裝置") }

    // MARK: - 鏡頭

    /// 目標永遠在畫面正中央；從像素射出的光線與網格的投影必須是同一個鏡頭；精簡模式不理會使用者的調整。
    func testOrbitCameraProjectsAndCastsTheSameView() {
        var camera = OrbitCamera(compact: CameraPose(target: SIMD3(0.2, 0.1, 0), distance: 5, elevation: 20, azimuth: 30),
                                 sculpture: CameraPose(target: SIMD3(0, -0.4, 0), distance: 7, elevation: 10, azimuth: -8, fov: 26))
        let fixed = camera.view(aspect: 2.6)
        camera.adjust(yaw: 40, pitch: 15, zoom: 1.4)
        XCTAssertEqual(camera.view(aspect: 2.6, orbit: 1), fixed)
        camera.presentation = .sculpture
        let view = camera.view(aspect: 2.6, orbit: 1)
        let center = view.viewProjection * SIMD4(camera.sculpture.target, 1)
        XCTAssertEqual(center.x / center.w, 0, accuracy: 1e-4)
        XCTAssertEqual(center.y / center.w, 0, accuracy: 1e-4)
        XCTAssertEqual(center.w, 7 * 1.4, accuracy: 1e-3)
        let point = view.eye + (view.forward + view.right * SIMD4(repeating: view.right.w * 0.5) - view.up * SIMD4(repeating: view.up.w * 0.25)) * 3
        let clip = view.viewProjection * SIMD4(point.x, point.y, point.z, 1)
        XCTAssertEqual(clip.x / clip.w, 0.5, accuracy: 1e-4)
        XCTAssertEqual(clip.y / clip.w, -0.25, accuracy: 1e-4)
        XCTAssertTrue((0...1).contains(clip.z / clip.w))
        camera.adjust(yaw: .nan, pitch: .infinity, zoom: .nan)
        XCTAssertTrue(camera.view(aspect: .nan, orbit: 0).eye.x.isFinite)
    }

    /// 在離屏貼圖上畫一次並讀回像素（B G R A、premultiplied）。
    private func draw(width: Int = 200, height: Int = 100, scale: Float = 1, _ body: (GPUPass) -> Void) throws -> (_ x: Int, _ y: Int) -> SIMD4<Int> {
        let context = try context()
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        let target = try XCTUnwrap(context.device.makeTexture(descriptor: descriptor))
        let commandBuffer = try XCTUnwrap(context.queue.makeCommandBuffer())
        body(GPUPass(context: context, commandBuffer: commandBuffer, target: target, scale: scale))
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        XCTAssertNil(commandBuffer.error)
        XCTAssertNil(context.lastError)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { raw in
            if let base = raw.baseAddress {
                target.getBytes(base, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            }
        }
        return { x, y in
            let i = (y * width + x) * 4
            return SIMD4(Int(pixels[i + 2]), Int(pixels[i + 1]), Int(pixels[i]), Int(pixels[i + 3]))
        }
    }

    /// 編不過的 shader 只編譯、回報一次；之後每一幀立刻得到 nil。
    func testABrokenShaderIsCompiledAndReportedOnce() throws {
        let context = try XCTUnwrap(GPUContext(device: try context().device)), broken = GPUShader("this is not metal")
        XCTAssertNil(context.renderPipeline(broken, fragment: "missing"))
        let first = try XCTUnwrap(context.lastError)
        context.report("別的訊息")
        XCTAssertNil(context.renderPipeline(broken, fragment: "missing"))
        XCTAssertNil(context.computePipeline(broken, "missing"))
        XCTAssertNotEqual(context.lastError, first, "不再編譯也不再回報")
        XCTAssertFalse(context.isCompiled(broken))
    }

    func testBeatFieldTurnsHitsIntoPulsesAndComesToRest() {
        var beat = BeatField()
        var frame = SpectrumFrame.silent(bandCount: 4)
        XCTAssertTrue(beat.isAtRest)
        frame.features.activity = 1
        frame.features.bass = 0.9
        frame.features.kick = 0.8
        beat.update(frame: frame, dt: dt)
        XCTAssertEqual(beat.kickHit?.strength, 0.8)
        XCTAssertEqual(beat.kick, 0.8)
        XCTAssertNil(beat.snapHit, "貝斯與大鼓不會觸發高頻打擊")
        XCTAssertFalse(beat.isAtRest)

        frame.features.kick = 0
        frame.features.snap = 0.5
        beat.update(frame: frame, dt: dt)
        XCTAssertNil(beat.kickHit, "只在打下的那一幀出現")
        XCTAssertEqual(beat.snapHit?.strength, 0.5)
        XCTAssertEqual(beat.kicks.slots.filter { $0.strength > 0 }.count, 1)
        XCTAssertEqual(beat.snaps.slots.filter { $0.strength > 0 }.count, 1)

        let silent = SpectrumFrame.silent(bandCount: 4)
        var step = 0
        while step < 120 { beat.update(frame: silent, dt: dt); step += 1 }
        XCTAssertTrue(beat.isAtRest)
        XCTAssertEqual(beat.kick, 0)
        XCTAssertEqual(beat.snap, 0)
    }

    func testStrongKickSurvivesADenseRunOfWeakOnes() {
        var beat = BeatField()
        var frame = SpectrumFrame.silent(bandCount: 4)
        frame.features.activity = 1
        frame.features.kick = 1
        beat.update(frame: frame, dt: dt)
        for _ in 0..<12 {
            frame.features.kick = 0.2
            beat.update(frame: frame, dt: 0.05)
        }
        XCTAssertTrue(beat.kicks.slots.contains { $0.strength == 1 }, "重拍的波不能被密集的輕拍擠掉")
    }

    func testSlowClockDoesNotJumpWhenTimeWraps() {
        func angle(at time: Double, _ speed: Double) -> Double {
            var beat = BeatField(), frame = SpectrumFrame.silent(bandCount: 8)
            frame.features.time = time
            beat.update(frame: frame, dt: 1.0 / 60)
            return beat.angle(speed)
        }
        for speed in [0.11, 0.23, 0.62, 1.15] {
            let before = angle(at: 21_599.99, speed), after = angle(at: 21_600.01, speed)
            XCTAssertEqual(sin(before), sin(after), accuracy: 0.03)
            XCTAssertEqual(cos(before), cos(after), accuracy: 0.03)
            // 取整數圈之後的轉速仍然接近要求的速度。
            XCTAssertEqual(angle(at: 1, speed), speed, accuracy: 2e-4)
        }
    }

    func testBeatFieldRejectsNonFiniteInput() {
        var beat = BeatField()
        var frame = SpectrumFrame(values: [.nan], peaks: [.infinity], bass: .nan)
        frame.features.bass = .nan
        frame.features.balance = .infinity
        frame.features.time = .nan
        frame.features.onsetEnvelope = .nan
        frame.features.kick = .nan
        frame.features.snap = .infinity
        frame.features.activity = 1
        beat.update(frame: frame, dt: .nan)
        XCTAssertTrue(beat.kick == 0 && beat.kickHit == nil && beat.snap == 0 && beat.bass == 0 && beat.balance == 0 && beat.time == 0)
        XCTAssertEqual(BeatField.sample([.nan, 1], at: 1), 1)
        XCTAssertEqual(BeatField.sample([], at: 0.5), 0)
    }

    func testCanvasShapesLandWhereExpectedWithPremultipliedAlpha() throws {
        let canvas = Canvas2D(context: try context())
        let pixel = try draw { pass in
            canvas.begin(pass)
            canvas.rect(x: 10, y: 10, width: 30, height: 20, color: SIMD4(1, 0, 0, 0.5))
            canvas.circle(center: SIMD2(80, 50), radius: 10, color: SIMD4(0, 1, 0, 1))
            canvas.circle(center: SIMD2(120, 50), radius: 10, color: SIMD4(0, 0, 1, 1), additive: 1)
            canvas.mesh([.init(SIMD2(150, 10), color: SIMD4(1, 1, 1, 1)), .init(SIMD2(190, 10), color: SIMD4(1, 1, 1, 1)), .init(SIMD2(150, 90), color: SIMD4(1, 1, 1, 1))])
            canvas.end(pass)
        }
        XCTAssertEqual(pixel(25, 20).x, 128, accuracy: 2, "直 alpha 0.5 的紅色要輸出成 premultiplied")
        XCTAssertEqual(pixel(25, 20).w, 128, accuracy: 2)
        XCTAssertEqual(pixel(80, 50), SIMD4(0, 255, 0, 255))
        XCTAssertEqual(pixel(120, 50), SIMD4(0, 0, 255, 0), "additive 1 是 alpha 0 的加法光")
        XCTAssertEqual(pixel(155, 20).w, 255)
        XCTAssertEqual(pixel(100, 90), .zero, "沒有畫到的地方保持透明")
    }

    func testCanvasGlowSpreadsBeyondTheShapeAndCarriesAlpha() throws {
        let canvas = Canvas2D(context: try context())
        func render(glow: Float) throws -> SIMD4<Int> {
            try draw { pass in
                canvas.begin(pass)
                canvas.circle(center: SIMD2(100, 50), radius: 12, color: SIMD4(0.2, 0.8, 1, 1), glow: glow)
                canvas.end(pass)
            }(100, 70)
        }
        XCTAssertEqual(try render(glow: 0), .zero)
        let lit = try render(glow: 1.5)
        XCTAssertGreaterThan(lit.z, 12)
        XCTAssertGreaterThan(lit.w, 4, "光暈要帶 alpha，淺色桌布才看得到")
    }

    func testCanvasTextIsReadableAndMeasured() throws {
        let canvas = Canvas2D(context: try context())
        var width: Float = 0
        let pixel = try draw(width: 200, height: 60, scale: 2) { pass in
            canvas.begin(pass)
            width = canvas.text("88:88", x: 50, y: 20, size: 14, color: SIMD4(1, 1, 1, 1), align: .center)
            canvas.end(pass)
        }
        XCTAssertGreaterThan(width, 25)
        var covered = 0, y = 0
        while y < 60 {
            var x = 0
            while x < 200 { if pixel(x, y).w > 128 { covered += 1 }; x += 1 }
            y += 1
        }
        XCTAssertGreaterThan(covered, 120)
    }

    func testTextAtlasNeverDropsOrOverwritesGlyphs() throws {
        let atlas = TextAtlas(context: try context())
        func texels(_ glyph: TextAtlas.Glyph, in texture: (any MTLTexture)?) throws -> [UInt8] {
            let texture = try XCTUnwrap(texture), width = Int(glyph.uv.z - glyph.uv.x), height = Int(glyph.uv.w - glyph.uv.y)
            var bytes = [UInt8](repeating: 0, count: width * height)
            texture.getBytes(&bytes, bytesPerRow: width, from: MTLRegionMake2D(Int(glyph.uv.x), Int(glyph.uv.y), width, height), mipmapLevel: 0)
            return bytes
        }
        func fill(_ sizes: Range<Int>) throws {
            for size in sizes {
                for letter in ["8", "k", "H", "z"] {
                    let font = TextAtlas.Font(size: Float(size), mono: true, weight: .regular)
                    XCTAssertGreaterThan(try XCTUnwrap(atlas.glyph(letter, font: font, halo: false, scale: 2)).size.x, 0)
                }
            }
        }
        atlas.beginFrame()
        let first = try XCTUnwrap(atlas.glyph("8", font: TextAtlas.Font(size: 20, mono: true, weight: .bold), halo: false, scale: 2))
        let drawn = try texels(first, in: atlas.texture)
        XCTAssertGreaterThan(drawn.max() ?? 0, 200)
        // 同一幀放不下：圖集長高，已經排好的字還在原位。
        try fill(8..<90)
        let grown = atlas.texture
        XCTAssertGreaterThan(grown?.height ?? 0, TextAtlas.side)
        XCTAssertEqual(try texels(first, in: grown), drawn)
        // 之後的幀快滿時換新貼圖，還在 GPU 上的舊幀看到的內容不變。
        var frames = 0
        while atlas.texture === grown, frames < 60 {
            atlas.beginFrame()
            try fill(90 + frames..<91 + frames)
            frames += 1
        }
        XCTAssertFalse(atlas.texture === grown)
        XCTAssertEqual(try texels(first, in: grown), drawn)
        // 比圖集還寬的一行也畫得出來。
        let wide = try XCTUnwrap(atlas.glyph(String(repeating: "wide ", count: 60), font: TextAtlas.Font(size: 14, mono: false, weight: .regular), halo: false, scale: 2))
        XCTAssertEqual(wide.size.x, wide.advance, accuracy: 5)
    }

    func testSparksAreDeterministicAndBurnOut() {
        func positions() -> [SIMD2<Float>] {
            let pool = SparkPool(capacity: 8)
            var i = 0
            while i < 20 { pool.emit(at: .zero, velocity: SIMD2(pool.random(-50, 50), -80), life: 0.6, radius: 1, color: .one); i += 1 }
            XCTAssertEqual(pool.sparks.count, 8, "超過容量就忽略")
            pool.update(dt: 0.05, gravity: 200, floor: 10)
            let result = pool.sparks.map(\.position)
            var step = 0
            while step < 20 { pool.update(dt: 0.05, gravity: 200, floor: 10); step += 1 }
            XCTAssertTrue(pool.isEmpty)
            return result
        }
        XCTAssertEqual(positions(), positions())
    }

    func testEveryTransitionStyleStartsOnTheOldThemeAndFinishesExactlyOnTheNewOne() throws {
        let silent = SpectrumFrame.silent(bandCount: 64)
        func settle(_ renderer: SceneRenderer, seconds: Double) {
            var t = 0.0
            while t < seconds { renderer.advance(frame: silent, dt: dt); t += dt }
        }
        func difference(_ a: SceneImage, _ b: SceneImage) -> Double {
            var sum = 0, i = 0
            while i < a.pixels.count { sum += abs(Int(a.pixels[i]) - Int(b.pixels[i])); i += 1 }
            return Double(sum) / Double(a.pixels.count)
        }
        // 每一種進場方式各一個代表：粒子、翻牌、水波、躍遷。
        for (target, duration) in [(ThemeID.terrain, 1.15), (.led, 0.95), (.liquid, 1.1), (.orbit, 0.95)] {
            let renderer = try XCTUnwrap(SceneRenderer())
            renderer.transitionsEnabled = true
            renderer.setTheme(.blackHole, settings: SceneSettings())
            XCTAssertTrue(renderer.isAtRest, "第一個主題沒有舊畫面，不做轉場")
            let before = try XCTUnwrap(renderer.renderOffscreen(frame: silent, dt: dt, width: 260, height: 100))
            renderer.setTheme(target, settings: SceneSettings())
            XCTAssertFalse(renderer.isAtRest, "轉場進行中，即使靜音也要繼續畫")
            let start = try XCTUnwrap(renderer.renderOffscreen(frame: silent, dt: 0, width: 260, height: 100))
            XCTAssertLessThan(difference(start, before), 1.5, "\(target)：第一格應該幾乎就是舊畫面")
            settle(renderer, seconds: duration * 0.5)
            let middle = try XCTUnwrap(renderer.renderOffscreen(frame: silent, dt: dt, width: 260, height: 100))
            settle(renderer, seconds: 3.5)
            XCTAssertTrue(renderer.isAtRest, "\(target)")
            let after = try XCTUnwrap(renderer.renderOffscreen(frame: silent, dt: dt, width: 260, height: 100))
            XCTAssertGreaterThan(min(difference(middle, before), difference(middle, after)), 1, "\(target)：中途兩邊都不是")

            let direct = try XCTUnwrap(SceneRenderer())
            direct.setTheme(target, settings: SceneSettings())
            settle(direct, seconds: 4)
            let expected = try XCTUnwrap(direct.renderOffscreen(frame: silent, dt: dt, width: 260, height: 100))
            XCTAssertTrue(after.pixels == expected.pixels, "\(target)：轉場結束後與直接切換的畫面完全相同")
        }
    }

    func testRapidSwitchingAndResizingDuringATransitionIsSafe() throws {
        let renderer = try XCTUnwrap(SceneRenderer())
        renderer.transitionsEnabled = true
        let audio = DemoAudio(seed: 4)
        var i = 0
        while i < 40 {
            renderer.setTheme(ThemeID.selectable[i % ThemeID.selectable.count], settings: SceneSettings(palette: PaletteID.allCases[i % 10]))
            XCTAssertNotNil(renderer.renderOffscreen(frame: audio.next(dt: dt), dt: dt, width: 80 + i * 7, height: 40 + i * 3))
            i += 1
        }
        XCTAssertNil(renderer.context.lastError)
    }

    func testReducedMotionUsesAShortFade() throws {
        let renderer = try XCTUnwrap(SceneRenderer())
        renderer.transitionsEnabled = true
        renderer.prefersReducedMotion = true
        let silent = SpectrumFrame.silent(bandCount: 64)
        renderer.setTheme(.blackHole, settings: SceneSettings())
        _ = renderer.renderOffscreen(frame: silent, dt: dt, width: 64, height: 32)
        renderer.setTheme(.terrain, settings: SceneSettings())
        var t = 0.0
        while t < 0.36 { renderer.advance(frame: silent, dt: dt); t += dt }
        XCTAssertTrue(renderer.isAtRest)
    }
}
