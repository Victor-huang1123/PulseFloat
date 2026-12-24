import Foundation
import simd

/// 跨年的無人機群：排成今年要倒數到的年份、mm:ss、最後十秒的巨大數字與新年快樂。
/// 每一架的位置只由倒數的秒數決定（彈簧式的起步、煞車與一點點過衝），睡眠醒來或時鐘被改都立刻是對的。
struct CityDrones {
    static let count = 640
    private static let perDigit = 150

    /// 隊形；`clock` 與 `giant` 的數字是還剩幾秒。
    enum Form: Equatable { case bank, small, clock(Int), giant(Int), tower, huge, words, scattered(above: Bool) }

    /// 一次換隊形：由哪裡到哪裡、開始後幾秒、快慢、亮度。
    struct Move { var from: Form, to: Form, t: Float, rate: Float, light: Float }

    /// 與 MSL 的 `CityDrone` 逐位元相同：現在與 1/50 秒前的位置（設計點）、顏色與亮度。
    struct Light: BitwiseCopyable { var place, color: SIMD4<Float> }

    private(set) var year: [SIMD2<Float>] = []
    private var words: [SIMD2<Float>] = [], colon: [SIMD2<Float>] = []
    private var digits: [[SIMD2<Float>]] = Array(repeating: [], count: 10)
    private var giants: [[SIMD2<Float>]] = Array(repeating: [], count: 11)
    private var step = 0

    var isReady: Bool { step > 12 }

    /// 準備一種隊形；每次最多幾毫秒，節日一開始就一幀做一種。全部好了回傳 true。
    mutating func prepare(year number: Int) -> Bool {
        guard !isReady else { return true }
        func points(_ text: String, _ face: GlyphPoints.Face, _ count: Int) -> [SIMD2<Float>] {
            let made = GlyphPoints.sample(text, face: face, count: count, even: true)
            return made.isEmpty ? [SIMD2<Float>](repeating: SIMD2(0, 0.5), count: count) : made
        }
        switch step {
        case 0: year = points(String(number), .digits, Self.count)
        case 1: words = Self.matched(points("新年快樂", .chinese, Self.count), to: year)
        case 2:
            colon = points(":", .digits, Self.count - 4 * Self.perDigit).map { ($0 - SIMD2(0, 0.5)) * 0.62 + SIMD2(0, 0.55) }
            var last = points("9", .digits, Self.perDigit), digit = 9
            while digit >= 0 {
                if digit < 9 { last = Self.matched(points(String(digit), .digits, Self.perDigit), to: last) }
                digits[digit] = last
                digit -= 1
            }
        default:
            // 10、9 … 1：每個數字都照上一個數字排好順序，多數無人機只飛一小段。
            let number = 13 - step, made = points(String(number), .digits, Self.count)
            giants[number] = number == 10 ? made : Self.matched(made, to: giants[number + 1])
        }
        step += 1
        return isReady
    }

    /// 重新排列 points，讓第 i 點離 reference 的第 i 點盡量近（反覆交換兩點，直到總距離不再變短）。
    static func matched(_ points: [SIMD2<Float>], to reference: [SIMD2<Float>]) -> [SIMD2<Float>] {
        guard points.count == reference.count else { return points }
        var result = points
        result.withUnsafeMutableBufferPointer { b in
            reference.withUnsafeBufferPointer { a in
                var pass = 0, moved = true
                while pass < 5, moved {
                    moved = false
                    var i = 0
                    while i < a.count {
                        var k = i + 1
                        while k < a.count {
                            // |a−b|² 的總和變小，等於這個內積小於 0。
                            if simd_dot(a[i] - a[k], b[i] - b[k]) < 0 { b.swapAt(i, k); moved = true }
                            k += 1
                        }
                        i += 1
                    }
                    pass += 1
                }
            }
        }
        return result
    }

    // MARK: - 時間表

    /// 倒數 countdown 秒時正在做的動作；天上沒有無人機時為 nil。
    static func move(_ countdown: Double, calm: Bool) -> Move? {
        let c = Float(countdown)
        if c > 43_200 { return nil }
        if c > 3_600 { return Move(from: .bank, to: .small, t: Float(43_200 - countdown), rate: 0.42, light: 0.36) }
        if c > 0.42 || (calm && c > 0) {
            let n = Int(countdown.rounded(.up)), t = Float(Double(n) - countdown)
            if n > 10 { return Move(from: n == 3_600 ? .small : .clock(n + 1), to: .clock(n), t: t, rate: 1.5, light: 0.70) }
            return Move(from: n == 10 ? .clock(11) : .giant(n + 1), to: .giant(n), t: t, rate: 1, light: 1)
        }
        // 最後半秒：「1」俯衝進塔底，點燃引信；午夜後的餘光交給第一批彗星。
        if !calm, c > -0.6 { return Move(from: .giant(1), to: .tower, t: 0.42 - c, rate: 1.7, light: 1 - CityShow.smooth(0.22, 1.02, 0.42 - c)) }
        let t = -c
        if calm {
            if t < 24 { return Move(from: .giant(1), to: .huge, t: t, rate: 1, light: 1) }
            return t < 62 ? Move(from: .huge, to: .words, t: t - 24, rate: 1, light: 1 - CityShow.smooth(59, 62, t)) : nil
        }
        func stage(_ form: Form, _ start: Float, _ end: Float) -> Move? {
            if t < start || t > end + 2.4 { return nil }
            if t < end { return Move(from: .bank, to: form, t: t - start, rate: 0.40, light: CityShow.smooth(0, 0.7, t - start)) }
            return Move(from: form, to: .scattered(above: form == .huge), t: t - end, rate: 0.30, light: 1 - CityShow.smooth(0.3, 2.3, t - end))
        }
        return stage(.huge, CityShow.yearAt, 31.4) ?? stage(.words, CityShow.wordsAt, 56.6)
    }

