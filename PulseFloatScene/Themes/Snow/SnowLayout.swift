import Foundation
import PulseFloatCore
import simd

/// 雪夜的構圖：樹、小木屋、燈泡、吊飾的位置。單位是設計點（畫面高 155），只依畫面寬度決定，完全沒有狀態。
struct SnowLayout {
    static let height: Float = 155
    static let lampCount = 26
    static let chainCount = 88
    static let baubleCount = 26
    /// 冷杉烘焙圖的變化數（與 `SnowBake` 的格數相同）。
    static let variants = 8

    struct Fir: BitwiseCopyable {
        /// 根部 x、y，高度，層次 0（最遠）…3（最近）。
        var place: SIMD4<Float>
        /// 變化編號、左右翻轉 ±1、寬度倍率、種子。
        var look: SIMD4<Float>
    }

    /// 森林裡每棵樹自己的燈串，平常不亮，爆點時才點亮。
    struct ForestBulb: BitwiseCopyable {
        /// 位置、層次、種子。
        var place: SIMD4<Float>
    }

    struct Bulb {
        var position: SIMD2<Float>
        /// 0 樹頂…1 樹底。
        var along: Float
        /// 1 正面…0 背面（被枝葉遮暗）。
        var front: Float
        var seed: Float
    }

    let width: Float
    /// 聖誕樹：x、根部 y、高度、半寬。
    let hero: SIMD4<Float>
    let star: SIMD2<Float>
    /// 小木屋的地基中心。
    let cabin: SIMD2<Float>
    /// 由遠到近排序；`firStarts[layer]..<firStarts[layer + 1]` 是同一層。
    private(set) var firs: [Fir] = []
    private(set) var firStarts: [Int] = [0]
    private(set) var forest: [ForestBulb] = []
    private(set) var chain: [Bulb] = []
    private(set) var baubles: [Bulb] = []
    private let anchors: [SIMD2<Float>]

    init(width: Float) {
        self.width = width
        hero = SIMD4(width * 0.632, 138, 112, 36)
        star = SIMD2(hero.x, hero.y - hero.z - 3)
        cabin = SIMD2(width * 0.262, 123)
        anchors = [SIMD2(0.028 * width, 14), SIMD2(0.325 * width, 9), SIMD2(0.632 * width, 7), SIMD2(0.972 * width, 13)]
        plantForest()
        var i = 0
        while i < Self.chainCount { chain.append(Self.onSpiral(hero, Float(i) / Float(Self.chainCount - 1), turns: 8.5, seed: Self.hash(i, 5))); i += 1 }
        i = 0
        while i < Self.baubleCount {
            let along = 0.10 + 0.86 * (Float(i) + 0.5) / Float(Self.baubleCount)
            var bulb = Self.onSpiral(hero, along, turns: 4.236, seed: Self.hash(i, 9))
            // 吊飾只掛在看得到的那一面。
            let side = 2 * Self.hash(i, 21) - 1
            bulb.position.x = hero.x + side * Self.reach(along) * hero.w * 0.86
            bulb.position.y += 2.2
            bulb.front = 1
            baubles.append(bulb)
            i += 1
        }
    }

    /// 燈泡串上 0...1 的位置（還沒有擺動）。
    func wire(_ t: Float) -> SIMD2<Float> {
        let x = anchors[0].x + (anchors[3].x - anchors[0].x) * min(1, max(0, t))
        var k = 0
        while k < 2, x > anchors[k + 1].x { k += 1 }
        let a = anchors[k], b = anchors[k + 1], f = (x - a.x) / max(1, b.x - a.x)
        return SIMD2(x, a.y + (b.y - a.y) * f + 4 * f * (1 - f) * 13)
    }

    // MARK: - 地形（與 `SnowSceneShaders` 的 snow_line 相同）

    static func line(_ layer: Int, _ q: Float) -> Float {
        switch layer {
        case 0: 98 - 8 * q + 3 * sin(q * 9 + 1)
        case 1: 110 - 10 * q + 3.5 * sin(q * 6.2 + 0.6)
        case 2: 122 - 8 * q + 2.6 * sin(q * 5 + 2.2)
        default: 141 - 3 * q + 2.4 * sin(q * 7.5 + 4)
        }
    }

