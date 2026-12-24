import Foundation
import simd

/// 夜空裡的煙火（設計點座標，y 向下）：平常就有幾發在升空，大鼓引爆最高的那一發。
/// 這裡只決定何時、何地、哪一種花；每顆火花的位置是 `CityShaders` 裡的解析解。
struct CityFireworks {
    /// 花型；數值與 shader 的 KIND_* 相同。
    enum Kind: Int { case peony = 0, willow, ring, palm, crossette, chrysanthemum, jet, crackle }

    struct Shell {
        var from: SIMD2<Float>
        var apex: SIMD2<Float>
        var climb: Float
        var age: Float = 0
        var seed: Float
        /// 引爆後經過的秒數；負值表示還在飛。引爆後只剩升空的光跡慢慢消失。
        var spent: Float = -1

        /// 0 剛離地、1 到頂；之後沿同一條拋物線落下並熄滅。
        var progress: Float { age / climb }
        var position: SIMD2<Float> {
            let s = progress, rise = 1 - (1 - s) * (1 - s)
            return SIMD2(from.x + (apex.x - from.x) * min(1.3, s), from.y + (apex.y - from.y) * rise)
        }
        var isOver: Bool { spent >= 0 ? spent > 0.5 : progress > 1.42 }
    }

    struct Burst {
        var kind: Kind
        var center: SIMD2<Float>
        var radius: Float
        var strength: Float
        var seed: Float
        var life: Float
        /// 主色與花蕊在三色配色裡的編號。
        var tone: Int
        var age: Float = 0
        /// 時間倍率：天空擠的時候，舊的花快一點退場。
        var rate: Float = 1
    }

    static let burstLimit = 8
    private(set) var shells: [Shell] = []
    private(set) var bursts: [Burst] = []
    private(set) var crackles: [Burst] = []
    /// 地標兩側的噴花；一次只有一組。
    private(set) var jets: Burst?

    private var random = CityRandom(seed: 0xF19E_0A25)
    private var size = SIMD2<Float>(402, 155)
    private var untilLaunch: Float = 0
    private var sinceJets: Float = 10, sinceHit: Float = 10
    /// 最近大鼓的密度（每秒強拍數的平滑值）。
    private var density: Float = 0
    private var lastKind = Kind.crossette
    private var tone = 0
    private var onsetWasLow = true

    var isEmpty: Bool { shells.isEmpty && bursts.isEmpty && crackles.isEmpty && jets == nil }

    /// 畫面的設計尺寸；只影響之後發射的煙火。
    mutating func resize(_ size: SIMD2<Float>) { self.size = size }

    /// holding：張力與爆點的開頭不發射新的煙火；打擊仍然會開花。muted：跨年的演出中，只讓已經在天上的燒完。
    mutating func update(beat: BeatField, amount: Float, holding: Bool = false, muted: Bool = false) {
        // activity 一往下掉就停止發射，尾音裡不再有新的煙火。
        let dt = beat.dt, playing = beat.activity > 0.6
        advance(dt, playing: playing)
        if muted { return }
        if let hit = beat.kickHit {
            kick(hit, amount: amount)
        } else if beat.onset > 0.45, onsetWasLow, sinceHit > 0.55, playing {
            // 沒有鼓的安靜段落：由鋼琴、吉他的起音輕輕點開。
            detonate(strength: (0.16 + 0.2 * beat.onset) * (1 - 0.35 * beat.tension), amount: amount, gentle: true)
            sinceHit = 0
        }
        onsetWasLow = beat.onset < 0.25
        if let hit = beat.snapHit, hit.strength > 0.45 { crackle(hit, amount: amount) }
        launch(dt, playing: playing && !holding, energy: beat.energy)
    }

    private mutating func advance(_ dt: Float, playing: Bool) {
        sinceJets += dt
        sinceHit += dt
        density *= exp(-dt / 1.1)
        // 音樂停了：剩下的花稍微加快，三秒內回到寧靜的夜空。
        let hurry: Float = playing ? 1 : 1.3
        var i = 0
        while i < shells.count {
            if shells[i].spent >= 0 { shells[i].spent += dt } else { shells[i].age += dt * hurry }
            i += 1
        }
        shells.removeAll { $0.isOver }
        i = 0
        while i < bursts.count { bursts[i].age += dt * bursts[i].rate * hurry; i += 1 }
        bursts.removeAll { $0.age >= $0.life }
        i = 0
        while i < crackles.count { crackles[i].age += dt; i += 1 }
        crackles.removeAll { $0.age >= $0.life }
        if var live = jets {
            live.age += dt
            jets = live.age >= live.life ? nil : live
        }
    }

    // MARK: - 打擊

    private mutating func kick(_ hit: BeatPulse, amount: Float) {
        sinceHit = 0
        density += hit.strength
        detonate(strength: hit.strength, amount: amount, gentle: false)
        if hit.strength > 0.82, sinceJets > 1.75 {
            sinceJets = 0
            jets = Burst(kind: .jet, center: SIMD2(size.x * CityLayout.landmark, size.y * CityLayout.waterline), radius: 46 * (0.75 + 0.25 * amount),
                         strength: hit.strength, seed: hit.seed, life: 1.05, tone: tone)
        }
    }

