import Foundation
import simd

/// 午夜的 72 秒：什麼時候、在哪裡、放什麼。整張時間表在建立時排好，之後只由午夜後的秒數查詢。
///
/// 0 河岸齊發、塔身由下往上螺旋噴發；3.3 皇冠、全城亮燈、三朵巨菊；熱鬧；14 安靜的金柳與年份；27 棕櫚與分裂花；
/// 40 塔身的金雨、銀色閃星與「新年快樂」；52 終場連發；63 五朵巨柳垂到水面，煙散去，回到平常的夜景。
struct CityShow {
    /// 施放的種類：空中的花，或由 shader 解析計算的一組火花。數值 1... 與 MSL 的 city_show_vertex 相同。
    enum Effect: Equatable {
        case flower(CityFireworks.Kind)
        case banks, wings, crown, rain, strobe

        var group: Float {
            switch self {
            case .flower: 0
            case .banks: 1
            case .wings: 2
            case .crown: 3
            case .rain: 4
            case .strobe: 5
            }
        }
    }

    struct Cue {
        var at: Float
        var effect: Effect
        /// 寬度的比例；水面以上的高度（設計點）；半徑。河岸的一組：x 是點燃的順序（0 由左、1 由右、2 由塔往外、3 往內）。
        var x: Float, height: Float, radius: Float
        var life: Float
        /// 0...2 是配色，3 金、4 銀。
        var tone: Int, second: Int
        var seed: Float
        var strength: Float = 1
        /// 有升空的光跡。
        var hasTail: Bool { if case .flower(let kind) = effect { kind != .crackle } else { false } }
    }

    /// 塔身的火光爬到頂的秒數、全城亮燈的時刻、最後完全結束的時刻。
    static let climb: Float = 2.6, relight: Float = 3.3, end: Float = 72.5
    static let yearAt: Float = 14.4, wordsAt: Float = 40.6
    /// 開花之前多久離開地面。
    static let rise: Float = 1.05

    let cues: [Cue]

