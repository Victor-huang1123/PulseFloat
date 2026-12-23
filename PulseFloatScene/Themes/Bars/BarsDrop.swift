import simd

/// 直條的爆點。張力把整排柱子壓成一根越來越燙的彈簧；爆發時彈簧由中央往兩側鬆開：
/// 還沒輪到的柱子擠成一束被推著往外跑，輪到的那一柱留在原位、衝到接近視窗頂端再彈回即時的頻譜。
/// 每柱衝到頂的那一刻把峰值帽甩成彗星（見 `BarsComet`），落回柱頂時濺出一圈光。
/// 除了平滑過的張力，全部由爆點的 `age` 解析算出：任何時候中斷都會準時落地。
/// `d` 是離中央多遠：0 中央...1 最外側。
struct BarsDrop {
    /// 平滑過的張力 0...1。
    private(set) var squeeze: Float = 0
    private(set) var age: Float = 0
    private(set) var strength: Float = 0
    private(set) var seed: Float = 0
    private(set) var amount: Float = 1
    /// 爆發那一刻彈簧有多緊。
    private var origin: Float = 0

    var isActive: Bool { squeeze > 0 || strength > 0 }
    var isBursting: Bool { strength > 0 }

    mutating func update(_ beat: BeatField, amount: Float) {
        self.amount = amount
        if beat.dropHit != nil {
            // 張力累積得不夠也要有一根夠緊的彈簧可以鬆開。
            origin = max(squeeze, 0.8)
            squeeze = 0
        }
        squeeze = approach(squeeze, beat.tension, dt: beat.dt, attack: 0.3, release: 0.45)
        strength = beat.drop.strength
        seed = beat.drop.seed
        // 提早兩幀：爆點的那一幀中央的柱子就已經衝上去。
        age = beat.drop.age + 0.034
    }

    // MARK: - 浪頭

    private static let crossing: Float = 0.175
    private static let ease: Float = 1.12

    /// 浪頭走到 d 的時刻（秒）。
    static func arrival(_ d: Float) -> Float { 0.012 + crossing * pow(d, ease) }

    /// 浪頭這一刻離中央多遠；走出視窗後繼續增加。
    private var front: Float { pow(max(0, age - 0.012) / Self.crossing, 1 / Self.ease) }

    /// 收緊到原本寬度的幾成。
    private func span(_ tightness: Float) -> Float {
        1 - (1 - (amount < 1 ? 0.5 : (amount > 1 ? 0.3 : 0.34))) * BarsWave.smooth(0, 1, tightness)
    }

    /// 離中央 d 的柱子這一刻在哪裡（1 是最外側柱的原位）。浪頭之內回到原位並微微晃一下，之外仍然擠成一束。
    func position(_ d: Float) -> Float {
        let tense = span(squeeze)
        guard isBursting else { return d * tense }
        let packed = 1 - span(origin), front = front
        let since = max(0, age - Self.arrival(d))
        let sway = 0.018 * min(1, 2.5 * d) * sin(since * 23) * exp(-since / 0.13)
        return tense * (d - packed * (Self.hinge(d - front) - Self.hinge(-front)) + sway)
    }

    /// 這裡的柱子有多寬（原本的倍數）。
    func density(_ d: Float) -> Float {
        let tense = span(squeeze)
        guard isBursting else { return tense }
        let v = d - front
        return tense * (1 - (1 - span(origin)) * 0.5 * (1 + v / (v * v + Self.corner).squareRoot()))
    }

    private static let corner: Float = 0.003
    /// 圓滑的 max(0, v)。
    private static func hinge(_ v: Float) -> Float { 0.5 * (v + (v * v + corner).squareRoot()) }

    /// 柱子往外飛時拖在內側的光（pt）。
    func trail(_ d: Float, reach: Float) -> Float {
        guard isBursting else { return 0 }
        let near = (d - front) / 0.16
        return 0.09 * reach * min(1, 3 * d) * exp(-near * near) * strength
    }