    /// 引爆已經飛得夠高的那一發；沒有的話直接在空中開花，並補上它的升空光跡。
    private mutating func detonate(strength: Float, amount: Float, gentle: Bool) {
        var best = -1, height: Float = .infinity, i = 0
        while i < shells.count {
            let shell = shells[i]
            if shell.spent < 0, shell.progress > 0.42, shell.position.y < height { best = i; height = shell.position.y }
            i += 1
        }
        if best < 0 {
            var shell = makeShell()
            shell.age = shell.climb * 0.9
            shells.append(shell)
            best = shells.count - 1
        }
        shells[best].spent = 0
        let crowd = min(1, max(0, (density - 1.6) / 3))
        let scale = (0.78 + 0.22 * amount) * (1 - 0.24 * crowd)
        let kind = gentle ? (random.next() < 0.5 ? .willow : .peony) : nextKind(strength)
        // 光跡稀疏的花型要開得更大才壓得住場面。
        let spread: Float = kind == .palm || kind == .crossette ? 1.18 : 1
        let life: Float = switch kind {
        case .willow: 2.3
        case .chrysanthemum: 1.9
        case .palm: 1.7
        case .crossette: 1.6
        case .ring: 1.45
        default: 1.6
        }
        var burst = Burst(kind: kind, center: shells[best].position, radius: (10 + 33 * pow(strength, 1.2)) * scale * spread * random.next(0.88...1.08),
                          strength: strength, seed: random.next(), life: life * (0.62 + 0.38 * strength) * (1 - 0.18 * crowd), tone: tone)
        burst.center.y = max(burst.center.y, burst.radius * 0.72 + 6)
        tone = (tone + 1 + (random.next() < 0.3 ? 1 : 0)) % 3
        // 新的一發開花時，其他的稍微讓開；滿了就拿掉最接近尾聲的。
        i = 0
        while i < bursts.count { bursts[i].rate = min(2.4, bursts[i].rate + 0.20 * strength * (0.5 + crowd)); i += 1 }
        if bursts.count >= Self.burstLimit {
            var oldest = 0
            i = 1
            while i < bursts.count {
                if bursts[i].age / bursts[i].life > bursts[oldest].age / bursts[oldest].life { oldest = i }
                i += 1
            }
            bursts.remove(at: oldest)
        }
        bursts.append(burst)
    }

    private mutating func nextKind(_ strength: Float) -> Kind {
        // 弱的一下只開乾淨的小花，複雜的花型留給重拍。
        let choices: [Kind] = strength < 0.5 ? Self.small : Self.large
        var pick = choices[min(choices.count - 1, Int(random.next() * Float(choices.count)))]
        if pick == lastKind { pick = choices[((choices.firstIndex(of: pick) ?? 0) + 1) % choices.count] }
        lastKind = pick
        return pick
    }
    private static let small: [Kind] = [.peony, .ring, .chrysanthemum]
    private static let large: [Kind] = [.chrysanthemum, .willow, .peony, .palm, .crossette, .chrysanthemum, .ring]

    /// 小鼓：在最近一朵花的外圍（或地標上空）碎裂的銀花。
    private mutating func crackle(_ hit: BeatPulse, amount: Float) {
        var center = SIMD2(size.x * random.next(0.14...0.86), random.next(28...58))
        if let host = bursts.last, random.next() < 0.7 {
            let turn = random.next() * 2 * .pi
            center = host.center + SIMD2(cos(turn), 0.7 * sin(turn)) * host.radius * 1.05
        }
        center.y = min(66, max(14, center.y))
        if crackles.count >= 5 { crackles.removeFirst() }
        crackles.append(Burst(kind: .crackle, center: center, radius: (6 + 7 * hit.strength) * (0.75 + 0.25 * amount), strength: hit.strength,
                              seed: random.next(), life: 0.42, tone: 0))
    }

    // MARK: - 升空

    private mutating func launch(_ dt: Float, playing: Bool, energy: Float) {
        guard playing else { return }
        untilLaunch -= dt
        var climbing = 0, i = 0
        while i < shells.count {
            if shells[i].spent < 0, shells[i].progress < 0.9 { climbing += 1 }
            i += 1
        }
        let wanted = energy > 0.18 || density > 0.5 ? 2 : 1
        guard climbing < wanted, untilLaunch <= 0 else { return }
        shells.append(makeShell())
        untilLaunch = 0.16 + 0.22 * random.next()
    }

    /// 選一個離其他花最遠的位置。
    private mutating func makeShell() -> Shell {
        var best = SIMD2<Float>(size.x * 0.5, 44), widest: Float = -1, i = 0
        while i < 9 {
            let spot = SIMD2(size.x * random.next(0.10...0.90), size.y * random.next(0.20...0.35))
            var gap: Float = 1e3, k = 0
            while k < bursts.count { gap = min(gap, abs(bursts[k].center.x - spot.x) + 20 * bursts[k].age / bursts[k].life); k += 1 }
            k = 0
            while k < shells.count { gap = min(gap, abs(shells[k].apex.x - spot.x)); k += 1 }
            if gap > widest { widest = gap; best = spot }
            i += 1
        }
        return Shell(from: SIMD2(best.x + random.next(-16...16), size.y * CityLayout.waterline - 12), apex: best,
                     climb: random.next(1.0...1.35), seed: random.next())
    }
}
