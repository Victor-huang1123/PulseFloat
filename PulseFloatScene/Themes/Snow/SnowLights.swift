import PulseFloatCore
import simd

/// 雪夜的燈：每幀把燈泡串、聖誕樹的燈、吊飾、星星排成三段四邊形（光、雪面的光池、本體），一次上傳。
struct SnowLights {
    struct Sprite: BitwiseCopyable {
        var place, look, color: SIMD4<Float>
    }

    private enum Kind: Float { case wire = 0, lamp, bulb, bauble, star, hoop, glint }

    /// 0..<lightEnd 是光、lightEnd..<poolEnd 是光池、之後是本體。
    private(set) var sprites: [Sprite] = []
    private(set) var lightEnd = 0
    private(set) var poolEnd = 0

    init() { sprites.reserveCapacity(420) }

    mutating func fill(layout: SnowLayout, motion: SnowMotion, beat: BeatField, colors: SnowColors, amount: Float, detail: Int) {
        sprites.removeAll(keepingCapacity: true)
        let ring = SnowMotion.ring(beat), size = Float(SnowLayout.lampCount), lively = motion.air
        let star = starPower(motion: motion, beat: beat, amount: amount)

        // 光
        var i = 0
        while i < SnowLayout.lampCount {
            let lamp = lamp(i, layout: layout, motion: motion, beat: beat, ring: ring)
            add(lamp.at + SIMD2(0, 5), SIMD2(repeating: 5 + 7 * min(1.5, lamp.power)), .wire, 0, colors.lamp((Float(i) + 0.5) / size), 0.12 + 1.25 * lamp.power)
            i += 1
        }
        i = 0
        while i < layout.chain.count {
            let bulb = layout.chain[i], power = chainPower(bulb, layout: layout, motion: motion, beat: beat, amount: amount, ring: ring)
            add(bulb.position, SIMD2(repeating: 3.2 + 1.6 * min(1.6, power)), .wire, 0, colors.chain(i), 0.62 * power)
            i += 1
        }
        add(layout.star, SIMD2(repeating: 12 + 13 * star), .wire, 0, colors.gold, 0.32 + 0.50 * star)
        let windows = windowPower(motion: motion, beat: beat, ring: ring, layout: layout)
        let house = layout.cabin
        add(house + SIMD2(4.4, -8) , SIMD2(9, 7), .wire, 0, colors.gold * SIMD3(1, 0.70, 0.40), 0.85 * windows)
        add(house + SIMD2(19, -8), SIMD2(9, 7), .wire, 0, colors.gold * SIMD3(1, 0.70, 0.40), 0.85 * windows)
        add(house + SIMD2(-18, -19), SIMD2(7, 6), .wire, 0, colors.gold * SIMD3(1, 0.70, 0.40), 0.6 * windows)
        lightEnd = sprites.count

        // 光池：每顆燈泡在正下方的雪坡上投一片自己的顏色；窗光拉長在屋前；聖誕樹腳下一圈暖光。
        i = 0
        while i < SnowLayout.lampCount {
            let lamp = lamp(i, layout: layout, motion: motion, beat: beat, ring: ring)
            let q = lamp.at.x / layout.width, y = SnowLayout.line(2, q) + 9
            add(SIMD2(lamp.at.x, y), SIMD2(15, 10), .wire, 0, colors.lamp((Float(i) + 0.5) / size), 0.05 + 0.80 * lamp.power)
            i += 1
        }
        add(house + SIMD2(11, 7), SIMD2(36, 10), .wire, 0, colors.gold * SIMD3(1, 0.62, 0.28), 2.4 * windows)
        add(house + SIMD2(-20, 5), SIMD2(15, 6), .wire, 0, colors.gold * SIMD3(1, 0.62, 0.28), 1.1 * windows)
        let foot = SnowMotion.cascade(beat, along: 0.98) * amount
        add(SIMD2(layout.hero.x, layout.hero.y + 1), SIMD2(layout.hero.w * 1.75, 12), .wire, 0, colors.gold * SIMD3(1, 0.80, 0.54),
            (0.22 + 0.45 * motion.fill + 0.7 * foot) * motion.gate(order: 0.1, distance: 100, ring: ring))
        poolEnd = sprites.count

        // 本體
        let steps = SnowLayout.lampCount * 2
        var last = hang(layout.wire(0), layout: layout, beat: beat, amount: amount)
        i = 1
        while i <= steps {
            let next = hang(layout.wire(Float(i) / Float(steps)), layout: layout, beat: beat, amount: amount), d = next - last, long = max(0.1, simd_length(d))
            sprites.append(Sprite(place: SIMD4((last.x + next.x) / 2, (last.y + next.y) / 2, long / 2 + 0.15, 0.55), look: SIMD4(d.x / long, d.y / long, Kind.wire.rawValue, 0),
                                  color: SIMD4(colors.gold, 1)))
            last = next
            i += 1
        }
        i = 0
        while i < layout.baubles.count {
            let ball = layout.baubles[i], spark = glint(ball.seed, beat: beat)
            add(ball.position, SIMD2(repeating: 1.55 + 0.75 * ball.seed), .bauble, ball.seed, colors.tones[i % 3], 0.35 * spark * amount)
            i += 1
        }
        i = 0
        while i < layout.chain.count {
            let bulb = layout.chain[i], power = chainPower(bulb, layout: layout, motion: motion, beat: beat, amount: amount, ring: ring)
            let twinkle = 1 + 0.12 * lively * beat.wave(2.4, Double(bulb.seed) * 40)
            add(bulb.position, SIMD2(repeating: 2.5 + 0.9 * min(1.5, power)), .bulb, bulb.seed, colors.chain(i), power * twinkle)
            i += 1
        }
        i = 0
        while i < beat.kicks.slots.count {
            let hit = beat.kicks.slots[i]
            if hit.strength > 0.3, hit.age < 0.44 {
                let along = SnowMotion.front(hit), half = SnowLayout.reach(along) * layout.hero.w * 1.12 + 1.5
                add(SIMD2(layout.hero.x, layout.hero.y - layout.hero.z * (0.97 - 0.88 * along) + half * 0.26), SIMD2(half, half * 0.30) / 0.86, .hoop, 0, colors.gold,
                    hit.strength * hit.strength * min(1.3, 0.45 + 0.55 * amount) * (1 - SnowMotion.smooth(0.74, 1.0, along)))
            }
            i += 1
        }
        i = 0
        while i < SnowLayout.lampCount {
            let lamp = lamp(i, layout: layout, motion: motion, beat: beat, ring: ring)
            add(hang(lamp.at, layout: layout, beat: beat, amount: amount) + SIMD2(0, 4.6 * swell(lamp.power)), SIMD2(3.6, 5.0) * swell(lamp.power), .lamp, 0, colors.lamp((Float(i) + 0.5) / size), 0.16 + 0.95 * lamp.power)
            i += 1
        }
        let rays: Float = 13 + 27 * star
        add(layout.star, SIMD2(repeating: rays), .star, rays / 5.2, colors.gold, min(1.6, star))
        if detail > 0 { sparkle(layout: layout, beat: beat, colors: colors, amount: amount, detail: detail) }
    }

