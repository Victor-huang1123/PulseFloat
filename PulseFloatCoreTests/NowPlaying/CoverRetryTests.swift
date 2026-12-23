import PulseFloatCore
import XCTest

/// 封面載入失敗要再試，但不能同時載入兩次，也不能無止盡重試。
final class CoverRetryTests: XCTestCase {
    func testRetriesAfterTheDelayUntilTheLimit() {
        var retry = CoverRetry(maxAttempts: 3, delay: 15)
        XCTAssertFalse(retry.beginRetry(now: 100))
        retry.recordFailure(now: 100)
        XCTAssertFalse(retry.beginRetry(now: 114))
        XCTAssertTrue(retry.beginRetry(now: 115))
        // 載入中：不開始第二個
        XCTAssertFalse(retry.beginRetry(now: 200))
        retry.recordFailure(now: 200)
        XCTAssertTrue(retry.beginRetry(now: 215))
        retry.recordFailure(now: 220)
        XCTAssertFalse(retry.beginRetry(now: 1_000))
    }
}