    /// 動作做完了（可以靜止）。
    static func hasSettled(_ move: Move) -> Bool { move.t * move.rate > 1.02 }

    /// 起步平順、略微過衝再停下的彈簧；0.75 秒後與終點的差距看不出來。
    static func spring(_ t: Float) -> Float {
        guard t > 0 else { return 0 }
        let w: Float = 10.4, a: Float = 9.6
        return 1 - exp(-a * t) * (cos(w * t) + a / w * sin(w * t))
    }

    // MARK: - 位置

    /// 某一架在隊形裡的位置（設計點）。size 是畫面、ground 是水面。
    func target(_ form: Form, _ i: Int, size: SIMD2<Float>, ground: Float) -> SIMD2<Float> {
        let fit = min(1.12, size.x / 402), seed = SnowLayout.hash(i, 51), other = SnowLayout.hash(i, 52), tower = size.x * CityLayout.landmark
        func place(_ points: [SIMD2<Float>], _ index: Int, _ centre: SIMD2<Float>, _ height: Float) -> SIMD2<Float> {
            index < points.count ? centre + SIMD2(points[index].x, points[index].y - 0.5) * height : centre
        }
        switch form {
        case .bank: return SIMD2(size.x * (0.05 + 0.56 * seed), ground - 3 - 6 * other)
        case .tower: return SIMD2(tower + (seed - 0.5) * 7, ground - 2 - 20 * other * other)
        case .small: return place(year, i, SIMD2(size.x * 0.315, ground - 97), 15 * fit)
        case .huge: return place(year, i, SIMD2(size.x * 0.305, ground - 76), 64 * fit)
        case .words: return place(words, i, SIMD2(size.x * 0.295, ground - 78), 46 * fit)
        case .giant(let n): return place(giants[min(10, max(1, n))], i, SIMD2(size.x * 0.345, ground - 64), 98 * fit)
        case .scattered(let above):
            let from = target(above ? .huge : .words, i, size: size, ground: ground), centre = SIMD2(size.x * 0.315, ground - 60)
            return from + (from - centre) * SIMD2(0.75, 0.9) + SIMD2((seed - 0.5) * 60, -14 - 46 * other)
        case .clock(let left):
            let centre = SIMD2(size.x * 0.315, ground - 88), height = 31 * fit, slot = i / Self.perDigit
            guard slot < 4 else { return place(colon, i - 4 * Self.perDigit, centre, height) }
            let minutes = min(99, left / 60), seconds = left % 60
            let digit = slot == 0 ? minutes / 10 : slot == 1 ? minutes % 10 : slot == 2 ? seconds / 10 : seconds % 10
            let shift: Float = slot == 0 ? -1.62 : slot == 1 ? -0.74 : slot == 2 ? 0.74 : 1.62
            return place(digits[digit], i % Self.perDigit, centre + SIMD2(shift * height, 0), height)
        }
    }

    /// 某一架在動作中 t 秒時的位置：每架晚一點點出發，沿著微微外彎的弧線飛。
    func position(_ i: Int, _ move: Move, at t: Float, size: SIMD2<Float>, ground: Float) -> SIMD2<Float> {
        let a = target(move.from, i, size: size, ground: ground), b = target(move.to, i, size: size, ground: ground)
        let seed = SnowLayout.hash(i, 53), way = b - a
        let e = Self.spring(t * move.rate - 0.13 * seed - 0.07 * min(1, max(0, a.x / max(1, size.x))))
        let bend = sin(.pi * min(1, max(0, e))) * 0.20 * (SnowLayout.hash(i, 54) - 0.5)
        return a + way * e + SIMD2(-way.y, way.x) * bend
    }

    /// 這一刻所有的燈。colors 由左到右漸層；hover 是跟著音樂起伏的幅度（設計點），pulse 是大鼓的亮度。
    func fill(_ list: inout [Light], move: Move, calm: Bool, size: SIMD2<Float>, ground: Float, colors: (SIMD3<Float>, SIMD3<Float>), hover: Float, pulse: Float, beat: BeatField) {
        list.removeAll(keepingCapacity: true)
        // 減少動態效果：不飛，舊的隊形淡出、新的淡入。
        let swap = min(1, max(0, move.t / 0.5)), still = swap < 0.5 ? move.from : move.to
        let light = move.light * (1 + 0.45 * pulse) * (calm ? abs(2 * swap - 1) : 1)
        var i = 0
        while i < Self.count {
            var now = calm ? target(still, i, size: size, ground: ground) : position(i, move, at: move.t, size: size, ground: ground)
            var before = calm ? now : position(i, move, at: move.t - 0.02, size: size, ground: ground)
            if hover > 0 {
                let sway = SIMD2(beat.wave(1.7, Double(now.y) * 0.09), beat.wave(2.3, Double(now.x) * 0.06)) * hover
                now += sway
                before += sway
            }
            let tone = simd_mix(colors.0, colors.1, SIMD3(repeating: min(1, max(0, (now.x / max(1, size.x) - 0.12) / 0.42))))
            list.append(Light(place: SIMD4(now.x, now.y, before.x, before.y), color: SIMD4(tone, light * (0.80 + 0.35 * SnowLayout.hash(i, 55)))))
            i += 1
        }
    }
}
