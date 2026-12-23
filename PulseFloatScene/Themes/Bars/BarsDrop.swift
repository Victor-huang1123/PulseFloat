import simd

/// 直條的爆點。張力讓整排柱子往中央收成一道越來越燙的光束；爆發時光束炸開，柱子從中央往兩側彈回原位、
/// 衝過頭再收回，峰值帽像彗星一樣拋成一座橫跨視窗的光冠，落回柱頂時濺出小光點。
/// 除了平滑過的張力，全部由爆點的 `age` 解析算出：任何時候中斷都會準時落地。
struct BarsDrop {
    /// 一顆彗星這一刻的位置（pt）、速度與加速度；尾巴沿著同一條拋物線往回畫。
    struct Comet {
        var position, velocity, pull: SIMD2<Float>
        var trail: Float
        var size: Float
        var light: Float
    }

    /// 平滑過的張力 0...1。
    private(set) var squeeze: Float = 0
    private(set) var age: Float = 0
    private(set) var strength: Float = 0
    private var seed: Float = 0
    /// 爆發那一刻光束有多緊、動態強度。
    private var origin: Float = 0
    private var amount: Float = 1

    var isActive: Bool { squeeze > 0 || strength > 0 }
    private var isBursting: Bool { strength > 0 }

    mutating func update(_ beat: BeatField, amount: Float) {
        self.amount = amount
        if beat.dropHit != nil {
            // 張力累積得不夠也要有一道夠緊的光束可以炸開。
            origin = max(squeeze, 0.8)
            squeeze = 0
        }
        squeeze = approach(squeeze, beat.tension, dt: beat.dt, attack: 0.3, release: 0.45)
        strength = beat.drop.strength
        seed = beat.drop.seed
        // 提早一幀多一點：爆點的那一幀就已經炸開。
        age = beat.drop.age + 0.02
    }

    // MARK: - 柱子

    /// 收緊到原本寬度的幾成。
    private func span(_ tightness: Float) -> Float {
        1 - (1 - (amount < 1 ? 0.54 : (amount > 1 ? 0.36 : 0.4))) * BarsWave.smooth(0, 1, tightness)
    }

    /// 離中央 d（0...1）的柱子位移的倍數：1 是原位。一起出發，越外側飛得越久。
    func spread(_ d: Float) -> Float {
        var scale = span(squeeze)
        if isBursting {
            let u = age / (0.15 + 0.23 * d), rest = 1 - BarsWave.smooth(1.7, 2.2, age)
            scale *= 1 - (1 - span(origin)) * exp(-3.2 * u) * cos(3.3 * u) * rest
        }
        return scale
    }

    /// 柱子往外飛時拖著的光（pt）。
    func trail(_ d: Float, reach: Float) -> Float {
        guard isBursting, age < 0.6 else { return 0 }
        let u = age / (0.15 + 0.23 * d)
        return reach * d * (1 - span(origin)) * 3.2 * exp(-3.2 * u) * 0.24 * strength
    }

    /// 張力接近頂點時細微的顫抖（pt）。
    func tremble(_ index: Int, beat: BeatField) -> Float {
        guard squeeze > 0.6 else { return 0 }
        return 0.42 * BarsWave.smooth(0.6, 1, squeeze) * beat.wave(67, Double(index) * 2.4)
    }

    /// 管芯的熱度 0...1：張力讓中央最燙，爆發後往外冷卻。
    func heat(_ d: Float) -> Float {
        let tense = BarsWave.smooth(0, 1, squeeze) * (1 - 0.6 * d * d)
        guard isBursting else { return tense }
        return max(tense, 1.5 * strength * exp(-max(0, age - 0.12 * d) / 0.24))
    }

    /// 帽子沉到柱頂上的程度 0...1。
    var sink: Float { BarsWave.smooth(0.05, 0.9, squeeze) }

    /// 柱高的倍數：能量都交給彗星，柱子先矮下去把天空讓出來，等彗星落下時再從中央往外長回來；頻譜的起伏一直都在。
    func height(_ d: Float) -> Float {
        guard isBursting else { return 1 }
        let duck = BarsWave.smooth(0, 0.2, age) * (1 - BarsWave.smooth(0.85 + 0.25 * d, 1.45 + 0.35 * d, age))
        return 1 - 0.52 * duck * strength.squareRoot()
    }

