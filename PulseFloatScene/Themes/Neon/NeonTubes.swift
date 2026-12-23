import Foundation
import PulseFloatCore
import simd

/// 霓虹燈管的 CPU 狀態：每支管子的高度、過壓程度、餘暉，以及沿中線跑的電弧。
/// 值型別、只靠 `frame` 與 dt 前進；靜音後全部收斂到精確的 0。
struct NeonTubes: Sendable {
    /// 每支管子的餘暉由下往上分成幾格。
    static let ghostRows = 40
    /// 電弧從一端跑到另一端的秒數，以及跑完後消散的秒數。
    static let arcTravel: Float = 0.46
    static let arcFade: Float = 0.3
    static let maxArcs = 4

    struct Arc: Sendable, Equatable {
        var age: Float = 0
        var strength: Float
        var seed: Float
        /// +1 由低音端往右，−1 由高音端往左。
        var direction: Float
        /// 走到全長的幾成就熄滅 0...1：真正的大鼓跑完全程，輕的貝斯與 hi-hat 只在自己那一端閃一下。
        var reach: Float

        private var travel: Float { NeonTubes.arcTravel * (0.25 + 0.75 * reach) }
        /// 電弧前端走到的位置 0...1（沿行進方向，先快後慢）。
        var head: Float { reach * (1 - pow(1 - min(1, age / travel), 1.7)) }
        /// 整道電弧的亮度；跑完之後消散。
        var power: Float {
            let left = 1 - min(1, max(0, (age - travel) / NeonTubes.arcFade))
            return strength * left * left
        }
        var isFinished: Bool { age >= travel + NeonTubes.arcFade }
        /// 前端經過行進方向上 position（0...1）之後過了幾秒；還沒到或到不了是負值。
        func since(_ position: Float) -> Float {
            position < reach ? age - travel * (1 - pow(1 - position / reach, 1 / 1.7)) : -1
        }
    }

    private(set) var count = 0
    /// 每支管子：x 高度 0...1、y 過壓 0...約 1.6、z 往上衝的速度 0...1、w 保留。
    private(set) var tubes: [SIMD4<Float>] = []
    /// count × ghostRows 的餘暉亮度 0...1（管子編號在外圈）。
    private(set) var ghosts: [Float] = []
    private(set) var arcs: [Arc] = []
    private(set) var isSettled = true
    private var arcCount = 0
    /// 剛換過管數：這一幀沒有同一支管子的上一刻可比，不算往上衝。
    private var resized = false

    /// 換管數時每支新管子接手相對位置上舊管子的狀態：拖曳改變視窗大小時畫面才不會閃黑、下一幀也不會誤判成過壓。
    mutating func resize(_ count: Int) {
        let wanted = max(1, count), old = self.count
        guard wanted != old else { return }
        let oldTubes = tubes, oldGhosts = ghosts
        self.count = wanted
        tubes = [SIMD4<Float>](repeating: .zero, count: wanted)
        ghosts = [Float](repeating: 0, count: wanted * Self.ghostRows)
        guard old > 0 else { return }
        resized = true
        for index in tubes.indices { tubes[index] = oldTubes[index * old / wanted] }
        for slot in ghosts.indices {
            ghosts[slot] = oldGhosts[slot / Self.ghostRows * old / wanted * Self.ghostRows + slot % Self.ghostRows]
        }
    }

    mutating func update(frame: SpectrumFrame, beat: BeatField, amount: Float) {
        guard count > 0 else { return }
        let dt = beat.dt
        advanceArcs(beat, amount: amount)
        let cool = exp(-dt / 0.1), fade = exp(-dt / 0.13)
        let rows = Float(Self.ghostRows)
        var brightest: Float = 0
        var index = 0
        while index < count {
            // 稍微拉開高低差：大聲時相鄰的管子才不會連成一整塊。
            let raw = BeatField.resample(frame.values, index, of: count)
            let left = BeatField.resample(frame.values, max(0, index - 2), of: count)
            let right = BeatField.resample(frame.values, min(count - 1, index + 2), of: count)
            let shaped = min(1, max(0, raw + 0.5 * (raw - (left + right) / 2))) * (0.5 + 0.5 * raw)
            let height = shaped < 0.002 ? 0 : shaped
            let charge = overvolt(at: (Float(index) + 0.5) / Float(count), tube: index)
            let previous = tubes[index].x
            let surge = max(tubes[index].z * cool, resized ? 0 : min(1, max(0, height - previous) * 9))
            tubes[index] = SIMD4(height, charge, surge < 0.004 ? 0 : surge, 0)
            brightest = max(brightest, max(height, max(charge, tubes[index].z)))
            let lit = height * rows
            var row = 0
            while row < Self.ghostRows {
                let slot = index * Self.ghostRows + row
                let target = min(1, max(0, lit - Float(row)))
                let next = max(target, ghosts[slot] * fade)
                ghosts[slot] = next < 0.004 ? 0 : next
                brightest = max(brightest, ghosts[slot])
                row += 1
            }
            index += 1
        }
        resized = false
        isSettled = brightest == 0 && arcs.isEmpty
    }

    private mutating func advanceArcs(_ beat: BeatField, amount: Float) {
        var index = 0
        while index < arcs.count {
            arcs[index].age += beat.dt
            if arcs[index].isFinished { arcs.remove(at: index) } else { index += 1 }
        }
        // 低頻由低音端往右；強度 0.6 以上的大鼓才跑得完全程。高頻只在高音端短短地閃。
        if let hit = beat.kickHit {
            launch(strength: hit.strength * (0.4 + 0.6 * amount), reach: min(1, 0.12 + 1.5 * hit.strength * hit.strength + 0.6 * hit.strength), direction: 1)
        }
        if let hit = beat.snapHit {
            launch(strength: hit.strength * (0.2 + 0.4 * amount), reach: 0.07 + 0.2 * hit.strength, direction: -1)
        }
    }

    /// 滿了就取代目前最暗的一道，全程的大鼓不會被密集的 hi-hat 擠掉。
    private mutating func launch(strength: Float, reach: Float, direction: Float) {
        arcCount &+= 1
        let seed = (Float(arcCount % 4096) * 0.618_034).truncatingRemainder(dividingBy: 1)
        let arc = Arc(strength: strength, seed: seed, direction: direction, reach: reach)
        guard arcs.count >= Self.maxArcs else { return arcs.append(arc) }
        var faintest = 0, index = 1
        while index < arcs.count {
            if arcs[index].power < arcs[faintest].power { faintest = index }
            index += 1
        }
        arcs[faintest] = arc
    }

    /// 電弧經過時管子短暫過壓：立即變亮、約 0.15 秒退回，只在波前附近輕微閃爍。
    private func overvolt(at position: Float, tube: Int) -> Float {
        var total: Float = 0
        var index = 0
        while index < arcs.count {
            let arc = arcs[index]
            let along = arc.direction > 0 ? position : 1 - position, since = arc.since(along)
            if since > 0 {
                let step = Float(Int(arc.age * 36))
                var noise = sin(Float(tube) * 12.989 + step * 78.233 + arc.seed * 37.719) * 43_758.547
                noise -= noise.rounded(.down)
                // 中途就熄滅的電弧，越接近終點越弱。
                let left = arc.reach < 1 ? min(1, (arc.reach - along) / 0.12) : 1
                total += arc.strength * left * exp(-since / 0.14) * (0.72 + 0.28 * noise)
            }
            index += 1
        }
        return total < 0.004 ? 0 : min(1.6, total)
    }
}
