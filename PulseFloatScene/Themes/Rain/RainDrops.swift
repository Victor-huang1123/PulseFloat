import Foundation
import PulseFloatCore
import simd

/// 一顆水滴的繪圖資料；與 MSL 的 `DropInstance` 相同。
struct RainDropInstance: BitwiseCopyable {
    /// x、y、橫向與縱向半徑。
    var place: SIMD4<Float>
    /// 亂數、尾巴長度 0...1、濺開的程度 0...1、保留。
    var shape: SIMD4<Float>
}

/// 水滴擦出來的一小段痕跡（膠囊形）；與 MSL 的 `TrackInstance` 相同。
struct RainTrackInstance: BitwiseCopyable {
    var ends: SIMD4<Float>
    /// 半徑、清楚的程度 0...1。
    var shape: SIMD4<Float>
}

/// 飛濺的小水珠或雨點的閃光；與 MSL 的 `SparkInstance` 相同。
struct RainSparkInstance: BitwiseCopyable {
    /// x、y、半徑、亮度。
    var place: SIMD4<Float>
    /// 速度方向（拉長用）。
    var motion: SIMD4<Float>
}

/// 玻璃上的水：凝結、卡住、滑動、合併、留下水珠與痕跡。座標以窗高為 1。
/// 水的動作跟著 `flow`（音樂停時減速到 0），濺開與抖動用真正的時間走完，所以靜音後停得下來也不會停在一半。
struct RainDrops {
    static let capacity = 460
    static let trackCapacity = 900
    static let sparkCapacity = 90
    /// 痕跡重新起霧的秒數。
    static let fogAgain: Float = 10
    /// 大鼓波前的起始半徑與速度（MSL 用同樣的值）。
    static let frontStart: Float = 0.10
    static let frontSpeed: Float = 3.4
    private static let runnable: Float = 0.031
    private static let largest: Float = 0.082

    private struct Drop {
        var x: Float = 0, y: Float = 0
        /// 0 表示空格。
        var r: Float = 0
        var goal: Float = 0
        var v: Float = 0
        var seed: Float = 0
        /// 滑動中剩下的秒數、卡住的秒數；都是 0 就是靜止的水滴。
        var slip: Float = 0, hold: Float = 0
        /// 還能存在多久（小水珠會蒸發）；負值表示不會消失。
        var life: Float = -1
        var sinceBead: Float = 0
        var lastX: Float = 0, lastY: Float = 0
        /// 落下後經過的秒數（濺開 → 收攏）；splash 是濺開的幅度。
        var age: Float = 1, splash: Float = 0
        var wobble: Float = 0, wobbleAge: Float = 1
        var push = SIMD2<Float>.zero
        var moving: Bool { slip > 0 || hold > 0 }
    }

    private struct Track { var a = SIMD2<Float>.zero, b = SIMD2<Float>.zero, r: Float = 0, age: Float = .infinity }
    private struct Spark { var p = SIMD2<Float>.zero, v = SIMD2<Float>.zero, r: Float = 0, life: Float = 0, span: Float = 1, light: Float = 0 }

    private var drops = [Drop](repeating: Drop(), count: capacity)
    private var tracks = [Track](repeating: Track(), count: trackCapacity)
    private var sparks = [Spark](repeating: Spark(), count: sparkCapacity)
    private var trackCursor = 0, sparkCursor = 0
    private var random = RainRandom(state: 0x9E37_79B9)
    private var aspect: Float
    private var rain: Float = 0
    /// 洗過之後還要補回的水滴數，與下一顆的倒數。
    private var refill = 0
    /// 抖動或濺開還沒結束。
    private(set) var isSettling = false

    init(aspect: Float) {
        self.aspect = aspect
        compose()
    }

    static func kickOrigin(seed: Float, aspect: Float) -> SIMD2<Float> { SIMD2(aspect * (0.5 + (seed - 0.5) * 0.34), 0.80) }

    /// 視窗比例改變時，把水平位置一起縮放。
    mutating func resize(aspect new: Float) {
        guard new != aspect else { return }
        let k = new / aspect
        aspect = new
        var i = 0
        while i < drops.count { drops[i].x *= k; drops[i].lastX *= k; i += 1 }
        i = 0
        while i < tracks.count { tracks[i].a.x *= k; tracks[i].b.x *= k; i += 1 }
    }

    // MARK: 開場的構圖

