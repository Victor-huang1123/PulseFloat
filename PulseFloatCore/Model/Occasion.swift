import Foundation

/// 主題會認得的節日。純值型別：日期與曆法都由呼叫端給，主題自己從不讀時鐘。
public enum Occasion: Equatable, Sendable {
    /// 12 月 24 日 00:00 到 12 月 25 日結束。
    case christmas
    /// 12 月 31 日 00:00 到 1 月 1 日結束。`year` 是新的那一年，`countdown` 是距離跨年午夜的秒數（過了之後是負的）。
    case newYear(year: Int, countdown: Double)

    /// date 在 calendar 的時區裡是不是節日；一律以西曆計算（使用者的系統曆法可能是民國或佛曆）。
    public static func at(_ date: Date, calendar: Calendar) -> Occasion? {
        var clock = OccasionClock()
        return clock.occasion(at: date, calendar: calendar)
    }

    /// 選單裡寫在主題名稱後面的小字；平常的日子為 nil。
    public static func note(at date: Date, calendar: Calendar) -> (theme: ThemeID, text: String)? {
        switch at(date, calendar: calendar) {
        case .christmas: (.snow, OccasionClock.gregorian(calendar).component(.day, from: date) == 24 ? "聖誕夜" : "聖誕節")
        case .newYear(_, let countdown): (.city, countdown > 0 ? "跨年倒數" : "新年")
        case nil: nil
        }
    }

    /// 同一個節日（不比較倒數的秒數）。
    public func isSameDay(as other: Occasion?) -> Bool {
        switch (self, other) {
        case (.christmas, .christmas): true
        case (.newYear(let a, _), .newYear(let b, _)): a == b
        default: false
        }
    }
}

/// 每一幀都能問的 `Occasion`：一天只算一次日期，之後只比較數字。
/// 換日、睡眠醒來、使用者改時間或換時區（與 UTC 的時差改變）都會自動重算。
public struct OccasionClock: Sendable {
    private enum Kind: Sendable { case none, christmas, newYear(year: Int, midnight: Double) }

    private var kind = Kind.none
    /// 目前這個答案適用的一天（`timeIntervalSinceReferenceDate`），一開始是空的。
    private var day: Range<Double> = 0..<0
    private var offset = 0

    public init() {}

    /// date 當下的節日；平常的日子為 nil。
    public mutating func occasion(at date: Date, calendar: Calendar) -> Occasion? {
        let now = date.timeIntervalSinceReferenceDate, shift = calendar.timeZone.secondsFromGMT(for: date)
        if !day.contains(now) || shift != offset {
            offset = shift
            refresh(date, Self.gregorian(calendar))
        }
        return switch kind {
        case .none: nil
        case .christmas: .christmas
        case .newYear(let year, let midnight): .newYear(year: year, countdown: midnight - now)
        }
    }

    private mutating func refresh(_ date: Date, _ calendar: Calendar) {
        let start = calendar.startOfDay(for: date), end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        day = start.timeIntervalSinceReferenceDate..<max(start.timeIntervalSinceReferenceDate, end.timeIntervalSinceReferenceDate)
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        kind = switch (parts.month, parts.day) {
        case (12, 24), (12, 25): .christmas
        case (12, 31): .newYear(year: (parts.year ?? 0) + 1, midnight: end.timeIntervalSinceReferenceDate)
        case (1, 1): .newYear(year: parts.year ?? 0, midnight: start.timeIntervalSinceReferenceDate)
        default: .none
        }
    }

    static func gregorian(_ calendar: Calendar) -> Calendar {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        return gregorian
    }
}
