import simd

/// 一顆被浪頭甩出去的峰值帽。從靠中央的柱頂起飛、往外飛到自己的柱子，整排就張成一把扇子。
/// 路徑是參數 w（0 起飛...1 落地）的拋物線，shader 才能沿著同一條弧線往回畫尾巴；
/// 時間對 w 另外扭曲過：衝得快、在半空停留、落得快。有的靠近觀眾、有的在遠處。
struct BarsComet {
    /// 起點與落點（pt）：甩出去的柱頂、那一柱現在的柱頂、落地的帽子。
    struct Course {
        var from: SIMD2<Float>
        var roof: Float
        var to: SIMD2<Float>
        /// 視窗高度。
        var height: Float
    }

    /// 這一刻的位置（pt）、對 w 的速度與加速度，以及尾巴有多長（w）。
    private(set) var position = SIMD2<Float>(), velocity = SIMD2<Float>(), pull = SIMD2<Float>()
    private(set) var trail: Float = 0
    /// 相對於基準的大小與亮度。
    private(set) var size: Float = 1
    private(set) var light: Float = 1
    /// 滯空的程度 0...1。
    private(set) var hang: Float = 0
    /// 快要落地 0...1：音樂停了、沒有帽子可以接的時候，彗星在這裡熄掉。
    private(set) var descent: Float = 0
    /// 從哪裡起飛：-1...1（整排的左右端）。
    let origin: Float

    private let start, duration: Float
    /// 往觀眾（正）或往遠處（負）的深度。
    private let depth: Float
    private let grain: Float
    /// 弧頂離視窗上緣多遠（視窗高的倍數）：中央最高、往兩側低下去。
    private let summit: Float
    /// 在弧線的哪裡停留（w）：近的、靠中央的停在弧頂，遠的、靠外的已經往下滑了一段，整片才是一座有層次的穹頂。
    private let pause: Float
    /// 停留時仍然往前飄的速度（w 對 t）。
    private static let drift: Float = 0.2

    /// 落在第 index 柱的彗星；`side` 是那一柱的位置 -1...1。
    init(_ index: Int, side: Float, drop: BarsDrop) {
        grain = BarsDrop.noise(index, drop.seed)
        let other = BarsDrop.noise(index, drop.seed + 0.37)
        // 黃金比例讓遠近均勻地錯開，不會連著好幾顆都在同一層。
        let layer = (Float(index) * 0.618_034 + drop.seed).truncatingRemainder(dividingBy: 1)
        depth = if layer < 0.3 { 0.5 + 0.5 * other } else if layer < 0.64 { 0.3 * other } else { -0.4 - 0.4 * other }
        // 起點左右錯開一點，中央的彗星才不會直上直下、和自己的尾巴疊在一起。
        origin = side * (0.5 - 0.12 * depth) + 0.022 * (other < 0.5 ? -1 : 1) * (1 + grain)
        pause = min(0.86, max(0.16, 0.3 + 0.48 * abs(side) - 0.14 * depth + 0.12 * (grain - 0.5)))
        summit = 0.045 + 0.07 * grain + 0.05 * max(0, -depth) + 0.06 * side * side
        start = BarsDrop.arrival(abs(origin)) + 0.018
        duration = 1.16 + 0.12 * depth + 0.12 * grain
    }

    func isAirborne(_ age: Float) -> Bool { age >= start && age < start + duration }

    /// 落地後經過的秒數；還沒落地或已經平靜時為 nil。
    func landed(_ age: Float) -> Float? {
        let since = age - start - duration
        return since >= 0 && since < 0.4 ? since : nil
    }

    /// 時間 t（0...1）走到的 w。
    private func warp(_ t: Float) -> Float {
        let half: Float = 0.5, risen = pause - Self.drift * half
        if t < half {
            let left = 1 - t / half
            return Self.drift * t + risen * (1 - left * left * left)
        }
        let late = (t - half) / (1 - half)
        return Self.drift * t + risen + (1 - risen - Self.drift) * late * late * (1.4 - 0.4 * late)
    }

    /// 算出 age 這一刻的樣子。
    mutating func fly(_ age: Float, _ course: Course, drop: BarsDrop) {
        let t = min(1, max(0, (age - start) / duration)), w = warp(t), H = course.height
        // 由起點與落點的高低差、弧頂高出起點多少，解出初速與加速度。
        let rise = max(0.02 * H, course.from.y - summit * H)
        let fall = max(0.02 * H, course.to.y - course.from.y), kick = 2 * rise + 2 * (rise * rise + rise * fall).squareRoot(), weight = fall + kick
        let across = course.to.x - course.from.x
        position = SIMD2(course.from.x + across * w, course.from.y - kick * w + weight * w * w)
        velocity = SIMD2(across, -kick + 2 * weight * w)
        pull = SIMD2(0, 2 * weight)
        // 尾巴：起飛時一路連到正在落下的柱頂，滯空時留著整條弧線，落下時才收短。
        let touching = (kick - (kick * kick + 4 * weight * max(0, course.roof - course.from.y)).squareRoot()) / (2 * weight)
        let lasting = (w + 0.3) * (1 - BarsWave.smooth(0.3, 0.78, t)) + 0.16 * BarsWave.smooth(0.4, 0.78, t)
        trail = max(0, w - max(touching, w - lasting))
        // 幾乎直上直下的彗星，弧頂是一個髮夾彎，細帶會自己疊起來：尾巴在弧頂收完，落下時再重新長出來。
        let turn = w - kick / (2 * weight), loose = BarsWave.smooth(0.15, 0.45, abs(across) / H)
        trail = min(trail, (turn < 0 ? -4 : 0.65) * turn + loose)
        let near = BarsWave.smooth(0, 0.35, t) * (1 - BarsWave.smooth(0.6, 1, t))
        size = (0.85 + 0.2 * grain) * (1 + (depth > 0 ? 1.4 : 0.7) * depth * near)
        light = drop.strength * (0.8 + 0.2 * min(1.2, drop.amount)) * (depth < 0 ? 1 + 0.5 * depth * near : 1)
        descent = BarsWave.smooth(0.75, 1, t)
        hang = BarsWave.smooth(0.2, 0.36, t) * (1 - BarsWave.smooth(0.6, 0.8, t))
    }

    /// 滯空時弧線上閃爍的一點：位置（pt）與亮度 0...1。每顆的節奏都不一樣，每閃一次換一個地方。
    func glitter(_ age: Float) -> (position: SIMD2<Float>, light: Float) {
        let phase = age * (3.4 + 2 * grain) + grain * 7, count = phase.rounded(.down), beat = sin((phase - count) * .pi)
        let back = trail * (count * 0.618_034 + grain).truncatingRemainder(dividingBy: 1) * 0.8
        return (position - velocity * back + 0.5 * pull * back * back, hang * beat * beat * beat)
    }

    /// 落地後 since 秒帽子彈起多高、柱子被壓下多少（最高柱高的倍數）。
    static func bounce(_ since: Float) -> SIMD2<Float> {
        let hop = abs(sin(since * .pi / 0.15)) * exp(-since / 0.1) * (1 - BarsWave.smooth(0.25, 0.4, since))
        let dip = sin(min(1, since / 0.16) * .pi) * exp(-since / 0.12)
        return SIMD2(0.075 * hop, 0.05 * dip)
    }
}
