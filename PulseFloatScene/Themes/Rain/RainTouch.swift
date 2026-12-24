import Foundation
import simd

/// 手指在起霧的玻璃上：擦出的痕跡、指印，和被推到邊緣、往下流的水。座標以窗高為 1。
///
/// 全部疊在原本的雨上面：被擦掉的雨滴只是藏起來，霧爬回來時凝結在原處。原本的雨因此一步也沒有走偏，
/// 沒有音樂時一定回得到同一個畫面。
struct RainTouch {
    /// 擦過的一小段（膠囊形）；age 0...1，到 1 完全起霧。drawn 是這一段畫了幾秒。
    struct Mark: BitwiseCopyable {
        var a: SIMD2<Float>, b: SIMD2<Float>
        var r: Float, age: Float = 0, drawn: Float = 0
    }

    /// 指印；time 是按下後的秒數，age 0...1。
    struct Print: BitwiseCopyable {
        var place: SIMD2<Float>, seed: Float
        var time: Float = 0, age: Float = 0
    }

    /// 這一幀的玻璃。
    struct Glass {
        /// 寬高比、水流動的快慢 0...1（沒有音樂是 0）、張力 0...1、水幕的下緣（沒有時是負的）、效果的強弱。
        var aspect: Float, flow: Float, haze: Float, sheet: Float, amount: Float
    }

    /// 霧爬回來的秒數：有音樂時慢慢來；沒有音樂時要在 3 秒內回到原來的畫面。
    private static let slow: Float = 7, quick: Float = 2.4, deadline: Float = 2.55
    /// 指印的半寬（窗高的倍數）。
    static let pad: Float = 0.082
    static let ringStart: Float = 0.05, ringSpeed: Float = 2.4

    private(set) var isActive = true
    private(set) var marks: [Mark] = []
    private(set) var prints: [Print] = []
    /// 手指推出來的水。
    private(set) var spill: RainDrops
    /// 手指：x、y、有多用力 0...1、擦過的半徑。
    private(set) var finger = SIMD4<Float>.zero
    private(set) var sway = SIMD2<Float>.zero
    private var aspect: Float
    /// 每顆原本的雨滴藏起來多久了（x：0...1，1 是照常）；y 是那一顆的亂數，同一格換了別顆就不算。
    private var veils: [SIMD2<Float>] = []
    private var isTouching = false
    /// 按下之後手指離開玻璃，走遠了才重新擦：指印留得下來。
    private var lifted: SIMD2<Float>?
    /// 手上推著多少水（半徑的三次方），離下一顆水珠還有多遠。
    private var carried: Float = 0, untilBead: Float = 0.02
    /// 沒有音樂也沒有人碰的秒數。
    private var quiet: Float = 0
    private var isShaken = false

    init(aspect: Float, seed: Int) {
        self.aspect = aspect
        spill = RainDrops(emptyWithSeed: UInt32(truncatingIfNeeded: seed &* 7919 &+ 0x51ED), aspect: aspect)
        marks.reserveCapacity(256)
        veils = [SIMD2<Float>](repeating: SIMD2(1, 0), count: RainDrops.capacity)
    }

    // MARK: 每幀

    mutating func update(_ pointer: PointerField, glass: Glass, rain: inout RainDrops, dt: Float) {
        resize(to: glass.aspect)
        let unit = SIMD2(aspect / pointer.size.x, 1 / pointer.size.y), to = pointer.position * unit
        dry(dt, glass, rain)

        // 視窗大的時候手指相對小一點；劃得越快，擦得越窄。
        let scale = min(1.15, max(0.55, pow(155 / pointer.size.y, 0.45)))
        let reach = 0.102 * scale * (0.62 + 0.38 * pointer.presence) * (1.08 - 0.28 * pointer.pace)
        if let place = lifted, simd_distance(place, to) > 2.2 * Self.pad * scale { (lifted, isTouching) = (nil, false) }
        if pointer.presence > 0, lifted == nil {
            let from = isTouching ? pointer.previous * unit : to
            if from != to || !isTouching {
                mark(from: from, to: to, radius: reach, dt: dt)
                wipe(from: from, to: to, radius: reach, pad: Self.pad * scale, calm: pointer.calm, rain)
            }
        }
        isTouching = pointer.presence > 0
        finger = SIMD4(to.x, to.y, lifted == nil ? pointer.presence * min(1, pointer.speed / 160) : 0, reach)
        if let press = pointer.press { stamp(press * unit, scale: scale, number: pointer.pressCount, calm: pointer.calm, amount: glass.amount) }
        if !pointer.calm { ring(dt, rain: &rain) }
        // 已經在玻璃上的水不管怎樣都要流完：反應進行到一半才打開「減少動態效果」時也一樣。
        shake(pointer.sway, rain)
        gather(dt)
        pour(dt, rain)
        isActive = !pointer.isIdle || !marks.isEmpty || !prints.isEmpty || isWet || veils.contains { $0.x < 1 }
    }

