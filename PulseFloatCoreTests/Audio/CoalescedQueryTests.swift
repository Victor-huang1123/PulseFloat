import PulseFloatCore
import XCTest

/// 背景查詢不能漏掉「開始播放」的通知，停止後遲到的結果也不能再把擷取接上。
final class CoalescedQueryTests: XCTestCase {
    func testRequestsDuringAQueryRunOnceMore() throws {
        var query = CoalescedQuery()
        let first = try XCTUnwrap(query.begin())
        XCTAssertNil(query.begin())
        XCTAssertNil(query.begin())
        assertCompletion(query.finish(first), isCurrent: true, runAgain: true)
        let second = try XCTUnwrap(query.begin())
        assertCompletion(query.finish(second), isCurrent: true, runAgain: false)
    }

    func testLateResultIsDroppedAfterStop() throws {
        var query = CoalescedQuery()
        let running = try XCTUnwrap(query.begin())
        XCTAssertNil(query.begin())
        query.invalidate()
        assertCompletion(query.finish(running), isCurrent: false, runAgain: false)
    }

    func testRestartDropsTheOldResultButStillQueriesAgain() throws {
        var query = CoalescedQuery()
        let old = try XCTUnwrap(query.begin())
        query.invalidate()
        XCTAssertNil(query.begin())
        assertCompletion(query.finish(old), isCurrent: false, runAgain: true)
        let new = try XCTUnwrap(query.begin())
        assertCompletion(query.finish(new), isCurrent: true, runAgain: false)
    }

    private func assertCompletion(_ completion: CoalescedQuery.Completion, isCurrent: Bool, runAgain: Bool, line: UInt = #line) {
        XCTAssertEqual(completion.isCurrent, isCurrent, line: line)
        XCTAssertEqual(completion.runAgain, runAgain, line: line)
    }
}