    /// 不必等雨下夠久就有完整的畫面：幾道剛滑過的痕跡、散布的水滴與水珠。
    private mutating func compose() {
        let runs: [SIMD4<Float>] = [[0.075, 0.55, 0.058, 2.0], [0.235, 0.86, 0.046, 5.0], [0.430, 0.40, 0.064, 1.0],
                                    [0.585, 0.74, 0.052, 3.6], [0.785, 0.52, 0.070, 1.6], [0.945, 0.80, 0.046, 5.5]]
        var i = 0
        while i < runs.count {
            let run = runs[i]
            var x = run.x * aspect, y: Float = -0.02
            var bead: Float = 0.05
            let phase = random.next() * 9
            while y < run.y {
                let step: Float = 0.022
                let nx = x + step * 0.42 * sin(y * 11 + phase) * cos(y * 4.3 + phase * 2)
                addTrack(SIMD2(x, y), SIMD2(nx, y + step), run.z * 0.86, age: run.w + (run.y - y) * 1.6)
                x = nx
                y += step
                bead -= step
                if bead < 0 {
                    bead = random.next(0.03...0.10)
                    add(x: x + random.next(-0.4...0.4) * run.z, y: y, r: random.next(0.006...0.014), life: random.next(6...16))
                }
            }
            add(x: x, y: y, r: run.z)
            i += 1
        }
        i = 0
        while i < 56 { settle(r: random.next() > 0.7 ? random.next(0.028...0.050) : random.next(0.011...0.024)); i += 1 }
        i = 0
        while i < 120 { settle(r: random.next(0.004...0.010)); i += 1 }
    }

    /// 在空的地方放一顆靜止的水滴；太擠就放棄。
    private mutating func settle(r: Float) {
        var attempt = 0
        while attempt < 6 {
            let x = random.next() * aspect, y = random.next(0.01...0.99)
            if isFree(x, y, r * 1.25) { add(x: x, y: y, r: r, life: r < 0.011 ? random.next(8...20) : -1); return }
            attempt += 1
        }
    }

    private func isFree(_ x: Float, _ y: Float, _ r: Float) -> Bool {
        var i = 0
        while i < drops.count {
            let d = drops[i]
            if d.r > 0 {
                let dx = d.x - x, dy = d.y - y, reach = d.r + r
                if dx * dx + dy * dy < reach * reach { return false }
            }
            i += 1
        }
        return true
    }

    @discardableResult
    private mutating func add(x: Float, y: Float, r: Float, life: Float = -1, splash: Float = 0, age: Float = 1) -> Int? {
        var i = 0
        while i < drops.count, drops[i].r > 0 { i += 1 }
        guard i < drops.count else { return nil }
        var d = Drop()
        d.x = x; d.y = y; d.r = r; d.goal = r
        d.seed = random.next()
        d.life = life
        d.splash = splash
        d.age = age
        d.lastX = x; d.lastY = y
        drops[i] = d
        return i
    }

    private mutating func addTrack(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ r: Float, age: Float) {
        tracks[trackCursor] = Track(a: a, b: b, r: r, age: age)
        trackCursor = (trackCursor + 1) % tracks.count
    }

    private mutating func addSpark(_ p: SIMD2<Float>, _ v: SIMD2<Float>, r: Float, span: Float, light: Float) {
        sparks[sparkCursor] = Spark(p: p, v: v, r: r, life: span, span: span, light: light)
        sparkCursor = (sparkCursor + 1) % sparks.count
    }

    // MARK: 打擊

    /// 大鼓：撐不住的大水滴鬆脫。輕的一下最多一顆，而且同時滑動的數量有上限，密集的鼓不會把玻璃洗光。
    mutating func kick(_ strength: Float) {
        var wanted = strength > 0.75 ? 2 : (strength > 0.4 ? 1 : 0)
        var running = 0, i = 0
        while i < drops.count { if drops[i].r > 0, drops[i].moving { running += 1 }; i += 1 }
        while wanted > 0, running < 6 {
            var best = -1, weight: Float = 0
            i = 0
            while i < drops.count {
                let d = drops[i]
                if d.r > Self.runnable, !d.moving, d.y < 0.72 {
                    let w = d.r * (0.6 + 0.8 * RainRandomHash.value(d.seed + strength + Float(wanted)))
                    if w > weight { weight = w; best = i }
                }
                i += 1
            }
            guard best >= 0 else { return }
            release(best, speed: 0.5 + 0.6 * strength)
            wanted -= 1
            running += 1
        }
    }

