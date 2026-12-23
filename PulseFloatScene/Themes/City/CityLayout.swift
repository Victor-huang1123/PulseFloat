import Foundation
import simd

/// 天際線的一棟樓；長度單位是設計點（畫面高 155），x 從視窗左緣、高度從水面算起。
struct CityBuilding: Equatable {
    /// 屋頂形狀；數值與 `CityShaders` 的 ROOF_* 相同。
    enum Roof: Int { case flat = 0, setback, spire, slant, antenna, crown, landmark, quay }

    var x: Float
    var halfWidth: Float
    var height: Float
    /// 0 最遠、1 中景、2 前景。
    var layer: Int
    var roof: Roof
    /// 立面：0 格窗、1 直條帷幕、2 橫帶窗、3 稀疏的住宅。
    var facade: Int
    var seed: Float
    /// 轉角的位置（−1…1，相對於半寬），把立面分成受光與背光兩面。
    var corner: Float
    /// 對應的頻率位置 0…1。
    var band: Float
}

/// 固定亂數種子的天際線：同樣的寬度永遠得到同一座城市。
enum CityLayout {
    static let designHeight: Float = 155
    /// 水面在畫面高度的位置。
    static let waterline: Float = 0.80
    /// 地標在黃金比例的位置。
    static let landmark: Float = 0.618
    static let landmarkHeight: Float = 97

    /// 由遠到近排列，可以直接依序畫。
    static func make(width: Float) -> [CityBuilding] {
        var random = CityRandom(seed: 0x5EED_2027)
        var city: [CityBuilding] = []
        city.reserveCapacity(96)
        // 特別寬的視窗把樓放大，樓數才有上限。
        let grow = max(1, width / 1100)
        let tower = width * landmark
        var layer = 0
        while layer < 3 {
            var x: Float = -4 + Float(layer) * 3
            while x < width + 6 {
                let wide = random.next() < 0.22
                let base: Float = layer == 0 ? 4.6 : layer == 1 ? 5.4 : 6.6
                let full = (base + (wide ? 7 : 4.6) * random.next() + (wide ? 3 : 0)) * grow
                let center = x + full / 2
                let place = center / max(1, width)
                var height = envelope(place, layer: layer) * (0.70 + 0.46 * random.next())
                // 寬樓壓低，窄樓才是塔。
                if wide { height *= 0.72 }
                let slim = height / full
                let near = abs(center - tower) < 13 + full / 2
                // 地標兩側留白：近景不擋住塔身。
                if near { height = min(height, layer == 2 ? 13 : layer == 1 ? 25 : 36) }
                let pick = random.next(), style = random.next(), seed = random.next(), corner = random.next()
                let roof: CityBuilding.Roof = slim < 1.7 ? (pick < 0.6 ? .flat : .crown)
                    : pick < 0.24 ? .flat : pick < 0.48 ? .setback : pick < 0.60 ? .spire : pick < 0.72 ? .slant : pick < 0.86 ? .antenna : .crown
                city.append(CityBuilding(
                    x: center, halfWidth: full / 2, height: max(6, height), layer: layer, roof: roof,
                    facade: style < 0.42 ? 0 : style < 0.64 ? 1 : style < 0.82 ? 2 : 3, seed: seed,
                    corner: corner < 0.35 ? 1 : corner * 1.5 - 1.05, band: min(1, max(0, place))))
                x += full + (layer == 0 ? 2.2 + 6 * random.next() : layer == 1 ? 0.8 + 5 * random.next() * random.next() : 0.6 + 7 * random.next() * random.next()) * grow
            }
            if layer == 1 {
                city.append(CityBuilding(x: tower, halfWidth: 8.4, height: landmarkHeight, layer: 1, roof: .landmark, facade: 1, seed: 0.37,
                                         corner: 1, band: 0.1))
            }
            layer += 1
        }
        city.append(CityBuilding(x: width / 2, halfWidth: width / 2, height: 4, layer: 2, roof: .quay, facade: 0, seed: 0.5, corner: 1, band: 0.5))
        return city
    }

    /// 天際線的輪廓（設計點）：左側一座次要的商業區、中間的低谷、地標旁的主群，兩端沉到河岸。
    private static func envelope(_ x: Float, layer: Int) -> Float {
        func hump(_ center: Float, _ width: Float) -> Float { exp(-pow((x - center) / width, 2)) }
        let mass = 0.86 * hump(0.23, 0.115) + 0.98 * hump(0.60, 0.115) + 0.62 * hump(0.79, 0.09) + 0.30 * hump(0.43, 0.10) + 0.26 * hump(0.93, 0.07)
        let shape = 0.24 + 0.80 * min(1, mass)
        let shore = min(1, 0.45 + min(x, 1 - x) * 5)
        return shape * shore * (layer == 0 ? 58 : layer == 1 ? 47 : 25)
    }
}

/// 可重現的亂數（splitmix64）。
struct CityRandom {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    /// 0..<1。
    mutating func next() -> Float {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Float(z >> 40) / Float(1 << 24)
    }

    mutating func next(_ range: ClosedRange<Float>) -> Float { range.lowerBound + (range.upperBound - range.lowerBound) * next() }
}
