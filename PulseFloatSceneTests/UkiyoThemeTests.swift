import PulseFloatCore
@testable import PulseFloatScene
import XCTest

/// 浮世繪專屬的測試：大鼓在同一幀推起浪頭並往右傳、巨浪站住時蓋過半張畫、
/// 浪漂過一圈或停下來時不會變成別的浪、靜音打開與聽完音樂再停下（爆點被打斷、換配色、縮放）是同一張版畫。
@MainActor
final class UkiyoThemeTests: XCTestCase {
    private let dt = 1.0 / 60

    private func frame(_ index: Int, kick: Float = 0, drop: Float = 0, tension: Float = 0, level: Float = 0.3) -> SpectrumFrame {
        var f = AudioFeatures()
        f.activity = 1
        f.time = Double(index) * dt
        f.bass = 0.5
        f.energy = 0.5
        f.level = 0.5
        f.kick = kick
        f.drop = drop
        f.tension = tension
        let values = [Float](repeating: level, count: 64)
        return SpectrumFrame(values: values, peaks: values, bass: 0.5, features: f)
    }

    private func renderer() throws -> SceneRenderer {
        let renderer = try XCTUnwrap(SceneRenderer(), "這台機器沒有 Metal 裝置")
        renderer.setTheme(.ukiyo, settings: SceneSettings(palette: .glacier))
        return renderer
    }

    func testKickRaisesTheCrestsOnTheSameFrameAndTheSurgeTravelsRight() {
        var beat = BeatField(), motion = UkiyoMotion()
        func step(_ frame: SpectrumFrame) { beat.update(frame: frame, dt: dt); motion.update(frame: frame, beat: beat, amount: 1) }
        /// 湧浪抬得最高的地方與高度。
        func peak() -> (x: Float, height: Float) {
            var best: (x: Float, height: Float) = (0, 0), x: Float = 0
            while x <= 402 {
                let height = motion.surge(at: x, width: 402)
                if height > best.height { best = (x, height) }
                x += 4
            }
            return best
        }
        var i = 0
        while i < 60 { step(frame(i)); i += 1 }
        XCTAssertEqual(peak().height, 0)
        var weak = motion, weakBeat = beat
        weakBeat.update(frame: frame(i, kick: 0.35), dt: dt)
        weak.update(frame: frame(i, kick: 0.35), beat: weakBeat, amount: 1)
        step(frame(i, kick: 1))
        let hit = peak()
        XCTAssertGreaterThan(hit.height, 0.5, "打下的那一幀浪頭就起來")
        XCTAssertFalse(motion.isAtRest)
        XCTAssertLessThan(weak.surge(at: hit.x, width: 402), hit.height * 0.3, "輕的一下只是小小的起伏")
        i += 1
        while i < 79 { step(frame(i)); i += 1 }
        XCTAssertGreaterThan(peak().x, hit.x + 100, "0.3 秒後湧浪已經往右傳了一大段")
    }

