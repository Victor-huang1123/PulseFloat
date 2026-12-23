import Foundation
import PulseFloatCore
import simd

/// 「星圖」的 CPU 狀態：星星的位置與亮度、星座連線的生長與消退。
/// 座標以視窗高度為 1（x 為 0...寬高比），所以與視窗大小無關；靜音後 3 秒內全部收斂。
struct ConstellationSky: Sendable {
    struct Star: Sendable {
        var home = SIMD2<Float>(0, 0)
        /// 離開黃道的方向；越大聲往外漂越多。
        var outward = SIMD2<Float>(0, 0)
        /// 靜止時的星等 0...1。
        var magnitude: Float = 0
        var seed: Float = 0
        /// 配色位置 0...1。
        var tone: Float = 0
        var level: Float = 0
        var speed: Float = 0
        /// 目前是星座的節點（附近最響亮的一顆）；`prominence` 是它的淡入淡出。
        var chosen = false
        var prominence: Float = 0
        var flash: Float = 0
        var place: SIMD2<Float> { home + outward * (level * 0.055) }
        /// 顯示亮度：靜止星等加上音量。節點才會大亮，旁邊一樣大聲的星只亮一點，低音區才不會糊成一團。
        var light: Float { min(1.25, magnitude * 0.50 * (1 - 0.45 * level) + level * level * (0.26 + 0.70 * prominence)) }
    }

    struct Link: Sendable {
        var from: Int
        var to: Int
        /// 光頭與尾端的進度（到 1.15 表示抵達後的餘光也走完）。
        var head: Float = 0
        var tail: Float = 0
        var alpha: Float = 1
        var seed: Float = 0
        var idle: Float = 0
        var wanted = true
        var length: Float = 0.2
    }

    /// 靜止時也看得到的星座圖形（淡線）：兩端的星星編號。
    private(set) var figure: [SIMD2<Int32>] = []
    /// 主星旁希臘字母的中心；放在圖形線條的外側。
    private(set) var letters: [SIMD2<Float>] = []
    private(set) var stars: [Star] = []
    private(set) var links: [Link] = []
    /// 目前最大聲的星與低音星（沒有星星時為 nil）。
    private(set) var loudest: Int?
    private(set) var bassStar: Int?
    /// 沿黃道分成八段的音量 0...1（慢慢變化），照亮附近的雲氣。
    private(set) var zones = SIMD8<Float>(repeating: 0)
    private var aspect: Float = 0
    private var dwell: Float = 0
    private var twinkles = 0
    private var moving = false
    /// 候選的節點，以及依響度挑出、彼此隔開的節點。
    private var candidates: [Int] = []
    private var nodes: [Int] = []

    static let maxLinks = 40
    /// 節點之間至少隔這麼遠、連線最多這麼長（以視窗高度為 1）。
    private static let spacing: Float = 0.155
    private static let reach: Float = 0.60
    private static let maxNodes = 20
    /// 主星在黃道的哪一側（−1 上、+1 下），決定星座圖形的樣子。
    private static let figureSides: [Float] = [1, -1, 1, -1, 1, -1, 1, -1, 1, -1, 1]
    static let margin: Float = 0.06

    var isAtRest: Bool { !moving && links.isEmpty && zones == .zero }

    static func ecliptic(_ t: Float) -> Float { 0.5 + 0.17 * sin(5.0265 * t + 0.7) + 0.05 * sin(14.451 * t + 2.1) }

    private static func hash(_ index: Int, _ salt: Int) -> Float {
        var h = UInt32(truncatingIfNeeded: index + 1) &* 0x9E37_79B1 ^ UInt32(truncatingIfNeeded: salt + 7) &* 0x85EB_CA77
        h = (h ^ (h >> 15)) &* 0x2C1B_3C6D
        h = (h ^ (h >> 12)) &* 0x297A_2D39
        h ^= h >> 15
        return Float(h >> 8) / Float(1 << 24)
    }