    /// 張力接近頂點時細微的顫抖（pt）。
    func tremble(_ index: Int, beat: BeatField) -> Float {
        guard squeeze > 0.5 else { return 0 }
        return 0.42 * BarsWave.smooth(0.5, 1, squeeze) * beat.wave(67, Double(index) * 2.4)
    }

    /// 管芯的熱度：張力讓中央最燙；爆發的頭三幀整束過熱，之後浪頭走過才開始冷卻。
    func heat(_ d: Float) -> Float {
        let tense = BarsWave.smooth(0, 1, squeeze) * (1 - 0.72 * d)
        guard isBursting else { return tense }
        let since = age - Self.arrival(d), over = age / 0.075
        return max(tense, strength * (since < 0 ? 1.4 : 1.4 * exp(-since / 0.15)) * (1 + 1.3 * exp(-over * over)))
    }

    /// 柱子衝向頂端的程度：1 在最高點，負值是彈回來時低於即時頻譜的程度。
    func surge(_ d: Float) -> Float {
        guard isBursting else { return 0 }
        let since = age - Self.arrival(d)
        // 還擠在一起的柱子在爆點的瞬間也往上竄一截，越靠中央越高。
        let jolt = 0.8 * exp(-age / 0.1) * (1 - 0.6 * d)
        if since < 0 { return max(jolt, BarsWave.smooth(-0.05, 0.004, since)) * lift }
        return exp(-since / 0.125) * cos(max(0, since - 0.018) * 17) * lift
    }

    private var lift: Float { strength.squareRoot() * (amount < 1 ? 0.8 : 1) }

    /// 每柱最高衝到哪裡（可用高度的倍數）：中央最高，相鄰的柱子略有參差。
    func crown(_ index: Int, _ d: Float) -> Float { 1 - 0.1 * d * d - 0.07 * Self.noise(index, seed + 0.61) }

    /// 帽子沉到柱頂上的程度 0...1。爆發後帽子黏在柱頂，直到被浪頭甩出去。
    var sink: Float { max(isBursting ? 1 - BarsWave.smooth(0.2, 0.4, age) : 0, BarsWave.smooth(0.05, 0.9, squeeze)) }

    /// 彗星滯空時柱子稍微讓出一點天空；頻譜的起伏一直都在。
    func height(_ d: Float) -> Float {
        guard isBursting else { return 1 }
        return 1 - 0.2 * BarsWave.smooth(0.16, 0.36, age) * (1 - BarsWave.smooth(0.85 + 0.25 * d, 1.3 + 0.3 * d, age)) * strength
    }

    // MARK: - 光

    /// 跟著浪頭走過柱子的光波：離中央多遠與亮度。
    var wave: SIMD2<Float> {
        guard isBursting, age < 0.6 else { return .zero }
        return SIMD2(front, strength * min(1.2, 0.4 + 0.6 * amount) * (1 - BarsWave.smooth(0.12, 0.5, age)))
    }

    /// 浪頭經過時基線隆起的幅度（-0.35...1）。
    func bend(_ d: Float) -> Float {
        let wave = wave
        guard wave.y > 0 else { return 0 }
        let near = (wave.x - d) / 0.09
        return wave.y * (exp(-near * near) - 0.35 * exp(-(near - 2.2) * (near - 2.2)))
    }

    /// 比柱子先一步衝出去的壓力波：離中央多遠（半寬的倍數）與亮度。
    var shock: SIMD2<Float> {
        guard isBursting, age < 0.3 else { return .zero }
        return SIMD2(span(origin) + 0.04 + 6 * (age - 0.01), strength * min(1.15, 0.45 + 0.55 * amount) * (1 - BarsWave.smooth(0.07, 0.28, age)))
    }

    static func noise(_ index: Int, _ seed: Float) -> Float {
        let value = sin(Float(index) * 12.9898 + seed * 78.233) * 43_758.547
        return value - value.rounded(.down)
    }
}
