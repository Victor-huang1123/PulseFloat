import PulseFloatCore
import simd

/// 風與光：每條垂枝是四個關節的阻尼擺，陣風由樹幹往兩側跑，下段比上段慢半拍；頻段的光由枝頭往下點亮。
struct BlossomWind {
    /// 陣風的速度（每秒幾個畫面高）：0.35 秒吹到兩側。
    static let speed: Float = 4.3
    /// 爆點的震波快得多：命中的那一幀已經掃到樹幹旁的枝條，0.2 秒內到兩端。與 MSL 的 `shockFront` 相同。
    static func shock(_ age: Float) -> Float { 0.17 + 6.6 * age }
    static let joints = 4
    private static let columns = 40

    /// 每條垂枝 `BlossomTree.stride` 格：節點（x、y、角度、0），最後一格是（亮度、順序、頻段位置、層）。
    private(set) var nodes: [SIMD4<Float>]
    /// 地燈 0...1。
    private(set) var lamp: Float = 1
    /// 屏息 0...1（張力，平滑過）。
    private(set) var hush: Float = 0
    /// 音樂在不在 0...1；時間推動的一切都乘上它，停下來之後的畫面才和一打開時相同。
    private(set) var presence: Float = 0

    private let strands: [BlossomTree.Strand]
    private var angles: [Float]
    private var speeds: [Float]
    private var levels = [Float](repeating: 0, count: BlossomWind.columns)
    private var settled = false

    init(tree: BlossomTree) {
        strands = tree.strands
        nodes = [SIMD4<Float>](repeating: .zero, count: strands.count * BlossomTree.stride)
        angles = [Float](repeating: 0, count: strands.count * Self.joints)
        speeds = angles
        pose()
        settled = true
    }

    var isSettled: Bool { settled }

    mutating func update(beat: BeatField, values: [Float], amount: Float) {
        let dt = beat.dt, playing = beat.activity > 0.01
        presence = min(1, max(0, presence + (playing ? dt / 0.4 : -dt / 1.9)))
        hush = approach(hush, beat.tension, dt: dt, attack: 0.10, release: 0.12)
        let dropping = beat.drop.strength > 0 && beat.drop.age < 1.55
        let wanted: Float = dropping ? 0.10 : (1 - (playing ? 0.60 * presence : 0)) * (1 - 0.94 * hush)
        lamp = approach(lamp, wanted, dt: dt, attack: 0.17, release: 0.18)
        if settled && !playing && beat.isAtRest { return }

        var mean: Float = 0, column = 0
        while column < Self.columns {
            mean += BeatField.resample(values, column, of: Self.columns) / Float(Self.columns)
            column += 1
        }
        column = 0
        while column < Self.columns {
            // 拉開相鄰頻段的差距：安靜的只亮枝頭，響的一路亮到枝梢。
            let raw = BeatField.resample(values, column, of: Self.columns)
            let clear = max(0, raw * 0.86 + (raw - mean) * 0.9)
            let target = min(1, clear * (0.42 + 0.60 * clear)) * (playing ? 1 : 0) * (1 - 0.88 * hush)
            levels[column] = approach(levels[column], target, dt: dt, attack: 0.035, release: 0.20)
            column += 1
        }
        swing(beat: beat, amount: amount, dt: dt, playing: playing)
        pose()
        settled = !playing && beat.isAtRest && presence == 0 && lamp == 1 && hush == 0 && isStill
    }

    private var isStill: Bool {
        var index = 0
        while index < angles.count {
            if angles[index] != 0 || speeds[index] != 0 { return false }
            index += 1
        }
        index = 0
        while index < levels.count {
            if levels[index] != 0 { return false }
            index += 1
        }
        return true
    }

    private func level(at band: Float) -> Float {
        let x = band * Float(Self.columns - 1), i = min(Self.columns - 2, max(0, Int(x)))
        return levels[i] + (levels[i + 1] - levels[i]) * (x - Float(i))
    }