    private var isWet: Bool {
        spill.drops.contains { $0.r > 0 } || spill.tracks.contains { $0.age < RainDrops.fogAgain } || spill.sparks.contains { $0.life > 0 }
    }

    private mutating func resize(to new: Float) {
        guard new != aspect else { return }
        let k = SIMD2(new / aspect, 1)
        aspect = new
        var i = 0
        while i < marks.count { marks[i].a *= k; marks[i].b *= k; i += 1 }
        i = 0
        while i < prints.count { prints[i].place *= k; i += 1 }
        spill.adopt(aspect: new)
    }

    /// 霧慢慢爬回來、藏起來的雨滴重新凝結；爆點的水幕掃過的地方直接沖掉。
    private mutating func dry(_ dt: Float, _ glass: Glass, _ rain: RainDrops) {
        let hush = 1 - glass.flow
        quiet += dt * hush
        // 沒有音樂時，越接近期限走得越快，全部在同一刻之前收完。
        func rate(_ age: Float, life: Float) -> Float {
            max((1 + glass.haze) / (life * (glass.flow + hush * Self.quick / Self.slow)), hush * (1 - age) / max(0.03, Self.deadline - quiet))
        }
        var i = 0
        while i < marks.count { marks[i].age += dt * rate(marks[i].age, life: Self.slow); i += 1 }
        marks.removeAll { $0.age >= 1 || $0.a.y < glass.sheet }
        i = 0
        while i < prints.count {
            prints[i].time += dt
            prints[i].age += dt * rate(prints[i].age, life: Self.slow)
            i += 1
        }
        prints.removeAll { $0.age >= 1 || $0.place.y < glass.sheet }
        i = 0
        while i < spill.tracks.count {
            let age = spill.tracks[i].age / RainDrops.fogAgain
            if age < 1 { spill.tracks[i].age += dt * RainDrops.fogAgain * rate(age, life: 0.7 * Self.slow) }
            i += 1
        }
        i = 0
        while i < veils.count {
            // 藏著的時候被大鼓震落：馬上現身。
            if veils[i].x < 1 { veils[i].x = min(1, veils[i].x + dt * (rain.drops[i].moving ? 6 : rate(veils[i].x, life: Self.slow))) }
            i += 1
        }
        if glass.sheet >= 0 { spill.wash(above: glass.sheet) }
    }

    // MARK: 擦

    /// 幾乎是直線的幾幀併成一段：重疊的膠囊越少，畫起來越便宜。
    private mutating func mark(from a: SIMD2<Float>, to b: SIMD2<Float>, radius r: Float, dt: Float) {
        quiet = 0
        if var last = marks.last, last.b == a, last.drawn < 0.12, Self.distance(a, last.a, b) < 0.003 {
            (last.b, last.r, last.age, last.drawn) = (b, r, 0, last.drawn + dt)
            marks[marks.count - 1] = last
        } else {
            if marks.count == 256 { marks.removeFirst() }
            marks.append(Mark(a: a, b: b, r: r))
        }
    }

