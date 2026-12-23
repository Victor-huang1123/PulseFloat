import Foundation
import PulseFloatCore
import simd

/// 磁流體的尖刺：六角晶格上每個位置是一個黏滯彈簧，目標高度來自該處的頻段、大鼓往外傳的磁場脈衝與小鼓的細針。
/// 純 CPU、決定性；靜音後每一根都精確歸零。座標是池面平面：x 向右（頻率由低到高）、z 朝觀看者。
struct FerroField {
    /// 與 MSL 的 `FerroSite` 逐位元相同。
    struct Site: BitwiseCopyable {
        /// x、z、高度、1 / 腰寬。
        var body = SIMD4<Float>(0, 0, 0, 1)
        /// 尖端圓角、亮點、保留、保留。
        var tip = SIMD4<Float>(1, 0, 0, 0)
    }

    private struct Anchor {
        var position: SIMD2<Float>
        /// 池邊與前後方向的衰減 0...1；0 表示在池外。
        var weight: Float
        /// 到磁鐵中心的距離（前後方向放大，波前看起來才是圓的）。
        var distance: Float
        var band: Float
        var random: SIMD2<Float>
    }

    static let columns = 15, rows = 7
    static let spacing: Float = 0.168
    static let rowPitch = spacing * 0.866_025
    static let origin = SIMD2<Float>(-Float(columns - 1) / 2 * spacing - spacing / 4, -Float(rows - 1) / 2 * rowPitch)
    /// 池子的半軸；shader 的輪廓用同一組數字。
    static let radii = SIMD2<Float>(1.16, 0.54)
    /// 最高的尖刺（軟上限），仍在視窗內。
    static let ceiling: Float = 0.60
    /// 大鼓的磁場往外傳的速度，與打下當幀就反應的核心半徑。
    static let waveSpeed: Float = 4.4, core: Float = 0.30

    private let anchors: [Anchor]
    private var height: [Float], velocity: [Float], needle: [Float], glint: [Float]
    private(set) var sites: [Site]
    /// 目前最高的一根（ray marching 的上界）。
    private(set) var tallest: Float = 0
    /// 0...1 的平滑磁場強度：越強晶格越密。
    private(set) var density: Float = 0
    private(set) var isSettled = true

    init() {
        var made: [Anchor] = []
        var row = 0
        while row < Self.rows {
            var column = 0
            while column < Self.columns {
                let random = SIMD2(Self.noise(column, row, 1), Self.noise(column, row, 2))
                let shift = row & 1 == 1 ? Self.spacing / 2 : 0
                let grid = Self.origin + SIMD2(Float(column) * Self.spacing + shift, Float(row) * Self.rowPitch)
                let position = grid + (random - 0.5) * Self.spacing * 0.22
                let inside = Self.depth(position)
                let edge = min(1, max(0, (inside - 0.055) / 0.17))
                // 前排壓低，主角站在中後排，前景留一片鏡面。
                let front = exp(-pow((position.y + 0.04) / 0.36, 2))
                made.append(Anchor(position: position, weight: edge * edge * (3 - 2 * edge) * front,
                                   distance: simd_length(position * SIMD2(1, 1.25)),
                                   band: min(1, max(0, 0.5 + position.x / (2 * Self.radii.x * 0.93))), random: random))
                column += 1
            }
            row += 1
        }
        anchors = made
        height = [Float](repeating: 0, count: made.count)
        velocity = height
        needle = height
        glint = height
        sites = [Site](repeating: Site(), count: made.count)
        publish()
    }

    /// 前進一幀；amount 是動態強度（0.5／1／1.6）。drop 是張力與爆點的場面（nil 表示平常）。
    mutating func update(beat: BeatField, values: [Float], amount: Float, drop: FerroDrop? = nil) {
        if let hit = beat.snapHit { strike(hit, amount: amount) }
        let steps = max(1, Int((beat.dt * 120).rounded(.up)))
        let step = beat.dt / Float(steps)
        let punch = 0.62 + 0.38 * amount
        let needleFade = exp(-beat.dt / 0.075), glintFade = exp(-beat.dt / 0.085)
        let quiet = beat.activity <= 0
        var total: Float = 0, index = 0
        while index < values.count {
            total += BeatField.sample(values, index)
            index += 1
        }
        let average = total / Float(max(1, values.count))
        let staged = drop.flatMap { $0.isSettled ? nil : $0 }
        var moving = false
        index = 0
        while index < anchors.count {
            let anchor = anchors[index]
            if anchor.weight > 0 {
                var target = quiet && beat.isAtRest ? 0 : anchor.weight * pull(anchor, beat: beat, values: values, average: average, punch: punch) + needle[index]
                if let staged { target = target * staged.spikes + anchor.weight * staged.pull(at: anchor.position, random: anchor.random) }
                var h = height[index], v = velocity[index], i = 0
                while i < steps {
                    // 竄起時幾乎沒有阻尼（帶一點過衝），回落時像黏稠的液體。
                    let rising = target > h
                    let stiffness: Float = rising ? 4_500 : 300, drag: Float = rising ? 64 : 31
                    v += ((target - h) * stiffness - v * drag) * step
                    h += v * step
                    i += 1
                }
                if !h.isFinite || !v.isFinite { h = 0; v = 0 }
                if target == 0, abs(h) < 4e-4, abs(v) < 8e-3 { h = 0; v = 0 }
                height[index] = h
                velocity[index] = v
                needle[index] *= needleFade
                if needle[index] < 1e-3 { needle[index] = 0 }
                glint[index] *= glintFade
                if glint[index] < 4e-3 { glint[index] = 0 }
                if h != 0 || v != 0 || needle[index] != 0 || glint[index] != 0 { moving = true }
            }
            index += 1
        }
        density = approach(density, quiet ? 0 : min(1, 0.55 * beat.bass + 0.6 * beat.kick), dt: beat.dt, attack: 0.05, release: 0.3)
        isSettled = !moving && density == 0
        publish()
    }