    private mutating func swing(beat: BeatField, amount: Float, dt: Float, playing: Bool) {
        guard dt > 0 else { return }
        let steps = max(1, Int((dt / 0.0085).rounded(.up))), part = dt / Float(steps)
        let kicks = beat.kicks.slots, breath = beat.angle(0.62), rustle = beat.angle(2.3)
        // 靜音後擺得短一點、停得快一點：剛被震波甩到最高的枝條也要在 3 秒內垂直停好。
        let damping: Float = playing ? 3.4 : 13, tight: Float = playing ? 1 : 1.8
        let blast = beat.drop.strength > 0 ? Self.shock(beat.drop.age) : -1
        let swept = beat.dropHit == nil ? Self.shock(beat.drop.age - dt) : 0
        var s = 0
        while s < strands.count {
            let strand = strands[s], offset = strand.root.x - BlossomTree.trunk.x
            let side = max(-1, min(1, offset * 9)), delay = abs(offset) / Self.speed
            let stiffness = tight * 24 / (0.35 + strand.length * 1.5)
            let loudness = level(at: strand.band)
            let phase = strand.root.x * 1.9, own = strand.seed * 6.28
            var parent: Float = 0, j = 0
            while j < Self.joints {
                let i = s * Self.joints + j, depth = Float(j + 1) / Float(Self.joints), late = Float(j) * 0.030
                var push: Float = 0, k = 0
                while k < kicks.count {
                    let kick = kicks[k]
                    let x = (kick.age - delay - late) / 0.15
                    if kick.strength > 0, x >= 0, x < 1 {
                        push += kick.strength * (0.25 + 0.75 * kick.strength) * (1 - x) * (1 - x)
                    }
                    k += 1
                }
                // 屏息時枝梢失去重量，微微張開。
                var force = push * side * (0.75 + 0.5 * strand.seed) * 105 * amount + hush * side * stiffness * 0.20
                let idle = Float(sin(breath - Double(phase + late * 5))) * 0.030 + Float(sin(rustle + Double(own - late * 9))) * 0.045 * loudness * amount
                force += idle * stiffness * presence
                force *= depth
                var a = angles[i], v = speeds[i], step = 0
                // 震波剛掃過的枝條往外甩起來，越往枝梢甩得越快。
                if abs(offset) <= blast, abs(offset) > swept || beat.dropHit != nil { v += side * beat.drop.strength * (5 + 12 * depth) * (0.75 + 0.5 * strand.seed) }
                while step < steps {
                    v += (force - stiffness * a + 34 * (parent - a) * (j == 0 ? 0 : 1) - damping * v) * part
                    a += v * part
                    step += 1
                }
                if !a.isFinite || !v.isFinite { a = 0; v = 0 }
                if !playing && abs(a) < 6e-4 && abs(v) < 4e-3 && force == 0 { a = 0; v = 0 }
                angles[i] = max(-1.5, min(1.5, a))
                speeds[i] = v
                parent = a
                j += 1
            }
            s += 1
        }
    }

    /// 由枝頭往下一節一節接起來，枝條的長度不變。
    private mutating func pose() {
        var s = 0
        while s < strands.count {
            let strand = strands[s], base = s * BlossomTree.stride, part = strand.length / Float(BlossomTree.segments)
            var p = strand.root, i = 0
            while i < BlossomTree.segments {
                let x = Float(i) / Float(BlossomTree.segments) * Float(Self.joints)
                let j = min(Self.joints - 1, Int(x)), f = x - Float(j)
                let from = j == 0 ? 0 : angles[s * Self.joints + j - 1], to = angles[s * Self.joints + j]
                let angle = strand.angles[i] + from + (to - from) * f
                nodes[base + i] = SIMD4(p.x, p.y, angle, 0)
                p += SIMD2(sin(angle), cos(angle)) * part
                i += 1
            }
            nodes[base + i] = SIMD4(p.x, p.y, nodes[base + i - 1].z, 0)
            nodes[base + i + 1] = SIMD4(level(at: strand.band), strand.order, strand.band, Float(strand.layer))
            s += 1
        }
    }
}