    private mutating func wipe(from a: SIMD2<Float>, to b: SIMD2<Float>, radius r: Float, pad: Float, calm: Bool, _ rain: RainDrops) {
        // 滑過舊的指印就把它擦掉。
        prints.removeAll { $0.time > 0.2 && Self.distance($0.place, a, b) < r + 0.3 * pad }
        let k = aspect / rain.aspect
        var i = 0
        while i < rain.drops.count {
            let d = rain.drops[i]
            if d.r > 0, !d.moving, Self.distance(SIMD2(d.x * k, d.y), a, b) < r + 0.3 * d.r { carried += hide(i, d) }
            i += 1
        }
        i = 0
        while i < spill.drops.count {
            let d = spill.drops[i]
            if d.r > 0, Self.distance(SIMD2(d.x, d.y), a, b) < r * 0.86 { carried += d.r * d.r * d.r; spill.drops[i].r = 0 }
            i += 1
        }
        guard !calm else { return }
        // 霧本身也是水。推到下緣的水隔一小段留下一顆，幾乎垂直地擦時就堆在兩側。
        let path = b - a, length = simd_length(path)
        carried = min(4e-4, carried + length * 7e-5)
        guard length > 0 else { return }
        let along = path / length, side = SIMD2(-along.y, along.x)
        var travelled = untilBead
        while travelled < length {
            var out = side.y < 0 ? -side : side
            if abs(along.x) < 0.4 { out = spill.random.next() < 0.5 ? side : -side }
            let place = a + along * (travelled + spill.random.next(-0.012...0.012)) + out * r * spill.random.next(0.94...1.04)
            let isHeavy = carried > 1.8e-5 && spill.random.next() < 0.5
            let volume = isHeavy ? min(8.5e-5, carried * spill.random.next(0.45...0.8)) : pow(spill.random.next(0.006...0.0145), 3)
            carried = max(0, carried - volume)
            bead(at: place, volume: volume)
            travelled += spill.random.next(0.028...0.062)
        }
        untilBead = travelled - length
    }

    /// 在邊緣留下一顆水珠；碰到旁邊的就併成一顆大的，撐不住了便往下流。
    private mutating func bead(at place: SIMD2<Float>, volume: Float) {
        var r = cbrt(volume), i = 0
        while i < spill.drops.count {
            let d = spill.drops[i]
            if d.r > 0, d.slip == 0, simd_distance(SIMD2(d.x, d.y), place) < 0.8 * (max(d.r, d.goal) + r) {
                r = min(0.05, cbrt(volume + pow(max(d.r, d.goal), 3)))
                (spill.drops[i].goal, spill.drops[i].age) = (r, 0)
                if r > 0.0215, d.hold == 0 { spill.drops[i].hold = spill.random.next(0.18...0.6) }
                return
            }
            i += 1
        }
        guard let slot = spill.add(x: place.x, y: place.y, r: r * 0.4, life: spill.random.next(3...9), age: 0) else { return }
        spill.drops[slot].goal = r
        if r > 0.0215 { spill.drops[slot].hold = spill.random.next(0.18...0.7) }
    }

    /// 藏起一顆原本的雨滴；回傳它有多少水。
    private mutating func hide(_ i: Int, _ d: RainDrops.Drop) -> Float {
        let r = d.r * shown(i, d)
        veils[i] = SIMD2(0, d.seed)
        return r * r * r
    }

    // MARK: 按

    private mutating func stamp(_ place: SIMD2<Float>, scale: Float, number: Int, calm: Bool, amount: Float) {
        quiet = 0
        lifted = place
        if prints.count == 4 { prints.removeFirst() }
        prints.append(Print(place: place, seed: RainRandomHash.value(Float(number % 97) + 0.37)))
        guard !calm else { return }
        // 指腹把水往外擠：一圈水珠，與濺出去的幾點。
        let pad = SIMD2(Self.pad, Self.pad * 1.3) * scale
        var i = 0
        while i < 9 {
            let angle = 2 * Float.pi * (Float(i) + spill.random.next(-0.3...0.3)) / 9, out = SIMD2(cos(angle), sin(angle))
            let size = spill.random.next(0.006...0.013) * (out.y > 0.6 ? 1.9 : 1)
            bead(at: place + out * pad * spill.random.next(1.08...1.2), volume: size * size * size)
            spill.addSpark(place + out * pad, out * spill.random.next(0.35...1.1), r: spill.random.next(0.003...0.006),
                           span: spill.random.next(0.14...0.28), light: spill.random.next(0.5...1) * 0.6 * amount)
            i += 1
        }
    }

    /// 按下的震動往外走：經過的水滴抖一下，附近撐不住的鬆脫。
    private mutating func ring(_ dt: Float, rain: inout RainDrops) {
        let k = aspect / rain.aspect
        var item = 0
        while item < prints.count {
            let print = prints[item]
            item += 1
            guard print.time < 0.6 else { continue }
            let front = Self.ringStart + Self.ringSpeed * print.time, before = print.time > 0 ? front - Self.ringSpeed * dt : -1
            let power = exp(-print.time / 0.2)
            rain.jolt(from: SIMD2(print.place.x / k, print.place.y), before: before, front: front, strength: power)
            guard front < 0.62 else { continue }
            var i = 0
            while i < rain.drops.count {
                let d = rain.drops[i], away = simd_distance(SIMD2(d.x * k, d.y), print.place)
                if d.r > 0.0195, !d.moving, away <= front, away > before, shown(i, d) > 0.5 { loosen(i, rain, speed: 0.35 * power) }
                i += 1
            }
        }
    }

