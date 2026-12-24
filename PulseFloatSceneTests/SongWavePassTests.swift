import Metal
import PulseFloatCore
@testable import PulseFloatScene
import simd
import XCTest

/// 換歌的玻璃波：開始的那一幀就看得到、結束時接回原本的畫面、邊緣乾淨，任何尺寸都畫得出來；只在音樂進行中真的換歌時才演。
@MainActor
final class SongWavePassTests: XCTestCase {
    private struct Picture {
        let width: Int, height: Int
        var pixels: [UInt8]
        /// B、G、R、A。
        subscript(_ x: Int, _ y: Int) -> SIMD4<Int> {
            let i = (y * width + x) * 4
            return SIMD4(Int(pixels[i]), Int(pixels[i + 1]), Int(pixels[i + 2]), Int(pixels[i + 3]))
        }

        func largestDifference(from other: Picture) -> Int { zip(pixels, other.pixels).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) } }
    }

    private func texture(_ picture: Picture, context: GPUContext) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: picture.width, height: picture.height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = context.uploadStorageMode
        let made = try XCTUnwrap(context.device.makeTexture(descriptor: descriptor))
        made.replace(region: MTLRegionMake2D(0, 0, picture.width, picture.height), mipmapLevel: 0, withBytes: picture.pixels, bytesPerRow: picture.width * 4)
        return made
    }

    /// 透明背景上的幾根直條；isEmpty 時完全透明。
    private func stage(width: Int, height: Int, isEmpty: Bool = false) -> Picture {
        var picture = Picture(width: width, height: height, pixels: [UInt8](repeating: 0, count: width * height * 4))
        guard !isEmpty else { return picture }
        for y in height / 4..<max(height / 4 + 1, height * 3 / 4) {
            for x in width / 8..<max(width / 8 + 1, width * 7 / 8) where x / 6 % 2 == 0 {
                let i = (y * width + x) * 4
                (picture.pixels[i], picture.pixels[i + 1], picture.pixels[i + 2], picture.pixels[i + 3]) = (230, 160, 60, 230)
            }
        }
        return picture
    }

    private func play(_ pass: SongWavePass, _ stage: Picture, ages: [Float], seed: Float = 0.3, strength: Float = 1, amount: Float = 1, scale: Float = 2) throws -> [Picture] {
        let context = try XCTUnwrap(GPUContext.shared, "這台機器沒有 Metal 裝置")
        let source = try texture(stage, context: context), target = try texture(stage, context: context)
        return try ages.map { age in
            let commandBuffer = try XCTUnwrap(context.queue.makeCommandBuffer())
            pass.encode(commandBuffer, from: source, target: target, pulse: BeatPulse(age: age, strength: strength, seed: seed),
                        scale: scale, amount: amount, accent: SIMD3(0.4, 0.75, 1))
            if target.storageMode == .managed, let blit = commandBuffer.makeBlitCommandEncoder() {
                blit.synchronize(resource: target)
                blit.endEncoding()
            }
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            XCTAssertNil(commandBuffer.error)
            XCTAssertNil(context.lastError)
            var picture = stage
            picture.pixels.withUnsafeMutableBytes { raw in
                if let base = raw.baseAddress {
                    target.getBytes(base, bytesPerRow: stage.width * 4, from: MTLRegionMake2D(0, 0, stage.width, stage.height), mipmapLevel: 0)
                }
            }
            return picture
        }
    }

    private func makePass() throws -> SongWavePass { SongWavePass(context: try XCTUnwrap(GPUContext.shared)) }

    private static let frames = (0..<Int(SongWavePass.duration * 60)).map { Float($0) / 60 }

    func testStartsAtOnceAndSettlesWithoutAPop() throws {
        let still = stage(width: 402, height: 155)
        let shown = try play(makePass(), still, ages: Self.frames)
        XCTAssertGreaterThan(try XCTUnwrap(shown.first).largestDifference(from: still), 60, "開始的那一幀就要看得到")
        XCTAssertLessThanOrEqual(try XCTUnwrap(shown.last).largestDifference(from: still), 3, "結束時要接回原本的畫面")
    }

    func testStaysPremultipliedAndFadesBeforeTheWindowEdge() throws {
        let empty = stage(width: 402, height: 155, isEmpty: true)
        var brightest = 0
        for picture in try play(makePass(), empty, ages: Self.frames.enumerated().filter { $0.offset % 4 == 0 }.map(\.element), amount: 1.6) {
            for y in 0..<picture.height {
                for x in 0..<picture.width {
                    let c = picture[x, y], light = max(c.x, c.y, c.z)
                    brightest = max(brightest, light)
                    XCTAssertGreaterThanOrEqual(c.w, light - 2, "光的不透明度要跟著亮度")
                    if x == 0 || y == 0 || x == picture.width - 1 || y == picture.height - 1 { XCTAssertLessThanOrEqual(c.w, 4) }
                }
            }
        }
        XCTAssertGreaterThan(brightest, 120, "透明背景上也看得到玻璃波")
    }

    func testStrengthScalesTheEffectAndEverySizeWorks() throws {
        let still = stage(width: 402, height: 155), ages = Self.frames.filter { $0 < 0.4 }
        func change(_ amount: Float) throws -> Int {
            try play(makePass(), still, ages: ages, amount: amount).reduce(0) { sum, picture in
                sum + zip(picture.pixels, still.pixels).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
            }
        }
        XCTAssertLessThan(try change(0.5), try change(1.6))
        for (width, height) in [(8, 4), (128, 48), (60, 400), (2_400, 920)] {
            XCTAssertEqual(try play(makePass(), stage(width: width, height: height), ages: [0, 0.2, 1.3]).count, 3)
        }
    }

    func testASecondWaveStartsOverAndReleaseKeepsWorking() throws {
        let still = stage(width: 402, height: 155), ages: [Float] = [0, 0.1, 0.25]
        let pass = try makePass()
        _ = try play(pass, still, ages: Self.frames, seed: 0.8)
        // 上一次的碎片不會留到下一次。
        let again = try play(pass, still, ages: ages), fresh = try play(makePass(), still, ages: ages)
        XCTAssertEqual(again.map(\.pixels), fresh.map(\.pixels))
        pass.releaseTextures()
        XCTAssertEqual(try play(pass, still, ages: ages).map(\.pixels), fresh.map(\.pixels))
    }

    /// 播放 0.7 秒後換歌，回傳換歌後 0.2 秒的畫面，以及同樣的音樂沒有換歌的畫面。
    private func change(_ theme: ThemeID, from old: CenterArtwork?, to new: CenterArtwork?, isPlaying: Bool = true, reduced: Bool = false) throws -> (SceneRenderer, isSame: Bool) {
        let renderers = try (0..<2).map { _ in try XCTUnwrap(SceneRenderer()) }, dt = 1.0 / 60
        let images = renderers.enumerated().map { index, renderer in
            renderer.prefersReducedMotion = reduced
            renderer.setTheme(theme, settings: SceneSettings())
            renderer.setNowPlaying(old)
            let audio = DemoAudio(seed: 7)
            var image: SceneImage?
            for step in 0..<54 {
                if step == 42, index == 0 { renderer.setNowPlaying(new) }
                image = renderer.renderOffscreen(frame: isPlaying ? audio.next(dt: dt) : .silent(bandCount: 32), dt: dt, width: 402, height: 155)
            }
            return image
        }
        return (renderers[0], images[0]?.pixels == images[1]?.pixels)
    }

    func testTheNextSongSendsAWaveThatComesToRest() throws {
        let (first, second) = (DemoArtwork.artwork(0), DemoArtwork.artwork(1))
        let (renderer, isSame) = try change(.bars, from: first, to: second)
        XCTAssertFalse(isSame, "換歌要看得到")
        let silent = SpectrumFrame.silent(bandCount: 32)
        for _ in 0..<60 { renderer.advance(frame: silent, dt: 0.05) }
        XCTAssertTrue(renderer.isAtRest)
        let rest = renderer.renderOffscreen(frame: silent, dt: 0.05, width: 402, height: 155)
        XCTAssertEqual(rest?.pixels, renderer.renderOffscreen(frame: silent, dt: 0.05, width: 402, height: 155)?.pixels)
    }

    func testNoWaveWithoutANewSongOrWhenItWouldDisturb() throws {
        let (first, second) = (DemoArtwork.artwork(0), DemoArtwork.artwork(1))
        XCTAssertTrue(try change(.bars, from: nil, to: first).isSame, "第一首歌的封面載入")
        XCTAssertTrue(try change(.bars, from: first, to: DemoArtwork.appIcon()).isSame, "封面換成 App 圖示")
        XCTAssertTrue(try change(.bars, from: DemoArtwork.appIcon(), to: first).isSame, "晚到的封面取代 App 圖示")
        XCTAssertTrue(try change(.bars, from: first, to: second, isPlaying: false).isSame, "沒有音樂")
        XCTAssertTrue(try change(.bars, from: first, to: second, reduced: true).isSame, "減少動態效果")
    }
}
