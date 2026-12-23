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
        var prominence: Float = 0
        var flash: Float = 0
        var place: SIMD2<Float> { home + outward * (level * 0.055) }
        /// 顯示亮度：靜止星等加上音量。
        var light: Float { min(1.25, magnitude * 0.50 * (1 - 0.45 * level) + level * level * (0.46 + 0.50 * prominence)) }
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
    /// 圖形上的主星（用來放希臘字母）。
    private(set) var principals: [Int] = []
    private(set) var stars: [Star] = []
    private(set) var links: [Link] = []
    /// 目前最大聲的星與低音星（沒有星星時為 nil）。
    private(set) var loudest: Int?
    private(set) var bassStar: Int?
    private var aspect: Float = 0
    private var dwell: Float = 0
    private var twinkles = 0
    private var moving = false
    private var candidates: [Int] = []

    static let maxLinks = 40
    /// 主星在黃道的哪一側（−1 上、+1 下），決定星座圖形的樣子。
    private static let figureSides: [Float] = [1, -1, 1, -1, 1, -1, 1, -1, 1, -1, 1]
    static let margin: Float = 0.06

    var isAtRest: Bool { !moving && links.isEmpty }

    static func ecliptic(_ t: Float) -> Float { 0.5 + 0.17 * sin(5.0265 * t + 0.7) + 0.05 * sin(14.451 * t + 2.1) }

    private static func hash(_ index: Int, _ salt: Int) -> Float {
        var h = UInt32(truncatingIfNeeded: index + 1) &* 0x9E37_79B1 ^ UInt32(truncatingIfNeeded: salt + 7) &* 0x85EB_CA77
        h = (h ^ (h >> 15)) &* 0x2C1B_3C6D
        h = (h ^ (h >> 12)) &* 0x297A_2D39
        h ^= h >> 15
        return Float(h >> 8) / Float(1 << 24)
    }

    // MARK: - 佈局

    /// 頻段數或寬高比改變時重新排星；位置只由編號決定。
    private mutating func layOut(count: Int, aspect: Float) {
        self.aspect = aspect
        stars.removeAll(keepingCapacity: true)
        links.removeAll(keepingCapacity: true)
        figure.removeAll()
        principals.removeAll()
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
        var group = 0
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
    }

    // MARK: - 每幀

    mutating func update(values: [Float], aspect rawAspect: Float, beat: BeatField, amount: Float) {
        let aspect = min(8, max(0.5, rawAspect)), dt = beat.dt
        if stars.count != values.count || self.aspect != aspect { layOut(count: values.count, aspect: aspect) }
        moving = false
        guard !stars.isEmpty else { return }
        let count = stars.count, half = dt * 0.5
        let fadeIn = 1 - exp(-dt / 0.04), fadeOut = 1 - exp(-dt / 0.24), cool = exp(-dt / 0.20)
        let window = count >= 48 ? 2 : 1
        var top = 0, low = 0, index = 0
        while index < count {
            let raw = BeatField.sample(values, index)
            let target = raw > 0.02 ? (raw - 0.02) / 0.98 : 0
            var level = stars[index].level, speed = stars[index].speed
            let stiffness: Float = target > level ? 2600 : 420, damping: Float = target > level ? 64 : 36
            var pass = 0
            while pass < 2 {
                speed += ((target - level) * stiffness - speed * damping) * half
                level += speed * half
                pass += 1
            }
            if !level.isFinite || !speed.isFinite { level = target; speed = 0 }
            if target == 0 && level < 0.004 && abs(speed) < 0.2 { level = 0; speed = 0 }
            if level < 0 { level = 0; speed = max(0, speed) }
            level = min(1.1, level)
            stars[index].level = level
            stars[index].speed = speed

            var peak = target > 0.25
            var k = max(0, index - window)
            while peak && k <= min(count - 1, index + window) {
                if k != index && BeatField.sample(values, k) > raw { peak = false }
                k += 1
            }
            var prominence = stars[index].prominence
            prominence += ((peak ? 1 : 0) - prominence) * (peak ? fadeIn : fadeOut)
            stars[index].prominence = prominence < 0.004 ? 0 : prominence
            let flash = stars[index].flash * cool
            stars[index].flash = flash < 0.004 ? 0 : flash
            if level != 0 || stars[index].prominence != 0 || stars[index].flash != 0 { moving = true }
            if level > stars[top].level { top = index }
            if index <= count / 3 && level > stars[low].level { low = index }
            index += 1
        }
        choose(top: top, low: low, dt: dt)
        if let hit = beat.kickHit, let bassStar { stars[bassStar].flash = max(stars[bassStar].flash, min(1.2, hit.strength * (0.55 + 0.45 * amount))) }
        if let hit = beat.snapHit { twinkle(hit.strength * (0.4 + 0.5 * amount)) }
        if !moving { loudest = nil }
        grow(dt: dt)
        connect()
    }

    /// 最大聲的星有遲滯與最短停留時間，準星才不會跳來跳去；低音星決定重力波從哪裡來。
    private mutating func choose(top: Int, low: Int, dt: Float) {
        dwell += dt
        if let current = loudest, current < stars.count {
            if top != current && dwell > 0.35 && stars[top].level > stars[current].level * 1.12 + 0.02 {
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

    /// 響亮的局部峰值依頻率往高處連到最近的同伴，像沿著頻譜畫出星座；夠大聲的再多連一條支線。
    private mutating func connect() {
        candidates.removeAll(keepingCapacity: true)
        var index = 0
        while index < stars.count {
            if stars[index].prominence > 0.30 && stars[index].level > 0.22 { candidates.append(index) }
            index += 1
        }
        var p = 0
        while p < candidates.count {
            let a = candidates[p]
            var ahead = -1, near = -1
            var d1 = Float.greatestFiniteMagnitude, d2 = d1
            var q = 0
            while q < candidates.count {
                let b = candidates[q]
                let distance = simd_distance(stars[a].place, stars[b].place)
                if q > p && q <= p + 3 && distance > 0.10 && distance < 0.72 && distance < d1 { ahead = b; d1 = distance }
                if q > p + 1 && distance > 0.14 && distance < 0.42 && distance < d2 { near = b; d2 = distance }
                q += 1
            }
            if ahead >= 0 { want(a, ahead, d1) }
            if p % 2 == 0 && near >= 0 && near != ahead && stars[a].level > 0.62 && stars[near].level > 0.60 { want(a, near, d2) }
            p += 1
        }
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
