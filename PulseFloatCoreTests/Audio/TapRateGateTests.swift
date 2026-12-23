import PulseFloatCore
import XCTest

/// 同一個裝置改取樣率時要重建，但不能陷入重建迴圈。
final class TapRateGateTests: XCTestCase {
    func testRebuildsOnlyWhenTheRateReallyChanged() {
        var gate = TapRateGate()
        XCTAssertEqual(gate.evaluate(rate: 48_000), .none)
        gate.didBuild(rate: 48_000)
        XCTAssertEqual(gate.evaluate(rate: 48_000), .none)
        XCTAssertEqual(gate.evaluate(rate: 96_000), .rebuild)
        gate.didBuild(rate: 96_000)
        XCTAssertEqual(gate.evaluate(rate: 96_000), .none)
        // 來回切換每次都要重建
        XCTAssertEqual(gate.evaluate(rate: 48_000), .rebuild)
        gate.didBuild(rate: 48_000)
        XCTAssertEqual(gate.evaluate(rate: 96_000), .rebuild)
    }

    func testAdoptsTheRateWhenRebuildingDidNotHelp() {
        var gate = TapRateGate()
        gate.didBuild(rate: 48_000)
        XCTAssertEqual(gate.evaluate(rate: 44_100), .rebuild)
        gate.didBuild(rate: 48_000)
        XCTAssertEqual(gate.evaluate(rate: 44_100), .adopt)
        XCTAssertEqual(gate.evaluate(rate: 44_100), .none)
    }
}