    private mutating func release(_ i: Int, speed: Float) {
        drops[i].slip = random.next(0.35...0.9)
        drops[i].hold = 0
        drops[i].v = max(drops[i].v, speed)
        drops[i].life = -1
        drops[i].lastX = drops[i].x
        drops[i].lastY = drops[i].y
    }

    /// 小鼓：幾顆雨滴打上玻璃，濺出一圈小水珠；很輕的（hi-hat）只有一把細雨。
    mutating func snap(_ strength: Float, treble: Float, amount: Float) {
        var hits = strength > 0.75 ? 3 : (strength > 0.45 ? 2 : 0)
        while hits > 0 {
            // 落在右半邊的機會多一點：低頻在左、高頻在右。
            let x = (0.08 + 0.86 * pow(random.next(), 0.72)) * aspect, y = random.next(0.10...0.80)
            impact(SIMD2(x, y), r: random.next(0.024...0.037) * (0.75 + 0.35 * strength), strength: strength, amount: amount)
            hits -= 1
        }
        var specks = 3 + Int((5 * strength + 4 * treble) * amount)
        while specks > 0 {
            let p = SIMD2(random.next() * aspect, random.next(0.04...0.94))
            let r = random.next(0.0045...0.0085)
            if isFree(p.x, p.y, r) { add(x: p.x, y: p.y, r: r, life: random.next(1.5...5), splash: 0.4, age: 0) }
            addSpark(p, .zero, r: r * 1.5, span: random.next(0.10...0.20), light: (0.5 + 0.8 * strength) * amount)
            specks -= 1
        }
    }

    private mutating func impact(_ p: SIMD2<Float>, r: Float, strength: Float, amount: Float) {
        var volume = r * r * r, i = 0
        while i < drops.count {
            let d = drops[i]
            if d.r > 0, simd_distance(SIMD2(d.x, d.y), p) < d.r + r {
                volume += d.r * d.r * d.r
                drops[i].r = 0
            }
            i += 1
        }
        add(x: p.x, y: p.y, r: min(Self.largest * 0.8, cbrt(volume)), splash: 0.6 + 0.4 * strength, age: 0)
        addSpark(p, .zero, r: r * 1.5, span: 0.14, light: (0.10 + 0.22 * strength) * amount)
        let count = 8
        let start = random.next() * 6.28
        i = 0
        while i < count {
            let angle = start + (Float(i) + random.next(-0.3...0.3)) * 6.28318 / Float(count)
            let direction = SIMD2(cos(angle), sin(angle))
            let speed = random.next(0.18...0.95) * (0.6 + 0.5 * strength)
            addSpark(p + direction * r * 1.1, direction * speed, r: random.next(0.003...0.0065),
                     span: random.next(0.12...0.24), light: (0.45 + 0.6 * strength) * amount)
            i += 1
        }
    }

    // MARK: 爆點

    /// 水幕掃到 edge：上面的水滴與痕跡全部帶走。
    mutating func wash(above edge: Float) {
        var i = 0
        while i < drops.count { if drops[i].r > 0, drops[i].y < edge { drops[i].r = 0 }; i += 1 }
        i = 0
        while i < tracks.count { if tracks[i].a.y < edge { tracks[i].age = .infinity }; i += 1 }
        refill = 150
        rain = 0
    }

    /// 洗過之後雨滴重新落定；progress 0...1 是補回的比例。
    mutating func resettle(_ progress: Float) {
        let left = Int((1 - progress) * 150)
        while refill > left {
            refill -= 1
            let isBig = refill % 3 == 0
            let r = isBig ? random.next(0.022...0.052) : random.next(0.005...0.013)
            let x = random.next() * aspect, y = random.next(0.02...0.98)
            if isFree(x, y, r * 1.1) { add(x: x, y: y, r: r, life: isBig ? -1 : random.next(8...20), splash: 0.5, age: 0) }
        }
    }

    // MARK: 每幀

