import PulseFloatCore
import simd

/// 磁流體的爆點：張力讓尖刺全部伏下、液面繃成中央隆起的黑鏡；爆點那一幀竄起一頂巨大的王冠，
/// 停一瞬之後往外倒下，像風吹過草地一路跑到池子兩端。
///
/// 晶格上的尖刺是高度場，倒不下來；王冠用另一組可以彎曲的長刺（`Horn`，圓弧彎曲的錐體），
/// 只有爆點期間才由 `ferro_crown_*` 畫。全部是 `drop.age` 的解析函數。
struct FerroDrop {
    /// 與 MSL 的 `FerroHorn` 逐位元相同。
    struct Horn: BitwiseCopyable {
        /// x、z、長度、根部半徑。
        var root = SIMD4<Float>()
        /// 倒下的方向 x、z，彎曲的總角度（弧度），亮點。
        var bend = SIMD4<Float>(1, 0, 0.02, 0)
        /// 畫面座標的根部與中點、尖端：每個 px 先用它挑出附近的長刺。
        var screen = SIMD4<Float>(), tip = SIMD4<Float>()
    }

    static let ringCount = 20, waveCount = 12
    /// 王冠完全消失、畫面交還給平常 shader 的時間。
    static let end: Float = 1.9
    /// 尖端在畫面上的最高位置（視窗上緣是 0.70）。
    private static let ceiling: Float = 0.655
    /// 相機；與 shader 的 `ferro_ray` 相同。
    private static let pitch: Float = 0.37, distance: Float = 3.4

    /// 平滑後的張力。
    private(set) var tension: Float = 0
    private(set) var horns: [Horn] = []
    /// 目前最高的一根（ray marching 的上界）。
    private(set) var tallest: Float = 0
    private var age: Float = 0, strength: Float = 0, seed: Float = 0, amount: Float = 1

    init() { horns.reserveCapacity(Self.ringCount + Self.waveCount) }

    var isSettled: Bool { tension == 0 && strength == 0 }
    var isActive: Bool { !horns.isEmpty }

    mutating func update(beat: BeatField, amount: Float) {
        self.amount = amount
        (age, strength, seed) = (beat.drop.age, beat.drop.strength, beat.drop.seed)
        if beat.dropHit != nil { tension = 0 }
        tension = approach(tension, beat.tension, dt: beat.dt, attack: 0.35, release: 0.45, snap: 2e-3)
        horns.removeAll(keepingCapacity: true)
        tallest = 0
        if strength > 0, age < Self.end { raise(beat) }
    }

    // MARK: - 池面

    private var hush: Float { Self.smooth(tension) }
    /// 晶格上的尖刺還剩多少；平常是 1。
    var spikes: Float {
        guard strength > 0 else { return 1 - 0.90 * hush }
        return 0.22 + 0.78 * Self.ramp(age, 0.95, 1.9)
    }
    /// 池子的大小：張力時收縮，王冠把液體吸過去，落下時微微滿出來。
    var spread: Float {
        guard strength > 0 else { return 1 - 0.17 * hush }
        let pulled = 0.17 * exp(-age / 0.10) + 0.07 * Self.ramp(age, 0, 0.12) * (1 - Self.ramp(age, 0.55, 1.1))
        return 1 - pulled + 0.022 * sin(.pi * Self.ramp(age, 0.95, 2.2))
    }
    /// 中央的隆起。
    var bulge: Float {
        guard strength > 0 else { return 0.105 * hush }
        return 0.105 * exp(-age / 0.05) + 0.075 * Self.ramp(age, 0, 0.1) * (1 - Self.ramp(age, 0.5, 1.0))
    }
    /// 繃緊的液面上細密的同心駐波。
    var tremble: Float { strength > 0 ? 0 : hush }
    /// 背光：張力時暗下來，王冠背後大片升起。
    var light: Float {
        guard strength > 0 else { return 1 - 0.42 * hush }
        return 1 + 0.75 * punch * Self.ramp(age, 0, 0.08) * (1 - Self.ramp(age, 0.55, 1.5))
    }
    /// 背光往上伸展的比例；平常是 0。
    var glow: Float { strength > 0 ?  Self.ramp(age, 0, 0.12) * (1 - Self.ramp(age, 0.6, 1.5)) : 0 }