    // MARK: - 佈局

    /// 只有寬高比改變（拖曳視窗大小時幾乎每一步都是）：重新排星，但亮度、連線與準星的目標照舊。
    /// 排完才放回去，希臘字母的位置才不會受當下的亮度影響。
    private mutating func reshape(aspect: Float) {
        let old = (stars: stars, links: links, loudest: loudest, bass: bassStar)
        layOut(count: old.stars.count, aspect: aspect)
        for index in stars.indices {
            stars[index].level = old.stars[index].level
            stars[index].speed = old.stars[index].speed
            stars[index].chosen = old.stars[index].chosen
            stars[index].prominence = old.stars[index].prominence
            stars[index].flash = old.stars[index].flash
        }
        links = old.links
        loudest = old.loudest
        bassStar = old.bass
    }

    /// 頻段數改變時重新排星；位置只由編號與寬高比決定。
    private mutating func layOut(count: Int, aspect: Float) {
        self.aspect = aspect
        stars.removeAll(keepingCapacity: true)
        links.removeAll(keepingCapacity: true)
        figure.removeAll()
        letters.removeAll()
        loudest = nil
        bassStar = nil
        guard count > 0 else { return }
        var offsets: [Float] = []
        let span = aspect * (1 - 2 * Self.margin)
        var index = 0
        while index < count {
            let t = (Float(index) + 0.5 + (Self.hash(index, 1) - 0.5) * 0.7) / Float(count)
            // 黃金比例序列讓相鄰的星上下錯開，不會擠成一團。
            var golden = Float(index) * 0.618_034 + 0.21
            golden = (golden - golden.rounded(.down)) * 2 - 1
            let bow = 0.55 + 0.45 * sin(.pi * t)
            let offset = golden.magnitude.squareRoot() * golden * 0.225 * bow + (Self.hash(index, 2) - 0.5) * 0.06
            let slope = (Self.ecliptic(t + 0.01) - Self.ecliptic(t - 0.01)) / (0.02 * span)
            let normal = simd_normalize(SIMD2<Float>(-slope, 1))
            var star = Star()
            star.home = SIMD2(aspect * Self.margin + t * span, Self.ecliptic(t)) + normal * offset
            star.home.x = min(aspect * 0.965, max(aspect * 0.035, star.home.x))
            star.home.y = min(0.90, max(0.10, star.home.y))
            star.outward = normal * (offset < 0 ? -1 : 1)
            let raw = Self.hash(index, 3)
            star.magnitude = 0.32 + 0.46 * raw * raw * raw
            star.seed = Self.hash(index, 4)
            star.tone = count > 1 ? Float(index) / Float(count - 1) : 0.5
            stars.append(star)
            offsets.append(offset)
            index += 1
        }
        // 主星：每一段挑一顆離黃道較遠的（上下交錯），亮一點，連成三個小星座。
        let groups = min(11, count)
        var principals: [Int] = [], group = 0
        while group < groups {
            let from = group * count / groups, to = max(from + 1, (group + 1) * count / groups)
            let side: Float = Self.figureSides[group]
            var best = from, k = from
            while k < to {
                if offsets[k] * side > offsets[best] * side { best = k }
                k += 1
            }
            stars[best].magnitude = 0.72 + 0.28 * Self.hash(group, 9)
            principals.append(best)
            group += 1
        }
        guard groups == 11 else { return }
        for (a, b) in [(0, 1), (1, 3), (3, 2), (2, 0), (4, 5), (5, 6), (6, 7), (8, 9), (9, 10)] {
            figure.append(SIMD2(Int32(principals[a]), Int32(principals[b])))
        }
        for star in principals {
            // 星星大聲時會往外漂：字母以漂到一半的位置為準，並避開漂的方向。
            let outward = stars[star].outward, anchor = stars[star].home + outward * 0.02
            var best = anchor, least = Float.infinity, step = 0
            while step < 12 {
                let angle = Float(step) * .pi / 6 - 0.6, side = SIMD2(cos(angle), sin(angle)), place = anchor + side * 0.064
                let crowd = crowding(place, SIMD2(0.020, 0.024)) + 1.2 * max(0, simd_dot(side, outward))
                if crowd < least { least = crowd; best = place }
                step += 1
            }
            letters.append(best)
        }
    }