    /// 原本的雨滴鬆脫：藏起來，換成一顆一樣的往下流。
    private mutating func loosen(_ i: Int, _ rain: RainDrops, speed: Float) {
        let d = rain.drops[i]
        guard let slot = spill.add(x: d.x * aspect / rain.aspect, y: d.y, r: d.r * shown(i, d)) else { return }
        spill.drops[slot].seed = d.seed
        (spill.drops[slot].wobble, spill.drops[slot].wobbleAge, spill.drops[slot].push) = (d.wobble, d.wobbleAge, d.push)
        spill.release(slot, speed: speed)
        _ = hide(i, d)
    }

    /// 視窗甩得夠用力時，最大的幾顆撐不住。
    private mutating func shake(_ sway: SIMD2<Float>, _ rain: RainDrops) {
        self.sway = sway
        let swing = simd_length(sway)
        if swing < 0.15 { isShaken = false }
        guard swing > 0.62, !isShaken else { return }
        (isShaken, quiet) = (true, 0)
        var i = 0
        while i < rain.drops.count {
            let d = rain.drops[i]
            if d.r > 0.041, !d.moving, shown(i, d) > 0.5 { loosen(i, rain, speed: 0.2) }
            i += 1
        }
    }

    // MARK: 流

    /// 邊緣的水珠慢慢鼓起來；沒有人碰之後收乾。
    private mutating func gather(_ dt: Float) {
        let evaporation = min(1, max(0, (quiet - 1.35) / 0.4))
        var i = 0
        while i < spill.drops.count {
            var d = spill.drops[i]
            if d.r > 0 {
                if d.slip == 0, d.goal > d.r, d.age < RainDrops.splashTime { d.r += (d.goal - d.r) * (1 - exp(-dt / 0.07)) }
                if d.life >= 0, !d.moving {
                    d.life -= dt
                    if d.life < 0 { (d.life, d.goal) = (0, 0); d.r -= 0.012 * dt }
                }
                if evaporation > 0 { d.r *= exp(-dt * evaporation / 0.13) }
                if d.r < 0.002 { d.r = 0 }
                spill.drops[i] = d
            }
            i += 1
        }
    }

    /// 流過的水把路上原本的雨滴一起帶走。
    private mutating func pour(_ dt: Float, _ rain: RainDrops) {
        spill.pour(dt)
        let k = aspect / rain.aspect
        var i = 0
        while i < spill.drops.count {
            let d = spill.drops[i]
            if d.r > 0, d.slip > 0 {
                var j = 0
                while j < rain.drops.count {
                    let other = rain.drops[j]
                    if other.r > 0, !other.moving, simd_distance(SIMD2(other.x * k, other.y), SIMD2(d.x, d.y)) < d.r + 0.7 * other.r, shown(j, other) > 0.1 {
                        let eaten = hide(j, other)
                        spill.drops[i].r = min(0.06, cbrt(pow(spill.drops[i].r, 3) + eaten))
                    }
                    j += 1
                }
            }
            i += 1
        }
    }

    private static func distance(_ p: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
        let path = b - a, length = simd_length_squared(path)
        return simd_distance(p, a + path * (length > 0 ? min(1, max(0, simd_dot(p - a, path) / length)) : 0))
    }
}

// MARK: - 畫

extension RainTouch {
    /// 第 i 格的雨滴現在看得到多少 0...1。
    func shown(_ i: Int, _ d: RainDrops.Drop) -> Float {
        guard i < veils.count, veils[i].y == d.seed, veils[i].x < 1 else { return 1 }
        let t = min(1, max(0, (veils[i].x - 0.70) / 0.30))
        return t * t * (3 - 2 * t)
    }

    /// 拖動視窗時水滴往反方向滑：越大的越抓不住玻璃。
    func drift(_ d: RainDrops.Drop) -> SIMD2<Float> {
        sway == .zero ? .zero : sway * min(0.095, 0.002 + 1.9 * d.r) * (0.7 + 0.6 * RainRandomHash.value(d.seed + 3.7))
    }
}
