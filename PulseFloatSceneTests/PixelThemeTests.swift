import PulseFloatCore
@testable import PulseFloatScene
import XCTest

/// 像素冒險：真的是像素畫（整數放大、不透明或全透明）、大鼓當下踩中小怪、爆點準時換關並收乾淨。
@MainActor
final class PixelThemeTests: XCTestCase {
    private let dt = 1.0 / 60

    private func frame(_ index: Int, kick: Bool = false, snap: Bool = false, drop: Bool = false, tension: Float = 0) -> SpectrumFrame {
        var features = AudioFeatures()
        (features.activity, features.energy, features.level, features.time) = (1, 0.5, 0.5, Double(index) * dt)
        (features.kick, features.snap, features.drop, features.tension) = (kick ? 1 : 0, snap ? 0.9 : 0, drop ? 1 : 0, tension)
        let values = (0..<64).map { 0.45 + 0.3 * sin(Float(index) * 0.05 + Float($0) * 0.3) }
        return SpectrumFrame(values: values, peaks: values, bass: 0.5, features: features)
    }

    func testEveryLogicalPixelIsOneOpaqueOrEmptySquare() throws {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.setTheme(.pixel, settings: SceneSettings(palette: .glacier, quality: .high))
        let (width, height) = (804, 310), scale = PixelTheme.grid(width: width, height: height).scale
        XCTAssertEqual(scale, 4)
        for index in 0..<150 {
            renderer.advance(frame: frame(index, kick: index % 30 == 0, snap: index % 60 == 30), dt: dt)
        }
        let image = try XCTUnwrap(renderer.renderOffscreen(frame: frame(150, kick: true), dt: dt, width: width, height: height))
        // 78 排放大 4 倍比視窗高 2 px，上下各裁 1 px；寬度剛好。
        var colors = Set<UInt32>(), broken = 0
        for row in 0..<76 {
            for column in 0..<(width / scale) {
                func pixel(_ dx: Int, _ dy: Int) -> UInt32 {
                    let i = ((row * scale + 3 + dy) * width + column * scale + dx) * 4
                    return (0..<4).reduce(0) { $0 << 8 | UInt32(image.pixels[i + $1]) }
                }
                let first = pixel(0, 0), alpha = first & 0xFF
                if first != pixel(scale - 1, scale - 1) || (alpha != 0 && alpha != 255) { broken += 1 }
                if alpha == 255 { colors.insert(first) }
            }
        }
        XCTAssertEqual(broken, 0)
        XCTAssertLessThan(colors.count, 32, "一關最多 31 種顏色")
        XCTAssertGreaterThan(colors.count, 12)
    }

    func testStrongKicksLandOnAnEnemyOnTheSameFrame() {
        var game = PixelGame(), beat = BeatField(), landed = 0, kicks = 0
        // 128 BPM，拍子落在幀與幀之間。
        for index in 0..<(60 * 14) {
            let kick = Int(Double(index) * dt * 128 / 60) != Int(Double(index - 1) * dt * 128 / 60)
            let next = frame(index, kick: kick)
            beat.update(frame: next, dt: dt)
            game.update(beat, values: next.values, amount: 1)
            guard kick, index > 60 * 4 else { continue }
            kicks += 1
            XCTAssertGreaterThan(game.altitude, 1, "大鼓那一幀主角就離地")
            if game.events.contains(where: { $0.kind == .stomp && $0.age < 0.01 && abs($0.x) < 10 }) { landed += 1 }
        }
        XCTAssertGreaterThan(Double(landed), Double(kicks) * 0.7, "\(kicks) 下大鼓踩中 \(landed) 隻")
    }

    func testDropTurnsTheStageAndSettlesEvenWhenInterrupted() {
        for width in [128, 201, 640] {
            XCTAssertFalse(PixelDrop.flipped(0, width, PixelDrop.flipStart))
            XCTAssertTrue(PixelDrop.flipped(width - 1, width, BeatField.dropLifetime), "寬 \(width)：結束前整個世界都要翻完")
        }
        XCTAssertEqual(PixelDrop.lift(BeatField.dropLifetime), 0)
        XCTAssertEqual(PixelDrop.arrived(BeatField.dropLifetime), PixelDrop.coinCount)

        var game = PixelGame(), beat = BeatField()
        func step(_ next: SpectrumFrame, _ dt: Double) {
            beat.update(frame: next, dt: dt)
            game.update(beat, values: next.values, amount: 1)
        }
        for round in 1...4 {
            for index in 0..<180 { step(frame(index, kick: index % 30 == 0 && index < 60, tension: Float(max(0, index - 60)) / 120), dt) }
            XCTAssertGreaterThan(game.bossRise, 0.9)
            step(frame(180, kick: true, drop: true), dt)
            XCTAssertEqual(game.stage.rawValue, round % 4, "爆點那一刻換到下一關")
            // 偶數次演到一半就靜音，而且一幀只有 20 fps。
            let cut = round % 2 == 0 ? 40 : 150
            for index in 0..<cut { step(frame(181 + index), dt) }
            for _ in 0..<60 { step(.silent(bandCount: 64), 0.05) }
            XCTAssertTrue(game.isStill && beat.isAtRest, "第 \(round) 次：3 秒內回到營火旁")
        }
    }
    func testWakingUpFillsTheRoadBeforeTheFirstKick() {
        var game = PixelGame(), beat = BeatField()
        for index in 0..<13 {
            let next = frame(index, kick: index == 12)
            beat.update(frame: next, dt: dt)
            game.update(beat, values: next.values, amount: 1)
            XCTAssertGreaterThan(game.walkers.count, 2, "醒來那一幀路上就有小怪")
            XCTAssertFalse(game.crates.isEmpty || game.coins.isEmpty)
        }
        XCTAssertTrue(game.events.contains { $0.kind == .stomp }, "0.2 秒後的第一下大鼓就踩得到")
    }

    /// 爆點之後 0.2 秒音樂停了：短片落地後才坐下、一步步生火，不能在結束那一幀直接跳到營火。
    func testSilenceDuringTheDropSitsDownStepByStep() {
        var game = PixelGame(), beat = BeatField(), previous: Float = 0
        func step(_ next: SpectrumFrame) {
            beat.update(frame: next, dt: dt)
            game.update(beat, values: next.values, amount: 1)
        }
        for index in 0..<60 { step(frame(index, tension: Float(index) / 60)) }
        for index in 60..<72 { step(frame(index, kick: index == 60, drop: index == 60)) }
        for _ in 0..<180 {
            step(.silent(bandCount: 64))
            if beat.drop.strength > 0, beat.drop.age < PixelDrop.landing { XCTAssertEqual(game.camp, 0) }
            XCTAssertLessThan(game.camp - previous, 0.05)
            previous = game.camp
        }
        XCTAssertTrue(game.isStill && beat.isAtRest)
    }
}