    // MARK: - 亮度

    /// 亮的燈泡略大一點，頻譜的高低看得更清楚。
    private func swell(_ power: Float) -> Float { 0.92 + 0.24 * min(1.2, power) }

    private func lamp(_ i: Int, layout: SnowLayout, motion: SnowMotion, beat: BeatField, ring: Float) -> (at: SIMD2<Float>, power: Float) {
        let at = layout.wire((Float(i) + 0.5) / Float(SnowLayout.lampCount)), distance = simd_length(at - layout.star)
        let order = 1 - distance / max(1, layout.width * 0.62), level = motion.lamps[i]
        let gate = motion.gate(order: order, distance: distance, ring: ring)
        return (at, gate * (0.07 + 0.26 * (1 - motion.air) + 1.45 * pow(level, 2.6) + 0.35 * beat.kick * beat.kick * max(0, 1 - Float(i) / 7) + 0.9 * motion.flash(distance: distance, ring: ring, strength: beat.drop.strength)))
    }

    private func chainPower(_ bulb: SnowLayout.Bulb, layout: SnowLayout, motion: SnowMotion, beat: BeatField, amount: Float, ring: Float) -> Float {
        let height = 1 - bulb.along, distance = bulb.along * layout.hero.z
        let filled = SnowMotion.smooth(height - 0.08, height + 0.04, motion.fill * 1.08)
        let gate = motion.gate(order: 0.12 + 0.88 * height, distance: distance, ring: ring)
        let value = 0.40 + 0.24 * (1 - motion.air) + 0.36 * filled + 1.7 * amount * SnowMotion.cascade(beat, along: bulb.along) + 0.9 * motion.flash(distance: distance, ring: ring, strength: beat.drop.strength)
        return gate * value * (0.16 + 0.84 * bulb.front)
    }

    func starPower(motion: SnowMotion, beat: BeatField, amount: Float) -> Float {
        var power = 0.22 + 0.10 * motion.fill + 1.0 * amount * beat.kick * beat.kick
        power += 0.95 * motion.tension * motion.tension
        if beat.drop.strength > 0 { power += beat.drop.strength * (1.7 * exp(-beat.drop.age * 3.4) + 0.35 * max(0, 1 - beat.drop.age / 2)) }
        return min(2.4, power)
    }

    func windowPower(motion: SnowMotion, beat: BeatField, ring: Float, layout: SnowLayout) -> Float {
        let distance = simd_length(layout.cabin - layout.star)
        let gate = motion.gate(order: 0.72, distance: distance, ring: ring)
        return (0.72 + 0.10 * motion.fill + 0.16 * beat.kick + 0.4 * motion.flash(distance: distance, ring: ring, strength: beat.drop.strength)) * (0.10 + 0.90 * gate)
    }

