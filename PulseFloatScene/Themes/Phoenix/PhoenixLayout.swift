import Foundation
import simd

/// 一根羽毛每幀的狀態，與 MSL 的 `PhoenixFeather` 逐位元相同。座標以視窗高為 1、原點在中央、y 向上。
struct PhoenixFeather: BitwiseCopyable {
    /// xy 羽根、z 方向（弧度）、w 長度。
    var spine: SIMD4<Float> = .zero
    /// x 半寬、y 沿羽軸的彎曲（弧度）、z 末端的捲曲、w 被鄰羽蓋住的一側（±1）。
    var form: SIMD4<Float> = .zero
    /// x 發熱、y 由羽根往外亮到哪裡、z 末端火舌的長度（以羽毛長為 1）、w 燒成炭的程度。
    var fire: SIMD4<Float> = .zero
    /// x 種類、y 種子、z 底色的明暗、w 不透明度。
    var look: SIMD4<Float> = .zero
}

/// 鳳凰的羽毛清單：由後往前的繪圖順序，左翼尖到右翼尖是低頻到高頻。
enum PhoenixLayout {
    enum Kind: Float { case flight = 0, covert, streamer, scale, crest, flesh, yolk, tail }

    struct Spec {
        var kind: Kind
        /// 翼的左右（−1 左、+1 右）；身體為 0。
        var side: Float = 0
        /// 翼：由肩 0 到掌端 1；身體：由尾 0 到頭 1；尾羽與冠羽：由中央往外 0...1。
        var along: Float = 0
        /// 翼：往前緣偏移；身體：橫向 −1...1。
        var offset: Float = 0
        var length: Float
        var width: Float
        /// 相對於那個位置基本方向的偏角與彎曲。
        var turn: Float = 0
        var bend: Float = 0
        var curl: Float = 0
        var shade: Float = 1
        /// 對應的頻率位置 0...1；身體取整體響度，為 −1。
        var band: Float = -1
        /// 飛羽與尾羽在重生時像流星一樣飛回來；其餘跟著身體一起出現。
        var isMeteor = false
    }

    static let perWing = 28
    static let flights = perWing * 2
    static let specs: [Spec] = make()
    /// 左翼第一根飛羽的位置；高頻的火花由左翼的羽尖彈出，右翼用鏡射。
    static let firstFlight = specs.firstIndex { $0.kind == .flight } ?? 0
    /// 右翼第一根飛羽。
    static let firstRight = specs.firstIndex { $0.kind == .flight && $0.side > 0 } ?? 0
    /// 巨翼用到的羽毛（飛羽與大覆羽），由後往前。
    static let giants: [Int] = specs.indices.filter { specs[$0].kind == .flight || (specs[$0].kind == .covert && specs[$0].length > 0.15 && specs[$0].side != 0) }

    static func hash(_ index: Int, _ salt: Int) -> Float {
        let value = sin(Double(index) * 12.9898 + Double(salt) * 78.233) * 43_758.5453
        return Float(value - value.rounded(.down))
    }

    private static func make() -> [Spec] {
        var list: [Spec] = [Spec(kind: .yolk, length: 0.46, width: 0.2)]
        tail(&list)
        for side: Float in [-1, 1] { wing(side, &list) }
        body(&list)
        return list
    }

    private static func tail(_ list: inout [Spec]) {
        // 長帶由外往內畫；外側的弧掃到畫面兩端，中央一條垂直落下。
        let lengths: [Float] = [1.12, 0.80, 0.50], starts: [Float] = [-0.60, -0.92, -1.20], bends: [Float] = [0.72, 1.04, 1.20]
        for index in 0..<3 {
            for side: Float in [-1, 1] {
                let uneven: Float = side < 0 ? 1 : 0.93
                list.append(Spec(kind: .streamer, side: side, along: 1 - Float(index) / 3, length: lengths[index] * uneven, width: 0.034,
                                 turn: starts[index], bend: bends[index], curl: 0.55 + 0.1 * Float(index), shade: 0.95, isMeteor: true))
            }
        }
        list.append(Spec(kind: .streamer, side: 1, along: 0, length: 0.20, width: 0.030, turn: -1.62, bend: 0.12, curl: 0.35, isMeteor: true))
        // 尾羽的扇面與尾上覆羽，蓋住長帶的根部。
        let rows: [(count: Int, length: Float, spread: Float, shade: Float)] = [(11, 0.205, 1.05, 0.66), (9, 0.150, 0.80, 0.80), (7, 0.105, 0.55, 0.95)]
        for (row, values) in rows.enumerated() {
            for index in 0..<values.count {
                // 由兩側往中央疊，中央的一根在最上面。
                let step = Float(index / 2) / Float(values.count / 2), side: Float = index % 2 == 0 ? -1 : 1
                let x = side * (1 - step), length = values.length * (1 - 0.22 * abs(x))
                list.append(Spec(kind: .tail, along: 0.05 + 0.06 * Float(row), offset: x * 0.8, length: length, width: 0.0165,
                                 turn: x * values.spread, bend: x * 0.35, shade: values.shade))
            }
        }
    }

