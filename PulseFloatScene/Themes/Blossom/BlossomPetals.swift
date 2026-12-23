import PulseFloatCore
import simd

/// 離開枝頭的花瓣：滑翔、失速、翻面，落到水面留下一圈漣漪，漂一會兒再淡掉。
struct BlossomPetals {
    /// 給 GPU 的一片：x、y、大小、模糊；兩個翻轉角、方向、不透明度。
    struct Quad: BitwiseCopyable {
        var place = SIMD4<Float>.zero
        var pose = SIMD4<Float>.zero
    }

    private struct Petal {
        var position, velocity: SIMD2<Float>
        var phase, rate, angle, size: Float
        /// 0 遠、1 貼近鏡頭。
        var near: Float
        /// 落在水面的高度。
        var landing: Float
        var age: Float = 0
        /// 0 還在空中，之後是落水後的秒數。
        var afloat: Float = 0
    }

    static let ringCount = 12
    /// 一直浮在水面上的幾片（靜止時也在）。
    private static let resting = 110
    private static let limit = 900

    private(set) var quads: [Quad]
    private(set) var count = BlossomPetals.resting
    /// x、y、經過秒數、強度。
    private(set) var rings = [SIMD4<Float>](repeating: .zero, count: BlossomPetals.ringCount)

    private var petals: [Petal] = []
    private var floating: [Quad] = []
    private var random = BlossomRandom(5)
    private var debt: Float = 0
    private var nextRing = 0

    init() {
        petals.reserveCapacity(Self.limit)
        var random = BlossomRandom(9)
        for index in 0..<Self.resting {
            let depth = pow(random.next(), 1.3), y = 0.815 + 0.145 * depth
            var x = random.next(0.15, 2.45)
            x += 0.10 * sin(x * 8)
            if index >= 70 {
                // 落在苔上的花瓣。
                x = 1.76 + 0.50 * random.next(-1, 1) * random.next(0.4, 1)
                let hill = 0.055 * pow(1 - pow((x - 1.76) / 0.56, 2), 0.8)
                floating.append(Quad(place: SIMD4(x, 0.803 - hill * random.next(0.05, 0.9), 0.0085, 0),
                                     pose: SIMD4(0, 9, random.next(0, 6.28), 0.9)))
                continue
            }
            floating.append(Quad(place: SIMD4(x, y, 0.008 + 0.012 * depth, 0),
                                 pose: SIMD4(random.next(0, 6.28), 9, random.next(0, 6.28), 0.55 + 0.4 * random.next())))
        }
        quads = [Quad](repeating: Quad(), count: Self.resting + Self.limit)
        fill(beat: BeatField(), presence: 0)
    }

    var isSettled: Bool { petals.isEmpty && rings.allSatisfy { $0.w == 0 } }

    mutating func update(beat: BeatField, wind: BlossomWind, tree: BlossomTree, amount: Float, capacity: Float) {
        let dt = beat.dt
        guard wind.presence > 0 else {
            if !isSettled {
                petals.removeAll(keepingCapacity: true)
                for i in rings.indices { rings[i] = .zero }
            }
            fill(beat: beat, presence: 0)
            return
        }
        release(beat: beat, wind: wind, tree: tree, amount: amount, room: Int(Float(Self.limit) * capacity))
        move(beat: beat, hush: wind.hush, dt: dt)
        var i = 0
        while i < rings.count {
            rings[i].z += dt
            if rings[i].z > 1.5 { rings[i] = .zero }
            i += 1
        }
        fill(beat: beat, presence: wind.presence)
    }

    // MARK: - 離枝

    private mutating func release(beat: BeatField, wind: BlossomWind, tree: BlossomTree, amount: Float, room: Int) {
        guard beat.activity > 0.01, beat.dt > 0 else { return }
        // 平常零星飄落；屏息時不再有新的花瓣。
        debt += beat.dt * (10 + 16 * beat.energy) * beat.activity * (1 - wind.hush) * amount
        while debt >= 1 {
            debt -= 1
            let strand = Int(random.next() * Float(tree.strands.count) * 0.999)
            shed(strand, from: wind, push: .zero, room: room)
        }
        var k = 0
        let kicks = beat.kicks.slots
        while k < kicks.count {
            let kick = kicks[k]
            if kick.strength > 0.15 {
                let front = kick.age * BlossomWind.speed, last = max(-1, kick.age - beat.dt) * BlossomWind.speed
                var s = 0
                while s < tree.strands.count {
                    let offset = tree.strands[s].root.x - BlossomTree.trunk.x, distance = abs(offset)
                    // 陣風的前緣剛經過的枝條。
                    if distance <= front, distance > last || kick.age == 0 {
                        var wanted = 0.55 * kick.strength * kick.strength * amount
                        while wanted > 0 {
                            if random.next() < wanted {
                                let power = kick.strength * random.next(0.25, 0.85)
                                shed(s, from: wind, push: SIMD2((offset < 0 ? -1 : 1) * power, -0.16 * power), room: room)
                            }
                            wanted -= 1
                        }
                    }
                    s += 1
                }
            }
            k += 1
        }
        if let snap = beat.snapHit, snap.strength > 0.45 {
            // 被照亮的那幾簇花噴出一小把花瓣。
            var c = 0
            while c < 2 {
                let spot = tree.flash(snap.seed, c)
                var n = Int(5 * snap.strength * amount)
                while n > 0 {
                    let turn = random.next(0, 6.28)
                    shed(spot.strand, from: wind, push: SIMD2(cos(turn), sin(turn) - 0.4) * random.next(0.10, 0.34), room: room, along: spot.along)
                    n -= 1
                }
                c += 1
            }
        }
    }