    /// dt 是真正的秒數，flow 0...1 是水流動的快慢。
    mutating func update(dt: Float, flow: Float, energy: Float, kicks: BeatPulses, amount: Float) {
        let step = dt * flow
        shake(dt: dt, kicks: kicks, amount: amount)
        var i = 0
        while i < sparks.count {
            if sparks[i].life > 0 {
                sparks[i].life = max(0, sparks[i].life - dt)
                sparks[i].p += sparks[i].v * dt
                sparks[i].v *= exp(-dt / 0.10)
                isSettling = true
            }
            i += 1
        }
        guard step > 0 else { return }
        var bigCount = 0
        i = 0
        while i < drops.count { if drops[i].r > 0.024 { bigCount += 1 }; i += 1 }
        i = 0
        while i < tracks.count { if tracks[i].age < Self.fogAgain { tracks[i].age += step }; i += 1 }
        condense(step)
        i = 0
        while i < drops.count {
            if drops[i].r > 0, drops[i].moving { slide(i, step) }
            i += 1
        }
        rain += step * (3 + 5 * energy)
        while rain > 1 {
            rain -= 1
            // 大水滴有上限：很久沒有重拍時，玻璃也不會擠滿。
            let isBig = random.next() > 0.66 && bigCount < 34
            settle(r: isBig ? random.next(0.028...0.054) : random.next(0.005...0.018))
        }
    }

    /// 波前經過時水滴抖一下、往外彈；抖動與濺開的時間也在這裡前進。
    private mutating func shake(dt: Float, kicks: BeatPulses, amount: Float) {
        isSettling = false
        var i = 0
        while i < drops.count {
            if drops[i].r > 0 {
                if drops[i].age < 1 { drops[i].age = min(1, drops[i].age + dt); isSettling = true }
                if drops[i].wobbleAge < 1 { drops[i].wobbleAge = min(1, drops[i].wobbleAge + dt); isSettling = true }
            }
            i += 1
        }
        var k = 0
        while k < kicks.slots.count {
            let kick = kicks.slots[k]
            k += 1
            guard kick.strength > 0, kick.age < 0.8 else { continue }
            let origin = Self.kickOrigin(seed: kick.seed, aspect: aspect)
            let front = Self.frontStart + Self.frontSpeed * kick.age
            let before = kick.age > 0 ? front - Self.frontSpeed * dt : -1
            i = 0
            while i < drops.count {
                if drops[i].r > 0 {
                    let offset = SIMD2(drops[i].x, drops[i].y) - origin
                    let distance = simd_length(offset)
                    if distance <= front, distance > before {
                        drops[i].wobble = kick.strength * amount * exp(-kick.age / 0.5)
                        drops[i].wobbleAge = 0
                        drops[i].push = offset / max(1e-3, distance)
                        isSettling = true
                    }
                }
                i += 1
            }
        }
    }

    private mutating func condense(_ step: Float) {
        var i = 0
        while i < drops.count {
            if drops[i].r > 0, !drops[i].moving {
                if drops[i].life >= 0 {
                    drops[i].life -= step
                    if drops[i].life < 0 { drops[i].life = 0; drops[i].r -= 0.012 * step; if drops[i].r < 0.002 { drops[i].r = 0 } }
                } else {
                    drops[i].r += step * 0.0011
                    if drops[i].r > 0.060 { release(i, speed: 0.1) }
                }
            }
            i += 1
        }
    }

    /// 卡住 → 滑動 → 卡住；蜿蜒前進，吃掉碰到的水滴，留下一串小水珠和擦亮的痕跡。
    private mutating func slide(_ i: Int, _ step: Float) {
        var d = drops[i]
        if d.slip > 0 {
            d.slip -= step
            let target = 0.30 + 15 * d.r * (0.75 + 0.5 * sin(d.y * 21 + d.seed * 40))
            d.v += (target - d.v) * (1 - exp(-step / 0.12))
            if d.slip <= 0 {
                d.slip = 0
                d.hold = d.r > Self.runnable * 0.92 ? random.next(0.10...0.55) : 0
            }
        } else {
            d.v *= exp(-step / 0.045)
            d.hold -= step
            if d.hold <= 0 { d.hold = 0; d.slip = random.next(0.25...0.8) }
        }
        let advance = d.v * step
        d.y += advance
        d.x += advance * 0.46 * sin(d.y * 10 + d.seed * 30) * cos(d.y * 3.7 + d.seed * 17)
        d.sinceBead += advance
        if d.sinceBead > 0.035 + 0.075 * RainRandomHash.value(d.seed + d.lastY) {
            d.sinceBead = 0
            let bead = d.r * random.next(0.14...0.30)
            add(x: d.x + random.next(-0.35...0.35) * d.r, y: d.y - d.r * 1.35, r: bead, life: random.next(4...12))
            d.r = cbrt(max(1e-6, d.r * d.r * d.r - bead * bead * bead * 2.2))
        }
        if d.y - d.lastY > 0.014 {
            addTrack(SIMD2(d.lastX, d.lastY), SIMD2(d.x, d.y), d.r * 0.86, age: 0)
            d.lastX = d.x
            d.lastY = d.y
        }
        if d.y > 1.08 { d.r = 0 }
        drops[i] = d
        guard d.r > 0 else { return }
        var j = 0
        while j < drops.count {
            if j != i, drops[j].r > 0, drops[j].y > d.y - d.r * 0.6 {
                let reach = d.r + drops[j].r * 0.8
                let dx = drops[j].x - d.x, dy = drops[j].y - d.y
                if dx * dx + dy * dy < reach * reach {
                    let eaten = drops[j].r
                    let grown = min(Self.largest, cbrt(d.r * d.r * d.r + eaten * eaten * eaten))
                    if eaten > 0.012 { drops[i].wobble = max(0.5, drops[i].wobble); drops[i].wobbleAge = 0; drops[i].slip = max(drops[i].slip, 0.25) }
                    drops[i].r = grown
                    d.r = grown
                    drops[j].r = 0
                }
            }
            j += 1
        }
    }

