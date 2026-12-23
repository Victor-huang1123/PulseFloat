import simd

/// 一顆被浪頭甩出去的峰值帽。路徑是參數 w（0 離開柱頂...1 落回柱頂）的二次曲線，shader 才能沿著同一條弧線往回畫尾巴；
/// 時間對 w 另外扭曲過：衝得快、在最高處停留、落得快。有的飛向觀眾、有的飛到遠處。
struct BarsComet {
    /// 舞台（pt）：視窗大小、中央的 x、彗星最多離中央多遠。
    struct Stage {
        var size: SIMD2<Float>
        var center, reach: Float
    }

    /// 這一刻的位置（pt）、對 w 的速度與加速度，以及尾巴有多長（w）。
    var position = SIMD2<Float>(), velocity = SIMD2<Float>(), pull = SIMD2<Float>()
    var trail: Float = 0
    /// 相對於基準的大小與亮度。
    var size: Float = 1
    var light: Float = 1
    /// 滯空的程度 0...1。
    var hang: Float = 0

    private var start: Float
    private var duration: Float
    /// 往觀眾（正）或往遠處（負）的深度。
    private var depth: Float
    private var grain: Float

    /// 第 index 柱的彗星；`d` 是離中央多遠。
    init(_ index: Int, d: Float, drop: BarsDrop) {
        grain = BarsDrop.noise(index, drop.seed)
        let other = BarsDrop.noise(index, drop.seed + 0.37)
        // 黃金比例讓遠近均勻地錯開，不會連著好幾顆都在同一層。
        let layer = (Float(index) * 0.618_034 + drop.seed).truncatingRemainder(dividingBy: 1)
        depth = if layer < 0.3 { 0.55 + 0.45 * other } else if layer < 0.66 { 0.3 * other } else { -0.45 - 0.3 * other }
        start = BarsDrop.arrival(d) + 0.018
        duration = 1.12 + 0.16 * depth + 0.1 * grain
    }

    func isAirborne(_ age: Float) -> Bool { age >= start && age < start + duration }

    /// 落地後經過的秒數；還沒落地或已經平靜時為 nil。
    func landed(_ age: Float) -> Float? {
        let since = age - start - duration
        return since >= 0 && since < 0.4 ? since : nil
    }

    /// 時間 t（0...1）走到的 w；t 為負時沿著來的方向往回延伸。
    private static func warp(_ t: Float) -> Float {
        let early: Float = 2.7, late: Float = 2
        guard t > 0 else { return max(-0.14, early * t) }
        let t2 = t * t, t3 = t2 * t
        return early * (t3 - 2 * t2 + t) + 3 * t2 - 2 * t3 + late * (t3 - t2)
    }

    /// 算出 age 這一刻的樣子。from 是甩出去的地方、roof 是柱頂現在的 y、home 是原位的 x。
    mutating func fly(_ age: Float, from: Float, roof: Float, home: Float, stage: Stage, drop: BarsDrop) {
        let t = min(1, max(0, (age - start) / duration)), w = Self.warp(t), H = stage.size.y
        // 垂直：由起點與落點的高低差、弧頂高出起點多少，解出初速與加速度。
        let peak = max(0.035 * H, from - (0.035 + 0.05 * grain) * H), rise = max(0.012 * H, from - peak) * (depth < 0 ? 0.35 : 1)
        let fall = max(0.02 * H, roof - from), kick = 2 * rise + 2 * (rise * rise + rise * fall).squareRoot(), weight = fall + kick
        // 水平：飛近的往外張開、飛遠的往中央收，都不會衝出視窗。
        let off = home - stage.center, limit = stage.reach * (0.9 + 0.1 * grain)
        let wide = off * (1 + (depth > 0 ? 0.62 : 0.4) * depth) + (grain - 0.5) * 0.14 * H
        let across = min(limit, max(-limit, wide)) - off, bulge = 4 * w * (1 - w)
        position = SIMD2(home + across * bulge, from - kick * w + weight * w * w)
        velocity = SIMD2(4 * across * (1 - 2 * w), -kick + 2 * weight * w)
        pull = SIMD2(-8 * across, 2 * weight)
        // 尾巴：剛離開時一路連到正在落下的柱頂，之後越來越短。
        let lasting = (0.34 - 0.16 * BarsWave.smooth(0.3, 0.7, t)) * (depth > 0 ? 1.15 : 0.9)
        let touching = (kick - (kick * kick + 4 * weight * max(0, roof - from)).squareRoot()) / (2 * weight)
        trail = max(0, w - max(touching, Self.warp(t - lasting / duration)))
        let near = max(0, bulge)
        size = (0.9 + 0.2 * grain) * (1 + (depth > 0 ? 1.15 : 0.75) * depth * near)
        light = drop.strength * (0.8 + 0.2 * min(1.2, drop.amount)) * (depth < 0 ? 1 + 0.5 * depth * near : 1)
        hang = BarsWave.smooth(0.24, 0.4, t) * (1 - BarsWave.smooth(0.55, 0.74, t))
    }

    /// 滯空時閃爍的亮度 0...1；每顆的節奏都不一樣。
    func glitter(_ age: Float) -> Float {
        let beat = max(0, sin(age * (21 + 13 * grain) + grain * 40))
        return hang * beat * beat * beat * beat
    }

    /// 落地後 since 秒帽子彈起多高、柱子被壓下多少（最高柱高的倍數）。
    static func bounce(_ since: Float) -> SIMD2<Float> {
        let hop = abs(sin(since * .pi / 0.15)) * exp(-since / 0.1) * (1 - BarsWave.smooth(0.25, 0.4, since))
        let dip = sin(min(1, since / 0.16) * .pi) * exp(-since / 0.12)
        return SIMD2(0.075 * hop, 0.05 * dip)
    }
}