    /// 由中央往兩側走過地板的光波：波前離中央多遠（0 中央...1 最外側）與亮度。
    var wave: SIMD2<Float> {
        guard isBursting, age < 1.1 else { return .zero }
        let left = 1 - age / 1.1
        return SIMD2(1.45 * (1 - left * left), strength * min(1.2, 0.4 + 0.6 * amount) * BarsWave.smooth(0, 0.35, left))
    }

    /// 光波經過時基線隆起的幅度（-0.2...1）。
    func bend(_ d: Float) -> Float {
        let wave = wave
        guard wave.y > 0 else { return 0 }
        let near = (wave.x - d) / 0.07
        return wave.y * (exp(-near * near) - 0.35 * exp(-(near - 2.2) * (near - 2.2)))
    }

    // MARK: - 彗星

    private struct Flight { var start, duration, crown, size: Float }

    /// 第 index 柱的彗星何時起飛、飛多久、弧頂在哪（0 最高...1 最低）。`side` 是 -1...1 的位置。
    private func flight(_ index: Int, side: Float) -> Flight {
        let d = abs(side), a = Self.noise(index, seed), b = Self.noise(index, seed + 0.37)
        // 每次爆點輪流換一種花冠：王冠、雙峰、三道扇瓣。
        let shape: Float = switch Int(seed * 3) {
        case 1: 1 - d * d
        case 0: 0.42 + 0.58 * exp(-pow((d - 0.46) / 0.24, 2))
        default: (0.62 + 0.38 * cos(d * .pi * 2.7)) * (1 - 0.35 * d * d)
        }
        // 外層整齊地勾出輪廓，內層三分之一的彗星矮一截，花冠才有厚度。
        let inner: Float = index % 3 == 1 ? 0.3 + 0.12 * b : 0
        let crown = min(1, 0.92 * (1 - shape) + inner + 0.1 * a)
        return Flight(start: 0.05 * d + 0.05 * b, duration: 1.3 - 0.42 * crown, crown: crown, size: 0.8 + 0.4 * a)
    }

    private static func noise(_ index: Int, _ seed: Float) -> Float {
        let value = sin(Float(index) * 12.9898 + seed * 78.233) * 43_758.547
        return value - value.rounded(.down)
    }

    /// 帽子還在天上時柱頂沒有帽子。
    func isAirborne(_ index: Int, side: Float) -> Bool {
        guard isBursting else { return false }
        let flight = flight(index, side: side)
        return age < flight.start + flight.duration
    }

    /// 剛落地 0...1（濺出的光點）；沒有時為 nil。
    func landing(_ index: Int, side: Float) -> Float? {
        guard isBursting else { return nil }
        let flight = flight(index, side: side), t = (age - flight.start - flight.duration) / 0.3
        return t >= 0 && t < 1 ? t : nil
    }

    /// cap 是帽子現在該在的位置、center 是視窗中央、home 是原位的 x、sky 是弧頂的最高與最低處。
    func comet(_ index: Int, side: Float, cap: Float, center: Float, home: Float, sky: SIMD2<Float>) -> Comet? {
        guard isBursting else { return nil }
        let flight = flight(index, side: side), since = age - flight.start
        guard since > 0, since < flight.duration else { return nil }
        let T = flight.duration, t = since / T
        // 動態柔和時弧線矮一點；柱頂比弧頂還高時至少跳一小段。
        let crown = min(cap - 6, sky.x + (sky.y - sky.x) * flight.crown + (amount < 1 ? 0.12 * cap : 0))
        let from = center + (home - center) * span(origin), across = home - from, rise = cap - crown
        return Comet(position: SIMD2(from + across * (2 * t - t * t), cap - rise * 4 * t * (1 - t)),
                     velocity: SIMD2(across * 2 * (1 - t), -rise * 4 * (1 - 2 * t)) / T,
                     pull: SIMD2(-2 * across, 8 * rise) / (T * T),
                     trail: since * (1 - 0.72 * BarsWave.smooth(0.45, 0.95, t)),
                     size: flight.size, light: strength * BarsWave.smooth(0, 0.05, t) * (0.75 + 0.25 * min(1.2, amount)))
    }
}
