@testable import PulseFloatCore
import XCTest

/// 琴譜自己浮出來的時機：鋼琴要連續響一陣子、停久了才收回去、別的音樂不會叫它出來、使用者換掉之後不再來煩。
final class PianoWatchTests: XCTestCase {
    /// 一秒 60 次；和真的一樣，每次從頭聽起的前半秒還說不出是什麼。
    private struct Listener {
        var watch = PianoWatch()
        private var ear = 0.0

        /// 回傳這段時間裡（浮出來的秒數、在聽的秒數）。
        @discardableResult
        mutating func hear(_ piano: Float, seconds: Double, silent: Bool = false) -> (showing: Double, listening: Double) {
            var result = (showing: 0.0, listening: 0.0)
            for _ in 0..<Int((seconds * 60).rounded()) {
                ear = watch.isListening && !silent ? ear + 1.0 / 60 : 0
                watch.update(piano: ear > 0.5 ? piano : 0, isSilent: silent, dt: 1.0 / 60)
                if watch.isShowing { result.showing += 1.0 / 60 }
                if watch.isListening { result.listening += 1.0 / 60 }
            }
            return result
        }

        /// 視窗看不到的時候。
        mutating func hide(seconds: Double) {
            for _ in 0..<Int((seconds * 60).rounded()) { watch.wait(dt: 1.0 / 60) }
            ear = 0
        }
    }

    func testPianoBringsTheRollInWithinTwoSecondsAndSilenceSendsItAway() {
        var listener = Listener()
        listener.hear(0, seconds: 5, silent: true)
        XCTAssertTrue(listener.watch.isListening, "安靜時就準備好聽")
        XCTAssertGreaterThan(listener.hear(0.9, seconds: 6).showing, 4)
        // 樂句之間的停頓不會收回去。
        listener.hear(0, seconds: 4, silent: true)
        XCTAssertTrue(listener.watch.isShowing)
        listener.hear(0.9, seconds: 2)
        XCTAssertTrue(listener.watch.isShowing)
        listener.hear(0, seconds: 8, silent: true)
        XCTAssertFalse(listener.watch.isShowing)
    }

    func testOtherMusicNeverBringsItInAndIsOnlySampled() {
        var listener = Listener()
        let song = listener.hear(0.1, seconds: 60)
        XCTAssertEqual(song.showing, 0)
        XCTAssertLessThan(song.listening, 22, "大部分的時間不必聽")
        // 聽起來有一點像，但不夠確定。
        XCTAssertEqual(listener.hear(0.5, seconds: 30).showing, 0)
        // 真的換成鋼琴：多確定一會才出來。
        listener.hear(0.9, seconds: 6)
        XCTAssertTrue(listener.watch.isShowing)
        // 鼓和別的樂器進來了。
        listener.hear(0.1, seconds: 5)
        XCTAssertFalse(listener.watch.isShowing)
    }

    /// 歌曲裡偶爾有一秒半像鋼琴：不管剛好落在聽或不聽的時候，隔多久、來幾次都不會累積起來。
    func testMomentsThatSoundLikeAPianoNeverAddUp() {
        for phase in 0..<12 {
            var listener = Listener(), showing = listener.hear(0.1, seconds: 20 + Double(phase) * 0.25).showing
            for _ in 0..<40 {
                showing += listener.hear(0.9, seconds: 1.5).showing
                showing += listener.hear(0.1, seconds: 6).showing
            }
            XCTAssertEqual(showing, 0, "\(phase)")
        }
    }

    func testChoosingAnotherThemeKeepsItAwayUntilThePianoStops() {
        var listener = Listener()
        listener.hear(0.9, seconds: 4)
        XCTAssertTrue(listener.watch.isShowing)
        listener.watch.dismiss()
        XCTAssertEqual(listener.hear(0.9, seconds: 30).showing, 0)
        // 中間把視窗藏起來再打開，也還記得。
        listener.hide(seconds: 10)
        XCTAssertEqual(listener.hear(0.9, seconds: 30).showing, 0)
        listener.hear(0, seconds: 8, silent: true)
        listener.hear(0.9, seconds: 4)
        XCTAssertTrue(listener.watch.isShowing, "下一次彈琴又可以浮出來")
        // 沒有浮出來的時候換主題，不影響之後。
        var fresh = Listener()
        fresh.watch.dismiss()
        fresh.hear(0.9, seconds: 4)
        XCTAssertTrue(fresh.watch.isShowing)
    }

    func testHiddenWindowKeepsTheRollForAMomentThenPutsItAway() {
        var listener = Listener()
        listener.hear(0.9, seconds: 4)
        listener.hide(seconds: 3)
        XCTAssertTrue(listener.watch.isShowing, "只是被擋住一下")
        listener.hide(seconds: 5)
        XCTAssertFalse(listener.watch.isShowing)
        listener.hear(0.9, seconds: 4)
        XCTAssertTrue(listener.watch.isShowing)
    }
}