    init() {
        var random = CityRandom(seed: 0x2027_0101)
        var cues: [Cue] = []
        func flower(_ at: Float, _ kind: CityFireworks.Kind, _ x: Float, _ height: Float, _ radius: Float, _ tone: Int, _ second: Int = 3, life: Float = 2.1) {
            cues.append(Cue(at: at, effect: .flower(kind), x: x, height: height, radius: radius, life: life, tone: tone, second: second, seed: random.next()))
        }
        func group(_ at: Float, _ effect: Effect, x: Float = 0.5, height: Float = 0, radius: Float, life: Float, _ tone: Int, _ second: Int = 3) {
            cues.append(Cue(at: at, effect: effect, x: x, height: height, radius: radius, life: life, tone: tone, second: second, seed: random.next()))
        }
        // 一、零點那一刻河岸由塔腳往兩側點燃，火光爬到塔頂時皇冠噴發、第一片天空。
        group(0.0, .banks, x: 2, radius: 88, life: 3.0, 3, 4)
        group(3.1, .crown, radius: 74, life: 3.6, 3, 4)
        flower(3.75, .chrysanthemum, 0.17, 84, 52, 3, 4, life: 2.7)
        flower(4.05, .chrysanthemum, 0.86, 86, 54, 1, 3, life: 2.7)
        flower(4.40, .chrysanthemum, 0.40, 92, 46, 2, 3, life: 2.6)
        // 二、熱鬧：左右呼應。
        let first: [CityFireworks.Kind] = [.peony, .ring, .chrysanthemum, .crossette, .peony, .chrysanthemum, .palm, .ring]
        var t: Float = 5.7, i = 0
        while t < 13.4 {
            let side = i % 2 == 0, inner = Float(i % 4) / 3
            flower(t, first[i % first.count], side ? 0.10 + 0.30 * inner : 0.92 - 0.20 * inner, 70 + 28 * random.next(), 28 + 13 * random.next(), i % 3, (i + 1) % 3)
            t += i % 4 == 3 ? 0.78 : 0.42
            i += 1
        }
        group(5.4, .banks, x: 2, radius: 92, life: 3.0, 3, 1)
        group(8.2, .banks, x: 0, radius: 84, life: 3.0, 1, 2)
        group(10.6, .banks, x: 1, radius: 84, life: 3.0, 2, 1)
        group(7.2, .wings, radius: 62, life: 1.9, 3, 1)
        group(9.6, .wings, radius: 62, life: 1.9, 1, 3)
        group(12.6, .wings, radius: 74, life: 1.9, 3, 3)
        // 三、安靜：右邊幾朵慢慢垂下的金柳，左邊留給年份。
        flower(15.6, .willow, 0.86, 88, 52, 3, 3, life: 4.0)
        flower(18.8, .willow, 0.735, 96, 46, 3, 3, life: 3.9)
        flower(22.0, .willow, 0.91, 82, 54, 3, 3, life: 4.0)
        for (at, x) in [(17.4, 0.80), (20.4, 0.90), (21.2, 0.70), (24.0, 0.78), (24.8, 0.88), (25.5, 0.72)] as [(Float, Float)] {
            flower(at, .crackle, x, 60 + 34 * random.next(), 10, 4, 4, life: 0.8)
        }
        // 四、棕櫚與分裂花，兩側對稱，河岸追逐。
        t = 29.2
        i = 0
        while t < 39.6 {
            let kind: CityFireworks.Kind = i % 3 == 0 ? .palm : i % 3 == 1 ? .crossette : .chrysanthemum, x = 0.08 + 0.30 * random.next(), high = 72 + 26 * random.next()
            flower(t, kind, x, high, 38 + 10 * random.next(), i % 3 == 0 ? 3 : (i + 1) % 3, i % 3)
            flower(t + 0.10, kind, min(0.95, 1.08 - x), high - 4, 38 + 9 * random.next(), i % 3 == 0 ? 3 : (i + 2) % 3, 3)
            t += 0.98 - 0.035 * Float(i)
            i += 1
        }
        group(28.0, .banks, x: 0, radius: 96, life: 3.0, 0, 3)
        group(30.2, .banks, x: 1, radius: 96, life: 3.0, 2, 3)
        group(33.0, .banks, x: 3, radius: 100, life: 3.0, 1, 3)
        group(36.4, .banks, x: 2, radius: 104, life: 3.0, 3, 2)
        for (at, tone) in [(31.6, 1), (34.8, 2), (38.2, 3)] as [(Float, Int)] { group(at, .wings, radius: 68, life: 1.9, tone, 3) }
        // 五、塔身披上金雨，天上只有銀色的閃星。
        group(40.0, .rain, radius: 34, life: 11.5, 3, 3)
        for (at, x, high) in [(41.8, 0.85, 82), (44.4, 0.74, 92), (47.0, 0.91, 76), (49.4, 0.80, 90)] as [(Float, Float, Float)] {
            group(at, .strobe, x: x, height: high, radius: 32, life: 3.8, 4, 1)
        }
        // 六、終場：越來越密。
        t = 52.4
        i = 0
        let last: [CityFireworks.Kind] = [.chrysanthemum, .peony, .palm, .chrysanthemum, .ring, .crossette]
        while t < 62.4 {
            let x = (Float(i) * 0.618 + 0.13).truncatingRemainder(dividingBy: 1)
            flower(t, last[i % last.count], 0.07 + 0.87 * x, 66 + 32 * random.next(), 38 + 16 * random.next(), i % 4 == 3 ? 3 : i % 3, (i + 1) % 3)
            t += max(0.17, 0.46 - 0.011 * Float(i))
            i += 1
        }
        group(54.4, .crown, radius: 70, life: 8.2, 4, 3)
        for (k, at) in ([52.0, 54.6, 57.0, 59.0, 60.6, 62.0] as [Float]).enumerated() {
            group(at, .banks, x: Float(k % 4), radius: 92 + 3 * Float(k), life: 3.0, k % 3, 3)
            group(at + 0.9, .wings, radius: 64 + 3 * Float(k), life: 1.9, k % 2 == 0 ? 3 : 1, 3)
        }
        group(63.0, .crown, radius: 88, life: 4.4, 3, 3)
        for (k, x) in ([0.50, 0.30, 0.72, 0.11, 0.90] as [Float]).enumerated() {
            flower(63.3 + 0.16 * Float(k), .willow, x, 88 - 4 * Float(k % 2), 58, 3, 3, life: 5.2)
        }
        self.cues = cues.sorted { $0.at < $1.at }
    }

    // MARK: - 燈光

    /// 倒數 countdown 秒時城市熄燈的程度：最後十秒一區一區暗下來，直到塔頂噴發。
    static func dark(_ countdown: Float) -> Float {
        countdown > 0 ? min(1, max(0, (10.2 - countdown) / 9.0)) : -countdown < relight ? 1 : 0
    }

    /// 塔身點亮的高度 0...1（午夜後 t 秒）。
    static func burning(_ t: Float) -> Float { t < climb ? pow(max(0, t) / climb, 1 / 0.70) : 1 }

    static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }
}
