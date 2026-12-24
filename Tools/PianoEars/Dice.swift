import Foundation

/// 給定種子就能重現的亂數。
struct Dice {
    private var state: UInt64
    init(_ seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 &+ 0x1234_5678_9ABC_DEF1 }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
    mutating func range(_ a: Double, _ b: Double) -> Double { a + (b - a) * unit() }
    /// 對數均勻：時間、頻率、倍率這類量用。
    mutating func ratio(_ a: Double, _ b: Double) -> Double { a * pow(b / a, unit()) }
    mutating func gauss() -> Double { sqrt(-2 * log(max(1e-12, unit()))) * cos(2 * .pi * unit()) }
    mutating func chance(_ p: Double) -> Bool { unit() < p }
    mutating func int(_ a: Int, _ b: Int) -> Int { a + Int(next() % UInt64(b - a + 1)) }
    mutating func pick<T>(_ items: [T]) -> T { items[Int(next() % UInt64(items.count))] }
}

func amplitude(_ decibels: Double) -> Double { pow(10, decibels / 20) }
func decibels(_ power: Double) -> Double { 10 * log10(max(1e-16, power)) }
func hertz(_ key: Int) -> Double { 27.5 * pow(2, Double(key) / 12) }