    /// 一塊文字（中心、半寬半高，以視窗高度為 1）壓到多少東西：線條、星星、希臘字母、角落的公式與視窗邊緣。
    func crowding(_ center: SIMD2<Float>, _ half: SIMD2<Float>) -> Float {
        func covers(_ p: SIMD2<Float>, _ pad: Float) -> Bool { abs(p.x - center.x) < half.x + pad && abs(p.y - center.y) < half.y + pad }
        func strike(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
            var hits: Float = 0, step = 0
            while step <= 12 {
                if covers(a + (b - a) * (Float(step) / 12), 0.018) { hits += 1 }
                step += 1
            }
            return hits
        }
        var sum: Float = 0, index = 0
        while index < links.count {
            sum += 0.5 * links[index].alpha * strike(stars[links[index].from].place, stars[links[index].to].place)
            index += 1
        }
        index = 0
        while index < figure.count {
            sum += 0.3 * strike(stars[Int(figure[index].x)].home, stars[Int(figure[index].y)].home)
            index += 1
        }
        index = 0
        while index < stars.count {
            if covers(stars[index].place, 0.012 + 0.014 * stars[index].light) { sum += 0.4 + 1.2 * stars[index].light }
            index += 1
        }
        index = 0
        while index < letters.count {
            if covers(letters[index], 0.035) { sum += 2 }
            index += 1
        }
        if covers(SIMD2(aspect * 0.065 + 0.14, 0.145), 0.10) || covers(SIMD2(aspect * 0.935 - 0.16, 0.865), 0.10) { sum += 2 }
        let over = simd_max(SIMD2(0.10, 0.09) - (center - half), (center + half) - SIMD2(aspect - 0.10, 0.91))
        return sum + 12 * max(0, max(over.x, over.y)) + (max(over.x, over.y) > 0 ? 2 : 0)
    }

    // MARK: - 每幀

    mutating func update(values: [Float], aspect rawAspect: Float, beat: BeatField, amount: Float) {
        let aspect = min(8, max(0.5, rawAspect)), dt = beat.dt
        if stars.count != values.count { layOut(count: values.count, aspect: aspect) } else if self.aspect != aspect { reshape(aspect: aspect) }
        moving = false
        guard !stars.isEmpty else { return }
        let count = stars.count, steps = springSteps(dt), step = dt / Float(steps)
        let window = count >= 48 ? 2 : 1
        var top = 0, low = 0, index = 0
        var heard = SIMD8<Float>(repeating: 0)
        candidates.removeAll(keepingCapacity: true)
        while index < count {
            let raw = BeatField.sample(values, index)
            let target = raw > 0.02 ? (raw - 0.02) / 0.98 : 0
            var level = stars[index].level, speed = stars[index].speed
            let stiffness: Float = target > level ? 2600 : 420, damping: Float = target > level ? 64 : 36
            var pass = 0
            while pass < steps {
                speed += ((target - level) * stiffness - speed * damping) * step
                level += speed * step
                pass += 1
            }
            if !level.isFinite || !speed.isFinite { level = target; speed = 0 }
            if target == 0 && level < 0.004 && abs(speed) < 0.2 { level = 0; speed = 0 }
            if level < 0 { level = 0; speed = max(0, speed) }
            level = min(1.1, level)
            stars[index].level = level
            stars[index].speed = speed

            // 局部峰值可以成為節點；已經是節點的只要還夠大聲就留著，星座才不會每幀重畫。
            var peak = target > 0.28
            var k = max(0, index - window)
            while peak && k <= min(count - 1, index + window) {
                if k != index && BeatField.sample(values, k) > raw { peak = false }
                k += 1
            }
            if peak || (stars[index].chosen && level > 0.22) { candidates.append(index) }
            stars[index].chosen = false
            if level > stars[top].level { top = index }
            if index <= count / 3 && level > stars[low].level { low = index }
            let zone = min(7, index * 8 / count)
            heard[zone] = max(heard[zone], min(1, level * level))
            index += 1
        }
        pickNodes()
        settle(dt: dt, heard: heard)
        // 節點依響度排序，準星指著最響亮的節點，不會指到旁邊沒點亮的星。
        choose(top: nodes.first ?? top, low: low, dt: dt)
        if let hit = beat.kickHit, let bassStar { stars[bassStar].flash = max(stars[bassStar].flash, min(1.2, hit.strength * (0.55 + 0.45 * amount))) }
        if let hit = beat.snapHit { twinkle(hit.strength * (0.4 + 0.5 * amount)) }
        if !moving { loudest = nil }
        grow(dt: dt)
        connect()
    }

