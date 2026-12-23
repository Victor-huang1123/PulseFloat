import PulseFloatCore
@testable import PulseFloatScene
import XCTest

/// 聲紋沙畫：大鼓在那一幀就從中央往外掃、強度決定幅度；久未繪製（遮住、縮圖）後第一張就是排好的圖形；
/// 換圖會改變靜止時留在板上的圖案，而且每次重播都相同。
@MainActor
final class CymaticsThemeTests: XCTestCase {
    private let width = 520, height = 200
    private let dt = 1.0 / 60

    private func makeRenderer() throws -> SceneRenderer {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.setTheme(.cymatics, settings: SceneSettings(palette: .glacier, quality: .low))
        return renderer
    }

    private func draw(_ renderer: SceneRenderer, _ frame: SpectrumFrame) throws -> SceneImage {
        try XCTUnwrap(renderer.renderOffscreen(frame: frame, dt: dt, width: width, height: height))
    }

    private func music(_ index: Int, kick: Float = 0) -> SpectrumFrame {
        var features = AudioFeatures()
        features.activity = 1
        features.time = Double(index) * dt
        features.level = 0.4
        features.kick = kick
        let values = [Float](repeating: 0.4, count: 64)
        return SpectrumFrame(values: values, peaks: values, bass: 0.4, features: features)
    }

    /// 畫面 x 比例在 columns 內的平均亮度。
    private func brightness(_ image: SceneImage, _ columns: Range<Double>) -> Double {
        var total = 0.0, count = 0.0, y = 0
        while y < image.height {
            var x = Int(columns.lowerBound * Double(image.width))
            while x < Int(columns.upperBound * Double(image.width)) {
                let i = (y * image.width + x) * 4
                total += Double(image.pixels[i]) + Double(image.pixels[i + 1]) + Double(image.pixels[i + 2])
                count += 3
                x += 1
            }
            y += 1
        }
        return count > 0 ? total / count : 0
    }

    /// 播 30 幀後在下一幀打一下；回傳打下那一幀比沒有打時亮多少（中央、右側邊緣）。
    private func flash(_ strength: Float) throws -> (centre: Double, edge: Double) {
        var images: [SceneImage] = []
        for kick in [0, strength] {
            let renderer = try makeRenderer()
            var i = 0
            while i < 30 {
                _ = try draw(renderer, music(i))
                i += 1
            }
            images.append(try draw(renderer, music(30, kick: kick)))
        }
        return (brightness(images[1], 0.42..<0.58) - brightness(images[0], 0.42..<0.58),
                brightness(images[1], 0.88..<0.96) - brightness(images[0], 0.88..<0.96))
    }

    func testKickStartsAtTheCentreOnItsOwnFrameAndScalesWithStrength() throws {
        let strong = try flash(1), weak = try flash(0.35)
        XCTAssertGreaterThan(strong.centre, 3, "打下的那一幀中央就要亮起來")
        XCTAssertGreaterThan(strong.centre, 5 * abs(strong.edge), "波前還沒到邊緣")
        XCTAssertGreaterThan(strong.centre, 2.5 * weak.centre, "輕的一下反應要小得多")
        XCTAssertGreaterThan(weak.centre, 0.1)
    }

    func testFirstImageAfterALongPauseIsAFinishedRepeatableFigure() throws {
        func still(kicks: Bool) throws -> SceneImage {
            let renderer = try makeRenderer()
            _ = try draw(renderer, music(0))
            var i = 1
            while i < 300 {
                renderer.advance(frame: music(i, kick: kicks && i % 60 == 0 ? 1 : 0), dt: dt)
                i += 1
            }
            i = 0
            while i < 240 {
                renderer.advance(frame: .silent(bandCount: 64), dt: dt)
                i += 1
            }
            XCTAssertTrue(renderer.isAtRest)
            let image = try draw(renderer, .silent(bandCount: 64))
            XCTAssertTrue(image.pixels == (try draw(renderer, .silent(bandCount: 64))).pixels, "靜止後不能再動")
            return image
        }
        let held = try still(kicks: false), changed = try still(kicks: true)
        XCTAssertTrue(changed.pixels == (try still(kicks: true)).pixels, "同樣的音樂要得到同樣的圖")
        XCTAssertFalse(held.pixels == changed.pixels, "強拍應該換過圖形")
    }

    /// 爆點一定換成新的圖形（剛換過也一樣），而且沙子還在空中時不再換，落下的地方才會是板面上先亮起來的那一張；
    /// 節奏回來時音色大變也一樣。
    func testDropPicksOneNewFigureAndKeepsItUntilTheSandHasLanded() {
        var beat = BeatField(), motion = CymaticsMotion()
        let changed = 240, drop = changed + 6
        var figures: [CymaticsFigure] = [], index = 0
        while index < drop + 143 {
            var frame = music(index, kick: index == changed || (index >= drop && (index - drop) % 28 == 0) ? 1 : 0)
            frame.features.drop = index == drop ? 1 : 0
            let values = (0..<64).map { band -> Float in (index < drop ? band >= 48 : band < 12) ? 0.9 : 0.1 }
            beat.update(frame: frame, dt: dt)
            motion.update(beat: beat, values: values)
            figures.append(motion.figure)
            index += 1
        }
        XCTAssertFalse(figures[changed - 1] == figures[changed], "前提：強拍剛換過圖形")
        XCTAssertFalse(figures[drop - 1] == figures[drop])
        XCTAssertTrue(figures[drop...].allSatisfy { $0 == figures[drop] })
    }
}