    /// 每一道浪都要在下一幀找得到自己：位置只差一點、樣子一樣。相位跨過整數時編號會往後移，所以比位置不比編號。
    func testWavesKeepTheirShapeWhenThePhaseWrapsAndWhenTheMusicStops() {
        var beat = BeatField(), motion = UkiyoMotion()
        func step(_ frame: SpectrumFrame, dt: Double = 1.0 / 60) { beat.update(frame: frame, dt: dt); motion.update(frame: frame, beat: beat, amount: 1) }
        let steady = frame(0)
        func crests() -> [[UkiyoSea.Crest]] {
            UkiyoSea.rows.indices.map { row in (0..<UkiyoSea.count(row, width: 402)).map { UkiyoSea.crest(row, $0, width: 402, motion: motion) } }
        }
        func largestJump(_ before: [[UkiyoSea.Crest]], _ after: [[UkiyoSea.Crest]]) -> Float {
            var worst: Float = 0
            for (old, new) in zip(before, after) {
                for wave in new where wave.x > 0 && wave.x < 402 {
                    let near = old.map { abs($0.x - wave.x) + abs($0.height - wave.height) + abs($0.halfWidth - wave.halfWidth) }.min() ?? 99
                    worst = max(worst, near)
                }
            }
            return worst
        }
        var i = 0, wrapped = 0
        // 95 分鐘：四列都至少繞回一次。
        while i < 96 * 60 * 20 {
            let last = motion
            step(steady, dt: 0.05)
            if UkiyoSea.rows.indices.contains(where: { motion.phases[$0] < last.phases[$0] }) {
                let now = crests(), kept = motion
                motion = last
                XCTAssertLessThan(largestJump(crests(), now), 1.5, "繞回的那一格換成了別的浪（第 \(i) 幀）")
                motion = kept
                wrapped += 1
            }
            i += 1
        }
        XCTAssertGreaterThanOrEqual(wrapped, 4)
        // 停在不同的相位：有的往前、有的往後滑到整數個間距。
        for extra in [0, 90, 170, 260] {
            var n = 0
            while n < 200 + extra { step(steady); n += 1 }
            let playing = (beat, motion)
            n = 0
            while n < 180 {
                let before = crests()
                step(.silent(bandCount: 64))
                // 第一秒浪本來就在往下收；快靜止時才看得出整列浪換掉。
                if n > 60 { XCTAssertLessThan(largestJump(before, crests()), 0.5, "停下後第 \(n) 幀整列浪換了樣子") }
                n += 1
            }
            XCTAssertTrue(motion.isAtRest)
            (beat, motion) = playing
        }
    }

    func testTheGreatWaveStandsOverFujiThenLeavesNothingBehind() throws {
        let hold = try XCTUnwrap(UkiyoGreatWave.horn(age: 0.75, width: 402, lift: 0))
        XCTAssertLessThan(min(hold.p4.y, hold.p5.y), 20, "浪脊接近畫面上緣")
        XCTAssertGreaterThan(hold.p7.x, 402 * 0.618, "浪尖越過富士山")
        XCTAssertLessThan(hold.p4.z, 402 * 0.618 - 80, "浪腹在富士山左邊，山剛好在浪的懷裡")
        let later = try XCTUnwrap(UkiyoGreatWave.horn(age: 0.92, width: 402, lift: 0))
        XCTAssertLessThan(abs(later.p7.x - hold.p7.x), 14, "最高點停住半秒")
        XCTAssertNil(UkiyoGreatWave.horn(age: UkiyoGreatWave.gone, width: 402, lift: 0))
    }

    func testSilenceAlwaysEndsOnTheSamePrint() throws {
        let played = try renderer(), fresh = try renderer(), silence = SpectrumFrame.silent(bandCount: 64)
        var i = 0
        while i < 150 {
            let f = frame(i, kick: i % 20 == 0 ? 1 : 0, tension: Float(i) / 150, level: 0.8)
            _ = played.renderOffscreen(frame: f, dt: dt, width: 520, height: 200)
            i += 1
        }
        played.advance(frame: frame(i, kick: 1, drop: 1), dt: dt)
        i = 0
        while i < 60 { played.advance(frame: silence, dt: 0.05); i += 1 }
        XCTAssertTrue(played.isAtRest, "巨浪打到一半靜音，三秒內也要停下來")
        played.apply(SceneSettings(palette: .ember))
        _ = played.renderOffscreen(frame: silence, dt: dt, width: 300, height: 200)
        played.apply(SceneSettings(palette: .glacier))
        let a = try XCTUnwrap(played.renderOffscreen(frame: silence, dt: dt, width: 402, height: 155))
        let b = try XCTUnwrap(fresh.renderOffscreen(frame: silence, dt: dt, width: 402, height: 155))
        XCTAssertTrue(a.pixels == b.pixels, "靜止的畫面只由尺寸與設定決定")
        XCTAssertGreaterThan(a.visibleRatio, 0.8)
    }
}