    // MARK: 繪圖資料

    /// 小的先畫、滑動中的最後畫（蓋在上面）。
    func fill(_ list: inout [RainDropInstance]) {
        list.removeAll(keepingCapacity: true)
        var layer = 0
        while layer < 2 {
            var i = 0
            while i < drops.count {
                let d = drops[i]
                i += 1
                guard d.r > 0, d.moving == (layer == 1) else { continue }
                var wide = d.r, tall = d.r * 1.06
                var spread: Float = 0
                if d.age < 0.6, d.splash > 0 {
                    // 落下：先攤成兩倍大的薄片，再收攏、回彈兩下。
                    let open = exp(-d.age / 0.055) * d.splash
                    let ring = exp(-d.age / 0.13) * sin(d.age * 46) * 0.16 * d.splash
                    wide *= 1 + 1.15 * open + ring
                    tall *= 1 + 1.15 * open - ring
                    spread = min(1, open * 1.2)
                }
                var x = d.x, y = d.y
                if d.wobbleAge < 1, d.wobble > 0 {
                    let decay = exp(-d.wobbleAge / 0.16) * d.wobble * min(1, (1 - d.wobbleAge) * 5)
                    let pitch = min(70, max(24, 0.9 / d.r))
                    let swing = decay * cos(d.wobbleAge * pitch) * 0.26
                    wide *= 1 + swing
                    tall *= 1 - swing
                    let kick = exp(-d.wobbleAge / 0.09) * d.wobble * min(0.016, 0.004 + d.r * 0.35)
                    x += d.push.x * kick
                    y += d.push.y * kick
                }
                let tail = min(1, d.v * 0.9) * (d.moving ? 1 : 0)
                list.append(RainDropInstance(place: SIMD4(x, y, wide * (1 - 0.10 * tail), tall), shape: SIMD4(d.seed, tail, spread, 0)))
            }
            layer += 1
        }
    }

    func fill(_ list: inout [RainTrackInstance]) {
        list.removeAll(keepingCapacity: true)
        var i = 0
        while i < tracks.count {
            let t = tracks[i]
            if t.age < Self.fogAgain {
                let k = min(1, max(0, (Self.fogAgain - t.age) / (Self.fogAgain - 1.5)))
                list.append(RainTrackInstance(ends: SIMD4(t.a.x, t.a.y, t.b.x, t.b.y), shape: SIMD4(t.r, k * k * (3 - 2 * k), 0, 0)))
            }
            i += 1
        }
    }

    func fill(_ list: inout [RainSparkInstance]) {
        list.removeAll(keepingCapacity: true)
        var i = 0
        while i < sparks.count {
            let s = sparks[i]
            if s.life > 0 {
                let k = s.life / s.span
                list.append(RainSparkInstance(place: SIMD4(s.p.x, s.p.y, s.r * (0.6 + 0.4 * k), s.light * k), motion: SIMD4(s.v.x, s.v.y, 0, 0)))
            }
            i += 1
        }
    }
}

enum RainRandomHash {
    /// 0...1 的雜湊值。
    static func value(_ x: Float) -> Float {
        let s = sin(x * 127.1) * 437.585
        return s - s.rounded(.down)
    }
}