    /// 從最響亮的開始挑節點，太靠近的略過：低音全開時也只留下幾顆，每個星座都讀得出來。
    private mutating func pickNodes() {
        nodes.removeAll(keepingCapacity: true)
        // `prominence` 還沒退掉的是上一幀的節點，給它一點優勢。
        func rank(_ star: Int) -> Float { stars[star].level + 0.16 * stars[star].prominence }
        while nodes.count < Self.maxNodes && !candidates.isEmpty {
            var best = 0, k = 1
            while k < candidates.count {
                if rank(candidates[k]) > rank(candidates[best]) { best = k }
                k += 1
            }
            let star = candidates[best], home = stars[star].home
            nodes.append(star)
            stars[star].chosen = true
            k = 0
            while k < candidates.count {
                if simd_distance(stars[candidates[k]].home, home) < Self.spacing {
                    candidates.swapAt(k, candidates.count - 1)
                    candidates.removeLast()
                } else { k += 1 }
            }
        }
    }

    /// 節點與雲氣亮度的淡入淡出，並記下是否還有東西在動。
    private mutating func settle(dt: Float, heard: SIMD8<Float>) {
        let fadeIn = 1 - exp(-dt / 0.05), fadeOut = 1 - exp(-dt / 0.24), cool = exp(-dt / 0.20)
        var index = 0
        while index < stars.count {
            var prominence = stars[index].prominence
            prominence += ((stars[index].chosen ? 1 : 0) - prominence) * (stars[index].chosen ? fadeIn : fadeOut)
            stars[index].prominence = prominence < 0.004 ? 0 : prominence
            let flash = stars[index].flash * cool
            stars[index].flash = flash < 0.004 ? 0 : flash
            if stars[index].level != 0 || stars[index].prominence != 0 || stars[index].flash != 0 { moving = true }
            index += 1
        }
        index = 0
        while index < 8 {
            zones[index] = approach(zones[index], heard[index], dt: dt, attack: 0.07, release: 0.34, snap: 0.004)
            index += 1
        }
    }

    /// 最大聲的星有遲滯與最短停留時間，準星才不會跳來跳去；低音星決定重力波從哪裡來。
    private mutating func choose(top: Int, low: Int, dt: Float) {
        dwell += dt
        if let current = loudest, current < stars.count {
            if top != current && dwell > 0.8 && stars[top].level > stars[current].level * 1.12 + 0.02 {
                loudest = top
                dwell = 0
            }
        } else if stars[top].level > 0.1 {
            loudest = top
            dwell = 0
        }
        if let current = bassStar, current < stars.count, stars[low].level < stars[current].level * 1.15 + 0.02 { return }
        bassStar = low
    }