    /// 晶格尖刺額外的拉力：王冠根部的一圈細刺，之後跟著倒下的波往兩端跑。
    func pull(at position: SIMD2<Float>, random: SIMD2<Float>) -> Float {
        guard strength > 0, age < Self.end else { return 0 }
        let ring = simd_length(position / SIMD2(0.72, 0.31)) - 1
        let skirt = 0.17 * exp(-ring * ring * 5) * Self.ramp(age, 0, 0.05) * (1 - Self.ramp(age, 0.45, 0.75))
        let away = (abs(position.x) - Self.front(age)) / 0.16
        let crest = 0.30 * exp(-away * away) * Self.ramp(age, 0.42, 0.62) * (1 - Self.ramp(age, 1.2, 1.45))
        return (skirt * (0.5 + 0.8 * random.x) + crest * (0.7 + 0.5 * random.y)) * punch
    }

    // MARK: - 王冠

    private var punch: Float { min(1.08, (0.66 + 0.34 * strength) * (0.86 + 0.14 * amount)) }

    /// 倒下的波到達的位置（|x|）。
    private static func front(_ age: Float) -> Float { 0.22 + 1.05 * smooth((age - 0.42) / 0.95) }

    private mutating func raise(_ beat: BeatField) {
        // 每次轉一點角度、左右鏡射，尖刺的高低也不同。
        let turn = seed * 0.314, flip: Float = seed > 0.5 ? -1 : 1
        var index = 0
        while index < Self.ringCount {
            let i = Float(index), a = Self.random(i, seed), b = Self.random(i + 37, seed)
            let angle = (i + 0.30 * (a - 0.5)) / Float(Self.ringCount) * 2 * .pi + turn
            let out = SIMD2(cos(angle) * flip, sin(angle))
            let root = out * SIMD2(0.68, 0.25) * (0.95 + 0.10 * b)
            // 竄起：衝過頭、彈回、細微震顫，然後由中央往外依序倒下。
            let local = age + 0.026 - 0.022 * abs(out.x) - 0.012 * a
            let grow = local <= 0 ? 0.25 : 1 - 0.75 * exp(-local / 0.032) + 0.13 * exp(-local / 0.12) * sin(local * 30)
            let fall = (age - 0.50 - 0.16 * abs(root.x) / 0.68 - 0.05 * a) / 0.50
            let lie = Self.smooth(fall)
            // 前排矮一些，看得進王冠裡；後排撐起天際線，一高一低。
            let stature = (0.615 + 0.04 * a - (index % 2 == 0 ? 0 : 0.13)) * (1 - 0.34 * Self.smooth(out.y)) * (1 - 0.10 * abs(out.x)) * punch
            let length = stature * grow * (1 - 0.55 * lie) * (1 - Self.ramp(fall, 0.72, 1.05))
            let quiver = 0.05 * sin(local * 38 + 6 * b) * exp(-local / 0.22)
            let flat = SIMD2(out.x < 0 ? Float(-1) : 1, 0.35 * out.y)
            add(root: root, direction: simd_mix(out, flat, SIMD2(repeating: lie)), length: length,
                bend: 0.34 + 0.20 * abs(out.x) + quiver + 0.05 * beat.kick + 1.35 * lie * lie, width: 0.178, glint: 0.8 * exp(-local / 0.10))
            index += 1
        }
        // 兩側的草浪：波到達時立起，隨即往外伏倒。
        index = 0
        while index < Self.waveCount {
            let i = Float(index / 2), side: Float = index % 2 == 0 ? 1 : -1
            let a = Self.random(Float(index) + 71, seed), b = Self.random(Float(index) + 113, seed)
            let x = 0.45 + 0.115 * i + 0.03 * a
            let depth = (index / 2 % 2 == 0 ? -0.15 : 0.02) + 0.07 * (b - 0.5)
            let arrival = 0.44 + 0.95 * Self.unsmooth((x - 0.22) / 1.05), local = age - arrival + 0.10
            index += 1
            guard local > 0, local < 0.62 else { continue }
            let grow = 1 - exp(-local / 0.05), lie = Self.smooth((local - 0.09) / 0.42)
            let length = (0.50 - 0.20 * i / 5 + 0.07 * a) * punch * grow * (1 - 0.45 * lie) * (1 - Self.ramp(local, 0.42, 0.62))
            add(root: SIMD2(side * x, depth), direction: SIMD2(side, 0.25 * (b - 0.5)), length: length, bend: 0.10 + 1.55 * lie, width: 0.150,
                glint: 0.35 * exp(-local / 0.12))
        }
    }

