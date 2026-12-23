import PulseFloatCore
import Foundation
import simd

/// 一盞燈；與 MSL 的 `Lamp` 逐位元相同。座標以窗高為 1（x 0...寬高比，y 向下）。
struct RainLamp: BitwiseCopyable {
    enum Kind: Float { case spectrum = 0, street = 1, car = 2 }

    /// x、y、失焦時的半徑、對焦時的半徑。
    var place: SIMD4<Float>
    /// 線性 RGB、點亮門檻（頻譜柱裡的高度 0...1）。
    var color: SIMD4<Float>
    /// 柱、街燈或車的編號，種類，亂數，亮度。
    var info: SIMD4<Float>
}

/// 玻璃外面的街道：燈的位置只在寬高比、柱數或配色改變時重排，亮度由每幀的 uniform 決定。
struct RainStreet {
    static let columns = 24
    static let ground: Float = 0.77
    /// 頻譜柱從地面往上的高度。
    static let rise: Float = 0.66
    static let streetLamps = 4
    static let cars = 4
    /// 街燈的位置：x（佔寬度的比例）、y、失焦半徑；近大遠小。
    static let spots: [SIMD3<Float>] = [[0.105, 0.36, 0.150], [0.345, 0.245, 0.105], [0.665, 0.33, 0.165], [0.905, 0.21, 0.120]]

    private(set) var lamps: [RainLamp] = []
    /// 線性的配色與暖光。
    private(set) var colors = (SIMD3<Float>.zero, SIMD3<Float>.zero, SIMD3<Float>.zero)
    private(set) var warm = SIMD3<Float>.zero
    private(set) var night = SIMD3<Float>.zero

    mutating func recolor(_ id: PaletteID) {
        let tones = luminous(id, saturation: 0.62, boost: 0.40, light: 0.86)
        colors = (Self.linear(tones.0), Self.linear(tones.1), Self.linear(tones.2))
        let neutral = id == .mono || id == .graphite || id == .lab
        warm = Self.linear(neutral ? SIMD3(1, 0.84, 0.66) : SIMD3(1, 0.64, 0.27))
        let tint = colors.1 / max(1e-3, colors.1.max())
        night = neutral ? tint * 0.012 : simd_mix(tint, SIMD3(0.25, 0.45, 1), SIMD3(repeating: 0.45)) * 0.014
    }

    /// 重新排燈。冷色的窗光裡混進約兩成的暖光，前景是幾盞大而柔的街燈。
    mutating func layout(aspect: Float) {
        var random = RainRandom(state: 0x51F3_9A07)
        lamps.removeAll(keepingCapacity: true)
        let pitch = aspect / Float(Self.columns)
        let size = min(pitch, 0.15)
        var column = 0
        while column < Self.columns {
            let t = (Float(column) + 0.5) / Float(Self.columns)
            let base = t < 0.5 ? simd_mix(colors.0, colors.1, SIMD3(repeating: t * 2))
                : simd_mix(colors.1, colors.2, SIMD3(repeating: t * 2 - 1))
            var y: Float = 0.02 + 0.03 * random.next()
            while y < 1 {
                let isWarm = random.next() > 0.80
                let color = isWarm ? simd_mix(warm, base, SIMD3(repeating: 0.15)) : base
                let radius = size * (0.34 + 0.30 * random.next() * random.next() + (random.next() > 0.86 ? 0.14 : 0))
                let x = (Float(column) + 0.5) * pitch + (random.next() - 0.5) * pitch * 0.42
                lamps.append(RainLamp(place: SIMD4(x, Self.ground - 0.02 - y * Self.rise, radius, 0.0055),
                                      color: SIMD4(color, y),
                                      info: SIMD4(Float(column), RainLamp.Kind.spectrum.rawValue, random.next(), 0.55 + 0.75 * random.next())))
                y += 0.085 + 0.045 * random.next()
            }
            column += 1
        }
        var i = 0
        while i < Self.spots.count {
            let spot = Self.spots[i]
            lamps.append(RainLamp(place: SIMD4(spot.x * aspect, spot.y, spot.z, 0.017), color: SIMD4(warm, 0),
                                  info: SIMD4(Float(i), RainLamp.Kind.street.rawValue, random.next(), 1)))
            i += 1
        }
        i = 0
        while i < Self.cars {
            // 往右的車看到尾燈，往左的車看到頭燈；每輛車兩盞。
            let tail = i % 2 == 0
            let color = tail ? SIMD3<Float>(1, 0.035, 0.02) : simd_mix(warm, SIMD3(1, 0.92, 0.8), SIMD3(repeating: 0.6))
            var side: Float = -1
            while side < 2 {
                lamps.append(RainLamp(place: SIMD4(side * 0.026, Self.ground + (tail ? 0.075 : 0.035), 0.055, 0.0085), color: SIMD4(color, 0),
                                      info: SIMD4(Float(i), RainLamp.Kind.car.rawValue, random.next(), tail ? 0.9 : 1.1)))
                side += 2
            }
            i += 1
        }
    }

    private static func linear(_ c: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(linear(c.x), linear(c.y), linear(c.z))
    }

    private static func linear(_ c: Float) -> Float {
        c <= 0.04045 ? c / 12.92 : exp2(2.4 * log2((c + 0.055) / 1.055))
    }
}

/// 決定性亂數（xorshift）：同一串打擊每次都得到同樣的雨。
struct RainRandom {
    var state: UInt32

    mutating func next() -> Float {
        state ^= state << 13
        state ^= state >> 17
        state ^= state << 5
        return Float(state >> 8) / 16_777_216
    }

    mutating func next(_ range: ClosedRange<Float>) -> Float {
        range.lowerBound + (range.upperBound - range.lowerBound) * next()
    }
}