    /// 高頻起音：讓右側幾顆星閃一下。
    private mutating func twinkle(_ strength: Float) {
        let count = stars.count, from = count * 55 / 100, room = max(1, count - from)
        var k = 0
        while k < 3 {
            twinkles &+= 1
            let index = min(count - 1, from + Int(Self.hash(twinkles, 21) * Float(room)))
            stars[index].flash = max(stars[index].flash, strength * (0.55 + 0.45 * Self.hash(twinkles, 22)))
            k += 1
        }
    }

    /// 連線的生長、抵達、淡出。
    private mutating func grow(dt: Float) {
        var index = 0
        while index < links.count {
            var link = links[index]
            let before = link.head
            // 光速固定，短的線先到；至少 0.09 秒，看得出是走過去的。
            link.head = min(1.15, link.head + dt / max(0.09, link.length / 1.9))
            if before < 1 && link.head >= 1 { stars[link.to].flash = max(stars[link.to].flash, 0.45 * link.alpha) }
            link.idle = link.wanted ? 0 : link.idle + dt
            if link.idle > 0.22 {
                link.alpha *= exp(-dt / 0.26)
                link.tail = min(1, link.tail + dt * 1.1)
            } else {
                link.alpha = min(1, link.alpha + dt * 5)
                link.tail = max(0, link.tail - dt * 4)
            }
            link.wanted = false
            if link.alpha < 0.012 || link.tail >= 1 {
                links.swapAt(index, links.count - 1)
                links.removeLast()
                continue
            }
            links[index] = link
            index += 1
        }
    }

    /// 節點之間連成「相對鄰近圖」：兩顆星之間沒有第三顆同時更靠近兩者才連線。
    /// 這種圖不會交叉、相鄰的線至少張開 60°，看起來就是一個個星座，不會是一把亂線。
    private mutating func connect() {
        var p = 0
        while p < nodes.count {
            let a = nodes[p]
            var q = p + 1
            while q < nodes.count {
                let b = nodes[q]
                let distance = simd_distance(stars[a].home, stars[b].home)
                if distance < Self.reach && isNeighbour(a, b, distance) && !crossesFigure(a, b) { want(a, b, distance) }
                q += 1
            }
            p += 1
        }
    }

    private func isNeighbour(_ a: Int, _ b: Int, _ distance: Float) -> Bool {
        var k = 0
        while k < nodes.count {
            let c = nodes[k]
            if c != a && c != b && max(simd_distance(stars[a].home, stars[c].home), simd_distance(stars[b].home, stars[c].home)) < distance { return false }
            k += 1
        }
        return true
    }

    /// 是否與靜止的星座圖形相交（共用端點不算）。
    private func crossesFigure(_ a: Int, _ b: Int) -> Bool {
        func side(_ p: SIMD2<Float>, _ q: SIMD2<Float>, _ r: SIMD2<Float>) -> Bool { (q.x - p.x) * (r.y - p.y) > (q.y - p.y) * (r.x - p.x) }
        let from = stars[a].home, to = stars[b].home
        var k = 0
        while k < figure.count {
            let c = Int(figure[k].x), d = Int(figure[k].y)
            k += 1
            if c == a || c == b || d == a || d == b { continue }
            let p = stars[c].home, q = stars[d].home
            if side(from, to, p) != side(from, to, q) && side(p, q, from) != side(p, q, to) { return true }
        }
        return false
    }

    private mutating func want(_ a: Int, _ b: Int, _ distance: Float) {
        var index = 0
        while index < links.count {
            if (links[index].from == a && links[index].to == b) || (links[index].from == b && links[index].to == a) {
                links[index].wanted = true
                links[index].length = distance
                return
            }
            index += 1
        }
        guard links.count < Self.maxLinks else { return }
        // 光從比較亮的星出發。
        let forward = stars[a].level >= stars[b].level
        links.append(Link(from: forward ? a : b, to: forward ? b : a, seed: Self.hash(a, b + 31), length: distance))
    }
}
