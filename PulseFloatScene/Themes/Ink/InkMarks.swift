import Foundation
import PulseFloatCore
import simd

/// 打擊留在畫上的東西：大鼓的墨滴與推開霧的風、小鼓驚起的鳥與筆尖甩出的墨點、hi-hat 的雨點漣漪。
/// 座標是畫心：x 0...1（左到右）、y 0...1（上到下）；大小是畫紙高度的比例。
struct InkMarks {
    /// 暈開的墨：spot 是 x、y、半徑、經過秒數；look 是濃度、樣式 0...3、旋轉、顏色 0...1。
    struct Bloom: BitwiseCopyable {
        var spot = SIMD4<Float>.zero, look = SIMD4<Float>.zero
    }

    /// 一隻鳥或一點飛墨：place 是 x、y、大小、角度；look 是種類（0 鳥、1 墨點）、振翅相位、濃度、拉長。
    struct Sprite: BitwiseCopyable {
        var place = SIMD4<Float>.zero, look = SIMD4<Float>.zero
    }

    private struct Bird {
        var start = SIMD2<Float>.zero, velocity = SIMD2<Float>.zero
        var size: Float = 0, age: Float = 0, delay: Float = 0, rate: Float = 0, phase: Float = 0
    }

    private struct Speck {
        var place = SIMD2<Float>.zero
        var size: Float = 0, angle: Float = 0, stretch: Float = 1, age: Float = 0, density: Float = 0
    }

    static let bloomLife: Float = 2.5
    private static let birdLife: Float = 1.9, speckLife: Float = 1.1, ringLife: Float = 0.95, gustLife: Float = 1.6

    /// 落墨處：多半在天空的留白，偶爾在水面；左右輪流，避開日月、印章與古松。
    private static let spots: [SIMD2<Float>] = [SIMD2(0.46, 0.22), SIMD2(0.24, 0.17), SIMD2(0.86, 0.20), SIMD2(0.33, 0.87), SIMD2(0.56, 0.17),
                                                SIMD2(0.10, 0.20), SIMD2(0.36, 0.20)]

    private(set) var blooms = [Bloom](repeating: Bloom(), count: 5)
    /// x、y、經過秒數、強度（0 是空格）。
    private(set) var gusts = [SIMD4<Float>](repeating: .zero, count: 6)
    private(set) var rings = [SIMD4<Float>](repeating: .zero, count: 8)
    private(set) var sprites: [Sprite] = []
    private var birds = [Bird](repeating: Bird(), count: 20)
    private var specks = [Speck](repeating: Speck(), count: 36)
    private var bloomCursor = 0, gustCursor = 0, ringCursor = 0, birdCursor = 0, speckCursor = 0
    private var bloomCount = 0, sinceBloom: Float = 10, sinceBirds: Float = 10
    /// 小舟：上下起伏與傾斜（阻尼彈簧），由大鼓推動。
    private(set) var boat = SIMD2<Float>.zero
    private var boatVelocity = SIMD2<Float>.zero
    private var living = false

    init() { sprites.reserveCapacity(birds.count + specks.count) }

    var isAtRest: Bool { !living && boat == .zero && boatVelocity == .zero }

    mutating func update(beat: BeatField, ridges: InkRidges, amount: Float) {
        advance(beat.dt)
        if let hit = beat.kickHit { strike(hit, inkless: beat.dropHit != nil, amount: amount) }
        if let hit = beat.snapHit { scatter(hit, ridges: ridges, amount: amount, flock: beat.drop.strength > 0 && beat.drop.age < 1.9) }
        rebuildSprites()
    }

    // MARK: - 打擊

    private mutating func strike(_ hit: BeatPulse, inkless: Bool, amount: Float) {
        let spot = Self.spots[bloomCount % Self.spots.count] + (SIMD2(hit.seed, Self.scramble(hit.seed)) - 0.5) * SIMD2(0.06, 0.05)
        gusts[gustCursor] = SIMD4(spot.x, spot.y, 0, min(1.5, hit.strength * (0.45 + 0.55 * amount)))
        gustCursor = (gustCursor + 1) % gusts.count
        boatVelocity += SIMD2(0.30, hit.seed > 0.5 ? 1.5 : -1.5) * hit.strength * amount
        living = true
        // 弱的一下（多半是貝斯）只推動霧；爆點有自己的一筆。
        guard hit.strength >= 0.5, !inkless else { return }
        // 拍子越密，墨滴越小。
        let room = min(1, 0.62 + 0.45 * max(0, sinceBloom - 0.25))
        let radius = (0.20 + 0.17 * hit.strength) * room * (0.78 + 0.22 * amount)
        blooms[bloomCursor] = Bloom(spot: SIMD4(spot.x, spot.y, radius, 0),
                                    look: SIMD4(min(1.15, hit.strength * (0.70 + 0.30 * amount)), Float(bloomCount % 4), hit.seed * 6.283, Self.scramble(hit.seed + 0.3)))
        bloomCursor = (bloomCursor + 1) % blooms.count
        bloomCount &+= 1
        sinceBloom = 0
        // 落下時濺出的幾點細墨。
        var i = 0
        while i < 6 {
            let r = Self.scramble(hit.seed + Float(i) * 0.137), angle = Float(i) * 1.047 + r * 1.1
            let reach = radius * (0.85 + 0.75 * r)
            add(Speck(place: spot + SIMD2(cos(angle) * 0.38, sin(angle)) * reach, size: 0.0035 + 0.007 * r * hit.strength, angle: angle,
                      stretch: 1.2 + 0.9 * r, density: 0.75 * hit.strength))
            i += 1
        }
    }

