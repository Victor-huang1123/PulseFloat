@testable import PulseFloatCore
import XCTest

/// 琴譜自己浮出來的時機：鋼琴要連續響一陣子、停久了才收回去、別的音樂不會叫它出來、使用者換掉之後不再來煩。
final class PianoWatchTests: XCTestCase {
    /// 一秒 60 次；回傳這段時間裡 (浮出來的秒數, 在聽的秒數)。
    @discardableResult
    private func run(_ watch: inout PianoWatch, _ seconds: Double, piano: Float, silent: Bool = false) -> (showing: Double, listening: Double) {
        var result = (0.0, 0.0), heard = 0.0
        for _ in 0..<Int(seconds * 60) {
            // 從頭聽起的前半秒還說不出是什麼。
            heard = watch.isListening ? heard + 1.0 / 60 : 0
            watch.update(piano: heard > 0.5 ? piano : 0, isSilent: silent, dt: 1.0 / 60)
            if watch.isShowing { result.0 += 1.0 / 60 }
            if watch.isListening { result.1 += 1.0 / 60 }
        }
        return result
    }

    func testPianoBringsTheRollInWithinTwoSecondsAndSilenceSendsItAway() {
        var watch = PianoWatch()
        run(&watch, 5, piano: 0, silent: true)
        XCTAssertTrue(watch.isListening, "安靜時就準備好聽")
        XCTAssertGreaterThan(run(&watch, 6, piano: 0.9).showing, 4)
        // 樂句之間的停頓不會收回去。
        run(&watch, 4, piano: 0, silent: true)
        XCTAssertTrue(watch.isShowing)
        run(&watch, 2, piano: 0.9)
        XCTAssertTrue(watch.isShowing)
        run(&watch, 8, piano: 0, silent: true)
        XCTAssertFalse(watch.isShowing)
    }

    func testOtherMusicNeverBringsItInAndIsOnlySampled() {
        var watch = PianoWatch()
        let song = run(&watch, 60, piano: 0.1)
        XCTAssertEqual(song.showing, 0)
        XCTAssertLessThan(song.listening, 22, "大部分的時間不必聽")
        // 聽起來有一點像，但不夠確定。
        XCTAssertEqual(run(&watch, 30, piano: 0.5).showing, 0)
        // 歌曲中間偶爾有兩秒像鋼琴：不會出來。
        for _ in 0..<5 {
            XCTAssertEqual(run(&watch, 2, piano: 0.9).showing, 0)
            run(&watch, 6, piano: 0.1)
        }
        // 真的換成鋼琴：多確定一會才出來。
        run(&watch, 6, piano: 0.9)
        XCTAssertTrue(watch.isShowing)
        // 鼓和別的樂器進來了。
        run(&watch, 5, piano: 0.1)
        XCTAssertFalse(watch.isShowing)
    }

    func testChoosingAnotherThemeKeepsItAwayUntilThePianoStops() {
        var watch = PianoWatch()
        run(&watch, 4, piano: 0.9)
        XCTAssertTrue(watch.isShowing)
        watch.dismiss()
        XCTAssertEqual(run(&watch, 30, piano: 0.9).showing, 0)
        run(&watch, 8, piano: 0, silent: true)
        run(&watch, 4, piano: 0.9)
        XCTAssertTrue(watch.isShowing, "下一次彈琴又可以浮出來")
        // 沒有浮出來的時候換主題，不影響之後。
        var fresh = PianoWatch()
        fresh.dismiss()
        run(&fresh, 4, piano: 0.9)
        XCTAssertTrue(fresh.isShowing)
    }
}
