import PulseFloatCore
import simd

/// 粒子球的編舞：現在是哪個形狀、什麼時候飛去下一個、張力時縮得多緊。粒子本身沒有狀態，全部在著色器裡由這幾個數字算出來。
struct ParticleSphereMotion {
    enum Shape: Int, CaseIterable {
        case sphere, helix, galaxy, lotus, knot, attractor, wormhole
    }

    /// 音樂響著時的巡迴；球是家，隔一輪回來一次。
    static let tour: [Shape] = [.helix, .galaxy, .lotus, .knot, .attractor, .wormhole, .sphere]
    static let bandCount = 48
    /// 至少停留多久（秒）、幾下大鼓（約八小節），以及沒有大鼓的段落最久等多久。
    private static let stay: Float = 13, kicksPerShape = 26, patience: Float = 21
    /// 音樂停止時：先把飛到一半的收尾，再飛回球。加起來兩秒左右。
    private static let hurry: Float = 0.45, homeward: Float = 1.45

    private(set) var from = Shape.sphere
    private(set) var to = Shape.sphere
    /// 這次飛行的進度 0...1；沒有在飛時是 0。
    private(set) var phase: Float = 0
    private(set) var rate: Float = 0
    private(set) var flight = 0
    private var next = 0
    private var held: Float = 0
    private var kicks = 0

    /// 坍縮 0...1 與它的速率。
    private(set) var pull: Float = 0
    private(set) var pullRate: Float = 0
    /// 爆點短片的份量：平常 1，中途沒有聲音時淡到 0，粒子由雲裡提早回到形狀上。
    private(set) var filmWeight: Float = 1
    private(set) var energy: Float = 0
    private(set) var bass: Float = 0
    private(set) var bands = [Float](repeating: 0, count: Self.bandCount)

    var isFlying: Bool { from != to }

    var isSettled: Bool { to == .sphere && !isFlying && pull == 0 && energy == 0 && bass == 0 && bandsAreQuiet }

    private var bandsAreQuiet: Bool {
        var i = 0
        while i < bands.count { if bands[i] != 0 { return false }; i += 1 }
        return true
    }

    mutating func update(_ beat: BeatField, frame: SpectrumFrame) {
        let dt = beat.dt, quiet = frame.isVisuallySilent || beat.activity < 0.35
        energy = approach(energy, quiet ? 0 : beat.energy, dt: dt, attack: 0.10, release: 0.30)
        bass = approach(bass, quiet ? 0 : beat.bass, dt: dt, attack: 0.05, release: 0.22)
        var i = 0
        while i < Self.bandCount {
            let heard = BeatField.resample(frame.values, i, of: Self.bandCount), level = heard < 2e-3 ? 0 : heard
            bands[i] = approach(bands[i], level * level * 0.55 + level * 0.45, dt: dt, attack: 0.018, release: 0.14, snap: 2e-3)
            i += 1
        }

        let before = pull
        if beat.dropHit != nil {
            // 坍縮的點就是爆炸的起點；新的形狀從雲裡凝結出來。
            pull = 0
            to = Self.tour[next]
            from = to
            next = (next + 1) % Self.tour.count
            (phase, rate, held, kicks, filmWeight) = (0, 0, 0, 0, 1)
        } else {
            let wish = quiet ? 0 : beat.tension
            pull = approach(pull, wish * wish * (3 - 2 * wish), dt: dt, attack: 0.14, release: 0.32, snap: 2e-3)
        }
        pullRate = dt > 0 && beat.dropHit == nil ? (pull - before) / dt : 0
        if beat.drop.strength > 0 { filmWeight = quiet ? max(0, filmWeight - dt / 0.8) : filmWeight } else { filmWeight = 1 }
        fly(beat, quiet: quiet)
    }

    private mutating func fly(_ beat: BeatField, quiet: Bool) {
        if isFlying {
            // 音樂越有力飛得越快，約兩秒；大鼓打下時再推一把。
            rate = quiet ? 1 / (to == .sphere ? Self.homeward : Self.hurry) : 0.38 + 0.18 * energy + 0.40 * beat.kick
            phase += rate * beat.dt
            if phase >= 1 { (from, phase, rate, held, kicks) = (to, 0, 0, 0, 0) }
            return
        }
        if quiet {
            if to != .sphere { launch(.sphere) }
            return
        }
        held += beat.dt
        if let hit = beat.kickHit, hit.strength > 0.4 { kicks += 1 }
        guard beat.tension < 0.05, pull < 0.05, beat.drop.strength == 0 else { return }
        // 從球出發的第一次早一點，之後約八小節換一次，踩在大鼓上。
        let ready = held >= Self.stay && kicks >= Self.kicksPerShape || (to == .sphere && held >= 6 && kicks >= 10)
        if ready && beat.kickNow > 0.4 || held >= Self.patience {
            launch(Self.tour[next])
            next = (next + 1) % Self.tour.count
        }
    }

    private mutating func launch(_ shape: Shape) {
        guard shape != to else { held = 0; return }
        (from, to) = (to, shape)
        (phase, rate) = (0, 0)
        flight &+= 1
    }
}