    private mutating func add(root: SIMD2<Float>, direction: SIMD2<Float>, length: Float, bend: Float, width: Float, glint: Float) {
        guard length > 0.05 else { return }
        let base = root * spread, along = simd_normalize(direction), angle = max(0.03, bend)
        // 尖端不能伸進視窗上緣的淡出區：太高的按比例縮短，衝過頭時也只是貼著那條線。
        let reach = length / angle * (1 - cos(angle))
        let top = Self.project(SIMD3(base.x + along.x * reach, length / angle * sin(angle), base.y + along.y * reach)).y
        let length = length * min(1, Self.ceiling / max(0.1, top))
        var horn = Horn(root: SIMD4(base.x, base.y, length, width * (0.55 + 0.75 * length)), bend: SIMD4(along.x, along.y, angle, glint * Self.ramp(length, 0.12, 0.40)))
        // 圓弧上的點；shader 用同一條曲線。
        func point(_ s: Float) -> SIMD3<Float> {
            let radius = length / angle, reach = radius * (1 - cos(angle * s))
            return SIMD3(base.x + along.x * reach, radius * sin(angle * s), base.y + along.y * reach)
        }
        let low = Self.project(point(0)), middle = Self.project(point(0.5)), high = Self.project(point(1))
        horn.screen = SIMD4(low.x, low.y, middle.x, middle.y)
        // 沿視線方向的深度範圍：光線在這之外不必計算長刺。
        let back = SIMD3<Float>(0, sin(Self.pitch), cos(Self.pitch))
        let a = simd_dot(point(0), back), b = simd_dot(point(0.5), back), c = simd_dot(point(1), back)
        horn.tip = SIMD4(high.x, high.y, Self.distance - max(a, max(b, c)) - 0.06, Self.distance - min(a, min(b, c)) + 0.12)
        tallest = max(tallest, max(point(0.5).y, max(point(0.8).y, point(1).y)) + 0.02)
        horns.append(horn)
    }

    private static func project(_ p: SIMD3<Float>) -> SIMD2<Float> {
        let back = SIMD3<Float>(0, sin(pitch), cos(pitch)), up = SIMD3<Float>(0, cos(pitch), -sin(pitch))
        let scale = distance / (distance - simd_dot(p, back))
        return SIMD2(p.x, simd_dot(p, up)) * scale
    }

    // MARK: - 工具

    private static func smooth(_ x: Float) -> Float { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }
    private static func ramp(_ x: Float, _ from: Float, _ to: Float) -> Float { smooth((x - from) / (to - from)) }
    /// `smooth` 的反函數。
    private static func unsmooth(_ y: Float) -> Float { 0.5 - sin(asin(1 - 2 * min(1, max(0, y))) / 3) }
    private static func random(_ index: Float, _ seed: Float) -> Float {
        let x = sin(index * 12.9898 + seed * 78.233) * 437.585
        return x - x.rounded(.down)
    }
}