    /// 磁場在這個位置的拉力：頻段、緩慢的呼吸、大鼓的波。
    private func pull(_ anchor: Anchor, beat: BeatField, values: [Float], average: Float, punch: Float) -> Float {
        let raw = BeatField.sample(values, at: anchor.band)
        // 把起伏拉開：比整體突出的頻段才長成高刺，不會整片一樣高。
        let level = min(1, max(0, raw + 0.9 * (raw - average)))
        // Rosensweig 不穩定有門檻：太弱的磁場只有鼓包。
        let shaped = level * level * (1.6 - 0.6 * level)
        let phase = Float(beat.time.truncatingRemainder(dividingBy: 600)) * 0.733_04
        let swell = 0.5 + 0.5 * sin(phase + anchor.position.x * 3.1 + 2 * sin(anchor.position.y * 4 + phase * 0.5))
        var field = shaped * (0.20 + 0.14 * anchor.random.x) + beat.activity * (0.022 + 0.05 * swell * swell * (0.35 + beat.energy))
        var index = 0
        while index < beat.kicks.slots.count {
            let kick = beat.kicks.slots[index]
            let local = kick.age - max(0, anchor.distance - Self.core) / Self.waveSpeed
            if kick.strength > 0, local >= 0, local < 0.8 {
                let reach = 0.46 * exp(-pow(anchor.distance / 0.60, 2)) + 0.13
                field += kick.strength * (0.35 + 0.65 * kick.strength) * punch * reach * (0.82 + 0.36 * anchor.random.y) * exp(-local / 0.12)
            }
            index += 1
        }
        return field
    }

    /// 高頻打擊：強的（小鼓、拍手）在高頻半邊竄出一叢細針；弱的（hi-hat）只點亮一兩根尖端。
    private mutating func strike(_ hit: BeatPulse, amount: Float) {
        let strong = max(0, hit.strength - 0.35) / 0.65
        let center = 0.30 + 0.55 * hit.seed, reach = 0.16 + 0.24 * strong
        let sparkle = 0.22 + 0.72 * Self.fraction(hit.seed * 7.31)
        var nearest = -1, best = Float.infinity, index = 0
        while index < anchors.count {
            let anchor = anchors[index]
            if anchor.weight > 0.12 {
                let away = abs(anchor.position.x - center) / reach
                if strong > 0, away < 1, Self.fraction(anchor.random.x * 13.7 + hit.seed * 5.3) < 0.52 {
                    let size = (1 - away * away) * strong * min(1.4, 0.4 + 0.6 * amount)
                    needle[index] = max(needle[index], 0.34 * size * (0.6 + 0.4 * anchor.random.y) * min(1, anchor.weight * 1.6))
                    glint[index] = max(glint[index], 0.7 * size)
                }
                let offset = abs(anchor.position.x - (sparkle * 2 - 1)) - 0.2 * height[index]
                if offset < best { best = offset; nearest = index }
            }
            index += 1
        }
        if nearest >= 0 { glint[nearest] = max(glint[nearest], (0.35 + 0.65 * hit.strength) * min(1.3, 0.4 + 0.6 * amount)) }
    }

    private mutating func publish() {
        var top: Float = 0, index = 0
        while index < anchors.count {
            let raw = max(-0.03, height[index])
            let h = raw > 0 ? Self.ceiling * (1 - exp(-raw / Self.ceiling)) : raw
            top = max(top, h)
            // 高的尖刺細而銳，低的是圓潤的鼓包；細針更瘦。
            let sharp = min(1, max(0, (h - 0.03) / 0.20)), eased = sharp * sharp * (3 - 2 * sharp)
            let thin = min(1, needle[index] * 6)
            let waist = Self.spacing * (0.40 - 0.13 * eased - 0.06 * thin)
            let round = Self.spacing * (0.62 - 0.55 * eased)
            sites[index] = Site(body: SIMD4(anchors[index].position.x, anchors[index].position.y, h, 1 / waist),
                                tip: SIMD4(round, glint[index], 0, 0))
            index += 1
        }
        tallest = top
    }

    /// 到池邊的近似距離（內部為正）；與 shader 的 `ferro_edge` 相同。
    private static func depth(_ p: SIMD2<Float>) -> Float {
        let q = p / radii, r = max(1e-4, simd_length(q)), angle = atan2(q.y, q.x)
        let outline = 1 + 0.045 * sin(2 * angle + 0.7) + 0.030 * sin(3 * angle + 2.1) + 0.016 * sin(5 * angle + 4.0)
        return (outline - r) * r / max(1e-4, simd_length(q / radii))
    }

    private static func noise(_ x: Int, _ y: Int, _ salt: Int) -> Float { fraction(sin(Float(x) * 12.9898 + Float(y) * 78.233 + Float(salt) * 37.719) * 437.585) }

    private static func fraction(_ value: Float) -> Float { value - value.rounded(.down) }
}