    private mutating func scatter(_ hit: BeatPulse, ridges: InkRidges, amount: Float, flock: Bool) {
        living = true
        let r = Self.scramble(hit.seed)
        rings[ringCursor] = SIMD4(0.06 + 0.88 * hit.seed, 0.80 + 0.16 * r, 0, hit.strength * (0.6 + 0.4 * amount))
        ringCursor = (ringCursor + 1) % rings.count
        // 鶴群在飛的時候，小鳥先不出來。
        guard hit.strength >= 0.55, !flock else { return }
        if sinceBirds > 0.85 {
            sinceBirds = 0
            // 從前山的稜線上驚起，往空曠的右上方飛。
            let x = 0.14 + 0.50 * hit.seed, top = 0.735 - ridges.height(layer: 0, at: x)
            let count = 3 + Int((hit.strength * amount * 2).rounded())
            var i = 0
            while i < min(6, count) {
                let q = Self.scramble(hit.seed + Float(i) * 0.31), w = Self.scramble(q + 0.17)
                birds[birdCursor] = Bird(start: SIMD2(x + (q - 0.5) * 0.05, max(0.20, top) - 0.01 - 0.03 * w),
                                         velocity: SIMD2(0.095 + 0.060 * q, -0.13 - 0.09 * w) , size: 0.024 + 0.016 * w, age: 0,
                                         delay: Float(i) * 0.035, rate: 5.2 + 2.2 * q, phase: w)
                birdCursor = (birdCursor + 1) % birds.count
                i += 1
            }
        } else {
            // 筆尖甩出的一道飛白：同方向、越遠越細。
            let origin = SIMD2(0.18 + 0.62 * hit.seed, 0.16 + 0.34 * r), heading = -0.5 + (r - 0.5) * 1.6
            var i = 0
            while i < 5 {
                let q = Self.scramble(hit.seed + Float(i) * 0.23), along = 0.03 + 0.045 * Float(i) + 0.02 * q
                add(Speck(place: origin + SIMD2(cos(heading) * 0.38, sin(heading)) * along + SIMD2(0, (q - 0.5) * 0.035),
                          size: (0.0075 - 0.0010 * Float(i)) * (0.6 + 0.6 * q), angle: heading, stretch: 1.6 + 1.8 * q, density: 0.6 * hit.strength))
                i += 1
            }
        }
    }

    private mutating func add(_ speck: Speck) {
        specks[speckCursor] = speck
        speckCursor = (speckCursor + 1) % specks.count
    }

    // MARK: - 時間

    private mutating func advance(_ dt: Float) {
        sinceBloom = min(10, sinceBloom + dt)
        sinceBirds = min(10, sinceBirds + dt)
        boatVelocity += (boat * -46 - boatVelocity * 3.4) * dt
        boat += boatVelocity * dt
        if simd_length(boat) < 0.004, simd_length(boatVelocity) < 0.03 { boat = .zero; boatVelocity = .zero }
        guard living else { return }
        living = false
        var i = 0
        while i < blooms.count {
            if blooms[i].look.x > 0 {
                blooms[i].spot.w += dt
                if blooms[i].spot.w >= Self.bloomLife { blooms[i] = Bloom() } else { living = true }
            }
            i += 1
        }
        Self.age(&gusts, by: dt, life: Self.gustLife, living: &living)
        Self.age(&rings, by: dt, life: Self.ringLife, living: &living)
        i = 0
        while i < birds.count {
            if birds[i].size > 0 {
                birds[i].age += dt
                if birds[i].age >= Self.birdLife { birds[i] = Bird() } else { living = true }
            }
            i += 1
        }
        i = 0
        while i < specks.count {
            if specks[i].size > 0 {
                specks[i].age += dt
                if specks[i].age >= Self.speckLife { specks[i] = Speck() } else { living = true }
            }
            i += 1
        }
    }

    private static func age(_ pulses: inout [SIMD4<Float>], by dt: Float, life: Float, living: inout Bool) {
        var i = 0
        while i < pulses.count {
            if pulses[i].w > 0 {
                pulses[i].z += dt
                if pulses[i].z >= life { pulses[i] = .zero } else { living = true }
            }
            i += 1
        }
    }

    private mutating func rebuildSprites() {
        sprites.removeAll(keepingCapacity: true)
        var i = 0
        while i < birds.count {
            let b = birds[i], t = b.age - b.delay
            i += 1
            guard b.size > 0, t >= 0 else { continue }
            // 起飛時往上衝、拍得快，之後放平滑翔。
            let place = b.start + SIMD2(b.velocity.x * t, b.velocity.y * (1 - exp(-t * 1.7)) / 1.1)
            let fade = min(1, (Self.birdLife - b.age) / 0.7) * min(1, 0.55 + t * 8)
            sprites.append(Sprite(place: SIMD4(place.x, place.y, b.size * min(1, 0.7 + t * 2), -0.10 + 0.12 * b.phase),
                                  look: SIMD4(0, (b.phase + t * b.rate).truncatingRemainder(dividingBy: 1), fade, 1)))
        }
        i = 0
        while i < specks.count {
            let s = specks[i]
            i += 1
            guard s.size > 0 else { continue }
            let fade = 1 - s.age / Self.speckLife
            sprites.append(Sprite(place: SIMD4(s.place.x, s.place.y, s.size, s.angle), look: SIMD4(1, 0, s.density * fade * fade, s.stretch)))
        }
    }

    private static func scramble(_ x: Float) -> Float {
        let y = x * 91.345 + 0.317
        let z = (y - y.rounded(.down)) * 47.853
        return z - z.rounded(.down)
    }
}
