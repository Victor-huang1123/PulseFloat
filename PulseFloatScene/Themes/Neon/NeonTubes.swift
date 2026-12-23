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
    static let arcFade: Float = 0.34

    struct Arc: Sendable, Equatable {
        var age: Float
        var strength: Float
        var seed: Float
        /// +1 由低音端往右，−1 由高音端往左。
        var direction: Float

        /// 電弧前端走到的位置 0...1（沿行進方向，先快後慢）。
        var head: Float { 1 - pow(1 - min(1, age / NeonTubes.arcTravel), 1.7) }
        /// 整道電弧的亮度。
        var power: Float {
            let tail = min(1, max(0, (age - NeonTubes.arcTravel) / NeonTubes.arcFade))
            return strength * (1 - tail) * (1 - tail)
        }
        /// 前端經過行進方向上 position（0...1）的時刻。
        static func arrival(_ position: Float) -> Float { NeonTubes.arcTravel * (1 - pow(max(0, 1 - position), 1 / 1.7)) }
    }

    private(set) var count = 0
    /// 每支管子：x 高度 0...1、y 過壓 0...約 1.6、z 往上衝的速度 0...1、w 保留。
    private(set) var tubes: [SIMD4<Float>] = []
    /// count × ghostRows 的餘暉亮度 0...1（管子編號在外圈）。
    private(set) var ghosts: [Float] = []
    private(set) var arcs: [Arc] = []
    private(set) var isSettled = true
    private var arcCount = 0

    mutating func resize(_ count: Int) {
        let wanted = max(1, count)
        guard wanted != self.count else { return }
        self.count = wanted
        tubes = [SIMD4<Float>](repeating: .zero, count: wanted)
        ghosts = [Float](repeating: 0, count: wanted * Self.ghostRows)
    }

    mutating func update(frame: SpectrumFrame, beat: BeatField, strikes: StrikeSplitter, amount: Float) {
        guard count > 0 else { return }
        let dt = beat.dt
        advanceArcs(dt: dt, strikes: strikes, amount: amount)
        let cool = exp(-dt / 0.1), fade = exp(-dt / 0.13)
        let rows = Float(Self.ghostRows)
        var brightest: Float = 0
        var index = 0
        while index < count {
            // 稍微拉開高低差：大聲時相鄰的管子才不會連成一整塊。
            let raw = StrikeSplitter.resample(frame.values, index, of: count)
            let left = StrikeSplitter.resample(frame.values, max(0, index - 2), of: count)
            let right = StrikeSplitter.resample(frame.values, min(count - 1, index + 2), of: count)
            let shaped = min(1, max(0, raw + 0.5 * (raw - (left + right) / 2))) * (0.5 + 0.5 * raw)
            let height = shaped < 0.002 ? 0 : shaped
            let charge = overvolt(at: (Float(index) + 0.5) / Float(count), tube: index)
            let previous = tubes[index].x
            let surge = max(tubes[index].z * cool, min(1, max(0, height - previous) * 9))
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
        isSettled = brightest == 0 && arcs.isEmpty
    }

    private mutating func advanceArcs(dt: Float, strikes: StrikeSplitter, amount: Float) {
        var index = 0
        while index < arcs.count {
            arcs[index].age += dt
            if arcs[index].age >= Self.arcTravel + Self.arcFade { arcs.remove(at: index) } else { index += 1 }
        }
        // 鼓由低音端往右，響弦由高音端往左；只有夠強的起音才放電。
        if strikes.kick > 0.5 { launch(strength: strikes.kick * (0.4 + 0.6 * amount), direction: 1) }
        if strikes.snap > 0.72 { launch(strength: strikes.snap * (0.3 + 0.45 * amount), direction: -1) }
    }

    private mutating func launch(strength: Float, direction: Float) {
        if arcs.count >= 3 { arcs.removeFirst() }
        arcCount &+= 1
        let seed = (Float(arcCount % 4096) * 0.618_034).truncatingRemainder(dividingBy: 1)
        arcs.append(Arc(age: 0, strength: strength, seed: seed, direction: direction))
    }

    /// 電弧經過時管子短暫過壓：立即變亮、約 0.15 秒退回，只在波前附近輕微閃爍。
    private func overvolt(at position: Float, tube: Int) -> Float {
        var total: Float = 0
        var index = 0
        while index < arcs.count {
            let arc = arcs[index]
            let along = arc.direction > 0 ? position : 1 - position
            let since = arc.age - Arc.arrival(along)
            if since > 0 {
                let step = Float(Int(arc.age * 36))
                var noise = sin(Float(tube) * 12.989 + step * 78.233 + arc.seed * 37.719) * 43_758.547
                noise -= noise.rounded(.down)
                total += arc.strength * exp(-since / 0.14) * (0.72 + 0.28 * noise)
            }
            index += 1
        }
        return total < 0.004 ? 0 : min(1.6, total)
    }
}
