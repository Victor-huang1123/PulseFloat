import PulseFloatCore
import XCTest

/// 節日的邊界：每一天的第一秒與最後一秒、不同時區、使用者用民國曆、時鐘在日子中間被改掉。
final class OccasionTests: XCTestCase {
    private func calendar(_ zone: String, _ identifier: Calendar.Identifier = .gregorian) throws -> Calendar {
        var calendar = Calendar(identifier: identifier)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
        return calendar
    }

    private func date(_ text: String, _ zone: String) throws -> Date {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Calendar(identifier: .gregorian)
        format.timeZone = TimeZone(identifier: zone)
        format.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return try XCTUnwrap(format.date(from: text))
    }

    func testBordersOfTheDaysInEveryTimeZone() throws {
        for zone in ["Asia/Taipei", "America/Los_Angeles", "Pacific/Kiritimati", "Asia/Kathmandu", "UTC"] {
            for identifier in [Calendar.Identifier.gregorian, .republicOfChina, .buddhist] {
                let calendar = try calendar(zone, identifier)
                func occasion(_ text: String) throws -> Occasion? { Occasion.at(try date(text, zone), calendar: calendar) }
                XCTAssertNil(try occasion("2026-12-23 23:59:59"))
                XCTAssertEqual(try occasion("2026-12-24 00:00:00"), .christmas)
                XCTAssertEqual(try occasion("2026-12-25 23:59:59"), .christmas)
                XCTAssertNil(try occasion("2026-12-26 00:00:00"))
                XCTAssertNil(try occasion("2026-12-30 23:59:59"))
                XCTAssertEqual(try occasion("2026-12-31 00:00:00"), .newYear(year: 2027, countdown: 86_400))
                XCTAssertEqual(try occasion("2026-12-31 23:59:59"), .newYear(year: 2027, countdown: 1))
                XCTAssertEqual(try occasion("2027-01-01 00:00:00"), .newYear(year: 2027, countdown: 0))
                XCTAssertEqual(try occasion("2027-01-01 23:59:59"), .newYear(year: 2027, countdown: -86_399))
                XCTAssertNil(try occasion("2027-01-02 00:00:00"))
            }
        }
    }

    /// 同一個 `OccasionClock` 一路問下去：倒數跨過午夜是連續的，跳到別的日子、換時區都立刻跟上。
    func testOneClockFollowsMidnightJumpsAndTimeZones() throws {
        let taipei = try calendar("Asia/Taipei"), midnight = try date("2027-01-01 00:00:00", "Asia/Taipei")
        var clock = OccasionClock(), offset = -0.25
        while offset <= 0.25 {
            guard case .newYear(2027, let countdown) = clock.occasion(at: midnight + offset, calendar: taipei) else { return XCTFail("午夜前後都是跨年") }
            XCTAssertEqual(countdown, -offset, accuracy: 1e-6)
            offset += 1.0 / 60
        }
        XCTAssertNil(clock.occasion(at: midnight + 200_000, calendar: taipei), "睡到 1 月 3 日才醒來")
        XCTAssertEqual(clock.occasion(at: midnight - 7 * 86_400, calendar: taipei), .christmas, "把時鐘往回調")
        XCTAssertNotNil(clock.occasion(at: midnight + 3_600, calendar: taipei))
        // 台北已經是元旦，倫敦還在倒數。
        XCTAssertEqual(clock.occasion(at: midnight + 3_600, calendar: try calendar("Europe/London")), .newYear(year: 2027, countdown: 7 * 3_600))
    }

    func testMenuNotes() throws {
        let taipei = try calendar("Asia/Taipei")
        func note(_ text: String) throws -> String? {
            Occasion.note(at: try date(text, "Asia/Taipei"), calendar: taipei).map { "\($0.theme.rawValue) \($0.text)" }
        }
        XCTAssertEqual(try note("2026-12-24 20:00:00"), "snow 聖誕夜")
        XCTAssertEqual(try note("2026-12-25 00:00:00"), "snow 聖誕節")
        XCTAssertEqual(try note("2026-12-31 23:59:59"), "city 跨年倒數")
        XCTAssertEqual(try note("2027-01-01 00:00:00"), "city 新年")
        XCTAssertNil(try note("2026-12-26 12:00:00"))
    }
}