    /// 高頻打擊時哪幾顆吊飾在閃：每一下換一批。
    private func glint(_ seed: Float, beat: BeatField) -> Float {
        var best: Float = 0, i = 0
        while i < beat.snaps.slots.count {
            let hit = beat.snaps.slots[i]
            if hit.strength > 0, hit.age < 0.28 {
                let turn = seed + hit.seed * 5.3, pick = turn - turn.rounded(.down)
                if pick < 0.12 + 0.36 * hit.strength { best = max(best, hit.strength * (1 - hit.age / 0.28)) }
            }
            i += 1
        }
        return best
    }

    /// 雪面的冰晶與吊飾上的星芒。
    private mutating func sparkle(layout: SnowLayout, beat: BeatField, colors: SnowColors, amount: Float, detail: Int) {
        var i = 0
        while i < layout.baubles.count {
            let ball = layout.baubles[i], spark = glint(ball.seed, beat: beat)
            if spark > 0.02 { add(ball.position + SIMD2(0.5, -0.6), SIMD2(repeating: 3 + 6.5 * spark), .glint, 0, lifted(colors.tones[i % 3], 0.5), spark * min(1.3, 0.5 + 0.6 * amount)) }
            i += 1
        }
        i = 0
        while i < beat.snaps.slots.count {
            let hit = beat.snaps.slots[i]
            if hit.strength > 0, hit.age < 0.42 {
                let count = Int((detail > 1 ? 16 : 9) * (0.35 + 0.65 * hit.strength)), key = Int(hit.seed * 9_973)
                var k = 0
                while k < count {
                    let a = SnowLayout.hash(k, key), b = SnowLayout.hash(k, key + 1), c = SnowLayout.hash(k, key + 2)
                    let t = (hit.age + 0.02 - 0.10 * c) / 0.30
                    if t > 0, t < 1 {
                        let x = (0.07 + 0.86 * a) * layout.width, top = SnowLayout.line(2, a) + 3, shine = (t < 0.15 ? t / 0.15 : (1 - t) / 0.85)
                        add(SIMD2(x, top + (142 - top) * b), SIMD2(repeating: (2.2 + 4.2 * c) * (0.6 + 0.4 * hit.strength)), .glint, 0,
                            simd_mix(SIMD3(0.80, 0.90, 1), colors.lamp(a), SIMD3(repeating: 0.45)), shine * (0.45 + 0.55 * hit.strength) * min(1.2, 0.45 + 0.6 * amount))
                    }
                    k += 1
                }
            }
            i += 1
        }
    }

    private func hang(_ point: SIMD2<Float>, layout: SnowLayout, beat: BeatField, amount: Float) -> SIMD2<Float> {
        let end = min(1, min(point.x, layout.width - point.x) / 30 - 0.2)
        return point + SIMD2(0, 2.0 * amount * max(0, end) * SnowMotion.swing(beat, distance: abs(point.x - layout.star.x)))
    }

    private mutating func add(_ at: SIMD2<Float>, _ radius: SIMD2<Float>, _ kind: Kind, _ seed: Float, _ color: SIMD3<Float>, _ power: Float) {
        sprites.append(Sprite(place: SIMD4(at.x, at.y, radius.x, radius.y), look: SIMD4(1, 0, kind.rawValue, seed), color: SIMD4(color, power)))
    }
}

/// 雪夜的顏色：夜永遠是深藍、窗與星永遠是暖光，配色只染燈泡、吊飾與極光。
struct SnowColors {
    var tones = [SIMD3<Float>](repeating: SIMD3(repeating: 1), count: 3)
    var gold = SIMD3<Float>(1, 0.79, 0.44)
    var sky = SIMD3<Float>(0.10, 0.19, 0.40)
    let neutral: Bool

    init(_ id: PaletteID) {
        neutral = id == .mono || id == .graphite || id == .lab
        let base = luminous(id, saturation: 0.62, boost: 0.35, light: neutral ? 0.82 : 0.95)
        tones = [base.0, base.1, base.2]
        let middle = (base.0 + base.1 + base.2) / 3
        if neutral {
            // 銀與金白：低音偏暖、高音偏冷，燈泡才不會是一排灰點。
            tones = [SIMD3(1, 0.86, 0.66), SIMD3(0.97, 0.95, 0.92), SIMD3(0.76, 0.85, 1)]
            gold = SIMD3(1, 0.84, 0.58)
            sky = SIMD3(0.12, 0.17, 0.29)
        } else {
            sky = simd_mix(sky, middle * SIMD3(0.24, 0.24, 0.44), SIMD3(repeating: 0.26))
        }
    }

    func lamp(_ t: Float) -> SIMD3<Float> {
        t < 0.5 ? simd_mix(tones[0], tones[1], SIMD3(repeating: t * 2)) : simd_mix(tones[1], tones[2], SIMD3(repeating: t * 2 - 1))
    }

    /// 聖誕樹的燈串以暖光為主，每三顆夾一顆配色。
    func chain(_ i: Int) -> SIMD3<Float> { i % 3 == 1 ? tones[i / 3 % 3] : simd_mix(gold, SIMD3(1, 0.70, 0.34), SIMD3(repeating: i % 2 == 0 ? 0.2 : 0.55)) }
}
