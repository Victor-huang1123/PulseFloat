import PulseFloatCore
import simd

/// 晶片的動態狀態：大鼓讓金屬層張開又落回、鏡頭飄移、訊號流動、沿 pad 跑的光，以及偶爾一次的拆線重繞。
struct ChipMotion {
    /// 一次拆線重繞；age 走完 `duration` 就定案。
    struct Reroute: Equatable {
        var net: Int
        var from: Int
        var to: Int
        var age: Float = 0
        var strength: Float
    }

    static let bandCount = 64, candidates = 3
    /// 搜尋波前碰到終點、新路徑長回起點、整段結束的時間（秒）。
    static let searchTime: Float = 0.45, traceTime: Float = 0.35, duration: Float = 1.8
    /// 兩次重繞至少隔多久。
    static let rerouteGap: Float = 2
    /// 爆點之後多久才再開始重繞：線都接通、確認波也掃完。
    static let regrown: Float = 1.85

    private(set) var bands = [Float](repeating: 0, count: bandCount)
    private(set) var city: ChipCity
    /// 鏡頭飄移的幅度 0...1（靜止時回到正面）。
    private(set) var sway: Float = 0
    /// 演奏中 0...1：反射光隨它調暗。不跟拍子走，畫面才不會跟著忽明忽暗。
    private(set) var playing: Float = 0
    private(set) var flow: Float = 0
    private(set) var traffic: Float = 0
    /// 沿 pad 跑的光：位置（繞一圈是 1）與亮度。
    private(set) var lap: Float = 0
    private(set) var shimmer: Float = 0
    private var shimmerTarget: Float = 0
    private(set) var active: Reroute?
    /// 張力（低通過）；爆點時停在當下的值，分區由那個狀態上電。
    private(set) var gate: Float = 0
    /// 每一條可重繞的線目前使用哪一個候選。
    private(set) var current: [Int]
    private var sinceReroute = rerouteGap

    init(netCount: Int, buildings: [ChipBuilding]) {
        current = [Int](repeating: 0, count: netCount)
        city = ChipCity(buildings: buildings)
    }

    var isSettled: Bool {
        gate == 0 && sway == 0 && playing == 0 && traffic == 0 && shimmer == 0 && shimmerTarget == 0 && active == nil && city.isStill
            && bands.allSatisfy { $0 == 0 }
    }

    mutating func update(frame: SpectrumFrame, beat: BeatField) {
        let dt = beat.dt
        var i = 0
        while i < Self.bandCount {
            let value = BeatField.resample(frame.values, i, of: Self.bandCount)
            bands[i] = approach(bands[i], value < 1e-3 ? 0 : value, dt: dt, attack: 0.02, release: 0.16)
            i += 1
        }
        city.update(bands: bands, dt: dt)
        // 靜音後 activity 會停在極小的非零值，當成 0 才會收斂。
        let presence = beat.activity < 0.01 ? 0 : min(1, beat.activity * 2)
        sway = approach(sway, presence, dt: dt, attack: 2.5, release: 0.38, snap: 0.004)
        playing = approach(playing, presence, dt: dt, attack: 0.5, release: 0.35, snap: 0.003)
        traffic = approach(traffic, presence * min(1, 0.35 + 0.9 * beat.energy), dt: dt, attack: 0.1, release: 0.25, snap: 0.003)
        flow += dt * presence * (16 + 34 * beat.energy)
        // 光點全部熄滅時才歸零：每條線的光點位置都由 flow 推算，播放中歸零會整批跳動。
        if traffic == 0, flow > 36_000 { flow = 0 }

        // 每一下高頻把光重新點亮；光本身以固定的速度沿著 pad 走，不跳位置。
        shimmerTarget = max(shimmerTarget * exp(-dt / 0.22), beat.snapNow)
        if shimmerTarget < 0.004 { shimmerTarget = 0 }
        shimmer = approach(shimmer, shimmerTarget, dt: dt, attack: 0.035, release: 0.12, snap: 0.003)
        lap = shimmer == 0 && presence == 0 ? 0 : (lap + dt * 0.13).truncatingRemainder(dividingBy: 1)

        if beat.drop.strength > 0 {
            if beat.drop.age > 1 { gate = 0 }
        } else {
            gate = approach(gate, beat.tension, dt: dt, attack: 0.22, release: 0.45, snap: 0.004)
        }
        advanceReroute(beat)
    }

    /// 一下大鼓讓金屬層張開的樣子 0...1：約 75 ms 升到最高、300 ms 落回，兩端都是平的。
    static func hop(_ age: Float) -> Float {
        age < rise ? ChipDrop.smooth(age / rise) : 1 - ChipDrop.smooth((age - rise) / fall)
    }
    static let rise: Float = 0.075, fall: Float = 0.31
    private static let shares: [Float] = [0.13, 0.24, 0.40, 0.54, 0.86, 1.0]

    /// 第 layer 層（0...5）被大鼓抬高多少單位。上層抬得多、先動，下層晚一點點跟上，像拉開的手風琴；力度以平方計。
    func lift(layer: Int, beat: BeatField, amount: Float) -> Float {
        let delay = 0.004 * Float(5 - layer)
        var rest: Float = 1, i = 0
        while i < beat.kicks.slots.count {
            let kick = beat.kicks.slots[i]
            // 爆點那一下由大場面自己展開，不重複抬。
            if kick.strength > 0, beat.drop.strength == 0 || abs(kick.age - beat.drop.age) > 1e-3 {
                // 連續幾下疊在一起時往上限靠近，不會越跳越高。
                rest *= 1 - kick.strength * kick.strength * Self.hop(max(0, kick.age - delay))
            }
            i += 1
        }
        return (1 - rest) * Self.shares[min(5, max(0, layer))] * (1.0 + 0.9 * amount)
    }

    /// 只有夠重的小鼓才重繞，一次一條，隔兩秒以上。
    private mutating func advanceReroute(_ beat: BeatField) {
        sinceReroute = min(Self.rerouteGap, sinceReroute + beat.dt)
        if var item = active {
            item.age += beat.dt
            active = item.age < Self.duration ? item : nil
        }
        // 爆點把所有的線都拆掉重長：進行中的重繞直接定案，長完之前也不再開始新的。
        if beat.dropHit != nil { active = nil }
        guard let hit = beat.snapHit, hit.strength > 0.6, active == nil, sinceReroute >= Self.rerouteGap, !current.isEmpty,
              beat.tension == 0, beat.drop.strength == 0 || beat.drop.age > Self.regrown else { return }
        let net = min(current.count - 1, Int(hit.seed * Float(current.count))), next = (current[net] + 1) % Self.candidates
        active = Reroute(net: net, from: current[net], to: next, strength: hit.strength)
        current[net] = next
        sinceReroute = 0
    }
}
