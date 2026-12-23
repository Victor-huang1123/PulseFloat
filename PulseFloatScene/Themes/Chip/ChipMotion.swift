import PulseFloatCore
import simd

/// 晶片的動態狀態：金屬層被大鼓彈開的高度、鏡頭飄移、訊號流動，以及小鼓觸發的拆線重繞。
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
    static let searchTime: Float = 0.24, traceTime: Float = 0.13, duration: Float = 1.5
    /// 爆點之後多久才再開始重繞：線都接通、確認波也掃完。
    static let regrown: Float = 1.85

    private(set) var bands = [Float](repeating: 0, count: bandCount)
    /// 金屬層往上彈開的比例。
    private(set) var lift: Float = 0
    /// 鏡頭飄移的幅度 0...1（靜止時回到正面）。
    private(set) var sway: Float = 0
    private(set) var flow: Float = 0
    private(set) var traffic: Float = 0
    private(set) var active: [Reroute] = []
    /// 張力（低通過）；爆點時停在當下的值，分區由那個狀態上電。
    private(set) var gate: Float = 0
    /// 每一條可重繞的線目前使用哪一個候選。
    private(set) var current: [Int]
    private var sinceReroute: Float = 1

    init(netCount: Int) { current = [Int](repeating: 0, count: netCount) }

    var isSettled: Bool { lift == 0 && gate == 0 && sway == 0 && traffic == 0 && active.isEmpty && bands.allSatisfy { $0 == 0 } }

    mutating func update(frame: SpectrumFrame, beat: BeatField, amount: Float) {
        let dt = beat.dt
        var i = 0
        while i < Self.bandCount {
            let value = BeatField.resample(frame.values, i, of: Self.bandCount)
            bands[i] = approach(bands[i], value < 1e-3 ? 0 : value, dt: dt, attack: 0.02, release: 0.16)
            i += 1
        }
        lift *= exp(-dt / 0.13)
        if lift < 0.002 { lift = 0 }
        if let hit = beat.kickHit { lift = max(lift, hit.strength * hit.strength * (0.18 + 0.15 * amount)) }
        // 靜音後 activity 會停在極小的非零值，當成 0 才會收斂。
        let presence = beat.activity < 0.01 ? 0 : min(1, beat.activity * 2)
        sway = approach(sway, presence, dt: dt, attack: 2.5, release: 0.38, snap: 0.004)
        traffic = approach(traffic, presence * min(1, 0.35 + 0.9 * beat.energy), dt: dt, attack: 0.1, release: 0.25, snap: 0.003)
        flow += dt * presence * (16 + 34 * beat.energy)
        // 光點全部熄滅時才歸零：每條線的光點位置都由 flow 推算，播放中歸零會整批跳動。
        if traffic == 0, flow > 36_000 { flow = 0 }

        if beat.drop.strength > 0 {
            if beat.drop.age > 1 { gate = 0 }
        } else {
            gate = approach(gate, beat.tension, dt: dt, attack: 0.22, release: 0.45, snap: 0.004)
        }
        // 爆點把所有的線都拆掉重長：進行中的重繞直接定案，長完之前也不再開始新的。
        if beat.dropHit != nil { active.removeAll(keepingCapacity: true) }

        i = active.count - 1
        while i >= 0 {
            active[i].age += dt
            if active[i].age >= Self.duration { active.remove(at: i) }
            i -= 1
        }
        sinceReroute = min(1, sinceReroute + dt)
        if let hit = beat.snapHit, hit.strength > 0.3, sinceReroute > 0.18, beat.drop.strength == 0 || beat.drop.age > Self.regrown { ripUp(hit) }
    }

    /// 強的小鼓拆三條，弱的拆一條；同時最多六條，密集的 hi-hat 不會堆成一團。
    private mutating func ripUp(_ hit: BeatPulse) {
        guard !current.isEmpty else { return }
        let wanted = hit.strength > 0.8 ? 3 : hit.strength > 0.55 ? 2 : 1
        var made = 0, tries = 0
        while made < wanted, tries < current.count, active.count < 6 {
            // 候選依分區輪流排列：每次跳 7 條，三條線分散在晶片各處。
            let net = (Int(hit.seed * 997) + tries * 7) % current.count
            tries += 1
            if active.contains(where: { $0.net == net }) { continue }
            let next = (current[net] + 1) % Self.candidates
            active.append(Reroute(net: net, from: current[net], to: next, strength: hit.strength))
            current[net] = next
            made += 1
        }
        if made > 0 { sinceReroute = 0 }
    }
}