    private static func wing(_ side: Float, _ list: inout [Spec]) {
        // 由翼尖往身體：內側的羽毛疊在外側的上面。
        for index in 0..<perWing {
            let out = Float(index) / Float(perWing - 1)
            let band = side < 0 ? 0.5 * (Float(index) + 0.5) / Float(perWing) : 1 - 0.5 * (Float(index) + 0.5) / Float(perWing)
            var spec = Spec(kind: .flight, side: side, length: 0.4, width: 0.04, band: band, isMeteor: true)
            if index < 10 {
                let p = Float(index) / 9
                spec.along = 1 - 0.27 * p
                // 第三、四根初級飛羽最長，才有真正翼尖的弧線。
                spec.length = 0.425 + 0.05 * sin(min(1, p * 1.5) * .pi) - 0.065 * p * p
                spec.width = 0.030 + 0.007 * p
                spec.bend = 0.30 - 0.42 * p
            } else {
                let p = Float(index - 10) / 17
                spec.along = 0.705 - 0.63 * p
                spec.length = 0.365 - 0.06 * p - 0.09 * max(0, p - 0.6) * 2.5
                spec.width = 0.034
                spec.bend = -0.14 + 0.05 * p
            }
            spec.shade = 0.86 + 0.18 * hash(index, 3) + 0.05 * out
            list.append(spec)
        }
        // 覆羽四排：越靠前緣越短、越密，末排像魚鱗。
        let rows: [(count: Int, offset: Float, length: Float, width: Float, shade: Float, start: Float)] = [
            (26, 0.000, 0.190, 0.0290, 0.80, 1.0), (24, 0.008, 0.122, 0.0260, 0.92, 0.985),
            (24, 0.015, 0.078, 0.0215, 1.02, 0.97), (24, 0.020, 0.046, 0.0165, 1.12, 0.96),
        ]
        for (row, values) in rows.enumerated() {
            for index in 0..<values.count {
                let p = (Float(index) + 0.25 * Float(row % 2)) / Float(values.count - 1)
                let along = max(0.02, values.start - 0.94 * p)
                let band = side < 0 ? 0.5 * p : 1 - 0.5 * p
                list.append(Spec(kind: .covert, side: side, along: along, offset: values.offset,
                                 length: values.length * (0.86 + 0.14 * sin(p * .pi)) * (0.94 + 0.12 * hash(index, 20 + row)), width: values.width,
                                 turn: 0.10 + 0.05 * Float(row) + 0.10 * (hash(index, 30 + row) - 0.5), bend: -0.10,
                                 shade: values.shade * (0.90 + 0.18 * hash(index, 40 + row)), band: min(1, max(0, band))))
            }
        }
        // 肩羽：把翼根收進身體。
        for index in 0..<7 {
            let p = Float(index) / 6
            list.append(Spec(kind: .covert, side: side, along: 0.20 - 0.20 * p, offset: 0.012 - 0.03 * p, length: 0.135 - 0.02 * p, width: 0.027,
                             turn: -0.10 + 0.10 * p, shade: 0.98, band: side < 0 ? 0.47 : 0.53))
        }
    }

    private static func body(_ list: inout [Spec]) {
        for index in 0..<10 {
            list.append(Spec(kind: .flesh, along: 0.16 + 0.84 * Float(index) / 9, length: 0.11, width: 0.03, shade: 0.7))
        }
        // 冠羽在頭的後面。
        for index in 0..<6 {
            let p = Float(index) / 5
            list.append(Spec(kind: .crest, along: p, length: 0.105 + 0.060 * sin(p * 2.6 + 0.35), width: 0.0092, bend: -1.15 + 0.25 * p, curl: -0.25))
        }
        // 胸與頸：一排排疊上去，上排蓋住下排。
        let rows = 23
        for row in 0..<rows {
            let q = 0.13 + 0.85 * Float(row) / Float(rows - 1)
            let count = q < 0.25 ? 6 : (q < 0.62 ? 8 : 6)
            // 頸部是又細又長的披針形羽毛。
            let neck = max(0, min(1, (q - 0.45) / 0.25))
            for index in 0..<count {
                let x = (Float(index) + (row % 2 == 0 ? 0.62 : 0.38)) / Float(count) * 2 - 1
                // 光由左上來：身體的右側與下緣沉進暗處，才有圓柱的體積。
                let light = 1.02 - 0.30 * x - 0.42 * x * x + 0.10 * hash(row * 9 + index, 5) - 0.20 * max(0, 0.35 - q) * 2
                list.append(Spec(kind: .scale, along: q, offset: x * 0.96, length: 0.066 + 0.006 * neck, width: 0.0165 - 0.0055 * neck, turn: x * (0.42 - 0.2 * neck),
                                 shade: light))
            }
        }
    }
}