    private mutating func shed(_ strand: Int, from wind: BlossomWind, push: SIMD2<Float>, room: Int, along: Float? = nil) {
        guard petals.count < room else { return }
        let t = along ?? random.next(0.15, 1)
        let node = wind.nodes[strand * BlossomTree.stride + min(BlossomTree.segments, Int(t * Float(BlossomTree.segments)))]
        let near = random.next(), close = near > 0.975
        petals.append(Petal(
            position: SIMD2(node.x + random.next(-0.02, 0.02), node.y + random.next(-0.02, 0.02)), velocity: push,
            phase: random.next(0, 6.28), rate: random.next(2.6, 4.6), angle: random.next(0, 6.28),
            size: close ? random.next(0.060, 0.105) : 0.0075 + 0.0125 * near * near, near: near,
            landing: close ? 1.2 : 0.808 + 0.15 * near))
    }

    // MARK: - 飛行

    private mutating func move(beat: BeatField, hush: Float, dt: Float) {
        let breeze = beat.wave(0.41) * 0.030, time = 1 - 0.8 * hush
        let burst = beat.dropHit?.strength ?? 0
        var i = 0
        while i < petals.count {
            var p = petals[i]
            p.age += dt
            if burst > 0 {
                let away = p.position - SIMD2(1.3, 0.5)
                p.velocity += SIMD2(-away.y * 1.6 + away.x * 0.8, away.x * 0.7 - 0.3) * burst * (0.7 + p.near)
            }
            if p.afloat > 0 {
                p.afloat += dt
                p.position.x += (p.velocity.x * exp(-p.afloat * 3) + breeze * 0.4) * dt
            } else {
                p.phase += p.rate * time * dt
                // 往一側滑翔時沉得慢，停在兩端失速、翻面、掉一段。
                let glide = cos(p.phase), stall = 1 - glide * glide
                let fall = (0.055 + 0.075 * p.near) * (0.55 + 1.1 * stall) * (1 - hush) - 0.045 * hush * (0.5 + p.near)
                let sway = glide * (0.055 + 0.03 * p.near) * time + breeze
                let drag = 1 - exp(-dt * 2.6)
                p.velocity += (SIMD2(sway, fall) - p.velocity) * drag
                p.position += p.velocity * dt
                p.angle += glide * 1.5 * time * dt
                if p.position.y >= p.landing {
                    p.afloat = dt
                    if p.near < 0.975 { ripple(p) }
                }
            }
            if p.afloat > 1.8 || p.position.y > 1.1 || p.age > 12 || abs(p.position.x - 1.3) > 1.6 || !p.position.x.isFinite {
                petals[i] = petals[petals.count - 1]
                petals.removeLast()
            } else {
                petals[i] = p
                i += 1
            }
        }
    }

    private mutating func ripple(_ p: Petal) {
        rings[nextRing] = SIMD4(p.position.x, p.landing, 0, 0.5 + 0.5 * p.near)
        nextRing = (nextRing + 1) % Self.ringCount
    }

    private mutating func fill(beat: BeatField, presence: Float) {
        var i = 0
        while i < Self.resting {
            quads[i] = floating[i]
            // 只有音樂在時才慢慢漂；乘上 presence，停下來一定回到同一個位置。
            if i < 70 { quads[i].place.x += beat.wave(0.13, Double(i)) * 0.014 * presence }
            i += 1
        }
        count = Self.resting + petals.count
        while i < count {
            let p = petals[i - Self.resting]
            let blur: Float = p.near > 0.975 ? 1 : 0
            let sink = p.afloat > 0 ? 1 - min(1, p.afloat / 1.8) : 1
            quads[i] = Quad(place: SIMD4(p.position.x, p.position.y, p.size, blur),
                            pose: SIMD4(p.phase, p.afloat > 0 ? 9 : p.phase * 1.7 + p.near * 9, p.angle, min(1, p.age * 7) * sink * presence))
            i += 1
        }
    }
}