    /// 樹冠在 along（0 頂…1 底）的半寬比例。
    static func reach(_ along: Float) -> Float { 0.05 + 0.95 * pow(along, 0.92) }

    private static func onSpiral(_ hero: SIMD4<Float>, _ t: Float, turns: Float, seed: Float) -> Bulb {
        // 越往下圈越長，燈泡沿著等弧長分布。
        let along = 0.05 + 0.92 * pow(t, 0.62), angle = along * turns * 2 * Float.pi
        let radius = reach(along) * hero.w * 0.90
        let y = hero.y - hero.z * (0.97 - 0.88 * along) + radius * (0.24 + 0.16 * sin(angle)) - 1.5
        return Bulb(position: SIMD2(hero.x + cos(angle) * radius, y), along: along,
                    front: min(1, max(0, 0.5 + 1.4 * sin(angle))), seed: seed)
    }

    private mutating func plantForest() {
        // 每層：樹的間距、高度範圍。中層讓出小木屋與聖誕樹，前景只在兩側當畫框。
        let rows: [(step: Float, low: Float, high: Float)] = [(8.6, 17, 31), (12.5, 26, 45), (19, 40, 62), (0, 0, 0)]
        var layer = 0
        while layer < 3 {
            var x: Float = -6, k = 0
            let row = rows[layer]
            while x < width + 6 {
                let h0 = Self.hash(k, layer * 7 + 1), h1 = Self.hash(k, layer * 7 + 2), h2 = Self.hash(k, layer * 7 + 3)
                let place = x + (h0 - 0.5) * row.step * 0.8, q = place / width
                let clear = layer == 0 ? false
                    : layer == 1 ? abs(q - 0.44) < 0.045 || (abs(q - 0.262) < 0.04 && h1 > 0.4)
                    : (q > 0.13 && q < 0.90) && !(q > 0.755 && q < 0.90) && !(abs(q - 0.385) < 0.022)
                if !clear { add(SIMD2(place, Self.line(layer, q) + 1.5 + (layer == 2 ? 5 * h2 : 2 * h2)), row.low + (row.high - row.low) * h1 * (0.55 + 0.45 * h2), layer, k) }
                x += row.step
                k += 1
            }
            firStarts.append(firs.count)
            layer += 1
        }
        add(SIMD2(width * 0.052, 139), 78, 3, 3)
        add(SIMD2(width * 0.118, 143), 47, 3, 6)
        add(SIMD2(width * 0.935, 137), 71, 3, 5)
        add(SIMD2(width * 0.872, 142), 38, 3, 1)
        firStarts.append(firs.count)
    }

    private mutating func add(_ base: SIMD2<Float>, _ height: Float, _ layer: Int, _ key: Int) {
        let seed = Self.hash(key, 31 + layer), variant = (key * 3 + layer) % Self.variants
        let stretch = 0.92 + 0.2 * Self.hash(key, 41 + layer)
        firs.append(Fir(place: SIMD4(base.x, base.y, height, Float(layer)), look: SIMD4(Float(variant), seed > 0.5 ? 1 : -1, stretch, seed)))
        // 小樹的燈串也是螺旋，只留正面看得到的部分。
        let count = max(5, Int(height * (layer == 3 ? 0.42 : 0.36)))
        var i = 0
        while i < count {
            let t = (Float(i) + 0.4) / Float(count), along = 0.08 + 0.84 * pow(t, 0.7), zig = t * Float(count) * 0.24 + seed
            let side = 4 * abs(zig - zig.rounded(.down) - 0.5) - 1
            let half = height * 0.29 * stretch * Self.reach(along)
            forest.append(ForestBulb(place: SIMD4(base.x + side * half * 0.86, base.y - height * (0.95 - 0.86 * along) + half * 0.22 * (1 - side * side),
                                                  Float(layer), Self.hash(i, key * 5 + layer))))
            i += 1
        }
    }

    static func hash(_ a: Int, _ b: Int) -> Float {
        var value = UInt32(truncatingIfNeeded: a &* 374_761_393 &+ b &* 668_265_263)
        value = (value ^ (value >> 13)) &* 1_274_126_177
        value ^= value >> 16
        return Float(value & 0xFFFF) / 65_535
    }
}
