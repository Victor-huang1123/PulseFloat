import Foundation
import PulseFloatCore

/// `--occasion christmas` 或 `--occasion newyear:<第一格在午夜前幾秒>`（可以是負的：午夜之後）；其他寫法直接結束。
private let start: (kind: Substring, seconds: Double)? = option("--occasion").map { text in
    let parts = text.split(separator: ":")
    let seconds = parts.count > 1 ? Double(parts[1]) : 0
    guard let kind = parts.first, kind == "christmas" || kind == "newyear", let seconds else {
        print("--occasion christmas 或 --occasion newyear:<午夜前秒數>"); exit(2)
    }
    return (kind, seconds)
}
/// 倒數要寫的新年：半年內的下一個元旦。
private let newYear = Calendar(identifier: .gregorian).component(.year, from: Date(timeIntervalSinceNow: 183 * 86_400))

/// 第一格之後 elapsed 秒（暖身時是負的）的節日；沒有 `--occasion` 時為 nil。
@MainActor
func occasion(_ elapsed: Double) -> Occasion? {
    start.map { $0.kind == "christmas" ? .christmas : .newYear(year: newYear, countdown: $0.seconds - elapsed) }
}
