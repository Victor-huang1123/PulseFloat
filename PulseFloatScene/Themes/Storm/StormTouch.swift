import Foundation
import simd

/// 與 MSL 的 `StormTouchUniforms` 逐位元相同；欄位說明見 `StormShaders.rift`。
struct StormTouchUniforms: BitwiseCopyable {
    var grid, sway: SIMD4<Float>
}

/// 手撥開的雲與按下時的閃電。只在有人碰、還沒平復的時候存在，完全疊在原本的雲與鼓點的閃電上面。
///
/// 水氣是一張蓋滿視窗的粗格子（相對座標，視窗縮放也不會跑掉）：劃過的地方打開，之後一路合起來，剛好回到 0。
struct StormTouch {
    static let columns = 64, rows = 26
    /// 合起來的速度（每秒）；打開的程度最多 1.35，所以 2.9 秒之內一定合攏。
    private static let healing: Float = 0.47
    private static let strikeLimit = 16

    /// x 打開的程度、yz 水氣被帶走多遠（y 向上）。
    private(set) var vapour = [SIMD4<Float>](repeating: .zero, count: columns * rows)
    private(set) var strikes: [StormStrike] = []
    private(set) var isActive = true
    private var isOpen = false
    private var sway = SIMD2<Float>.zero
    private var time: Float = 0
    private var calm = false

    /// - Parameters:
    ///   - base: 雲底的高度（視窗高為 1）。
    ///   - weight: 爆點與張力進行中小於 1。
    mutating func update(_ pointer: PointerField, aspect: Float, base: Float, ground: Float, weight: Float, amount: Float, dt: Float) {
        time += dt
        (sway, calm) = (pointer.sway, pointer.calm)
        heal(dt)
        if pointer.presence > 0 { part(pointer, aspect: aspect, base: base, weight: weight, dt: dt) }
        var index = 0
        while index < strikes.count {
            strikes[index].age += dt * strikes[index].pace
            if strikes[index].age >= StormStrike.lifetime { strikes.remove(at: index) } else { index += 1 }
        }
        if let press = pointer.press {
            let point = SIMD2((press.x / pointer.size.x - 0.5) * aspect, 1 - press.y / pointer.size.y)
            strike(point, aspect: aspect, base: base, ground: ground, power: amount * (0.55 + 0.45 * weight), number: pointer.pressCount)
        }
        isActive = !pointer.isIdle || isOpen || !strikes.isEmpty
    }

    var uniforms: StormTouchUniforms {
        // 晃到快停時收得更細，最後一步才看不出來。
        let lean = sway * (simd_length(sway) / (simd_length(sway) + 0.08))
        return StormTouchUniforms(grid: SIMD4(Float(Self.columns), Float(Self.rows), 1, calm ? 1 : 0), sway: SIMD4(lean.x, -lean.y, time, 0))
    }

    // MARK: - 撥開

    private mutating func heal(_ dt: Float) {
        guard isOpen else { return }
        let fade = exp(-dt / 0.9)
        var index = 0, open = false
        while index < vapour.count {
            if vapour[index].x > 0 {
                var cell = vapour[index] * SIMD4(1, fade, fade, 1)
                cell.x -= Self.healing * dt
                vapour[index] = cell.x > 0 ? cell : .zero
                open = open || cell.x > 0
            }
            index += 1
        }
        isOpen = open
    }

    private mutating func part(_ pointer: PointerField, aspect: Float, base: Float, weight: Float, dt: Float) {
        // 手在雲的上方或下方時，氣流仍然碰得到最近的雲。
        func reach(_ point: SIMD2<Float>) -> SIMD2<Float> {
            let y = 1 - point.y / pointer.size.y, low = base + 0.09, high: Float = 0.70
            let near = y < low ? low + (y - low) * 0.22 : y > high ? high + (y - high) * 0.35 : y
            return SIMD2(point.x / pointer.size.x * aspect, near)
        }
        let a = reach(pointer.previous), path = reach(pointer.position) - a, length = simd_length_squared(path)
        let radius = 0.130 + 0.095 * pointer.pace
        let strength = (0.95 + 0.55 * pointer.pace) * pointer.presence * weight, rise = 1 - exp(-max(dt, 0.008) / 0.028)
        var wind = pointer.velocity / pointer.size.y * SIMD2(0.020, -0.020)
        let speed = simd_length(wind)
        if speed > 0.085 { wind *= 0.085 / speed }
        var row = 0
        while row < Self.rows {
            let y = 1 - (Float(row) + 0.5) / Float(Self.rows)
            var column = 0
            while column < Self.columns {
                let to = SIMD2((Float(column) + 0.5) / Float(Self.columns) * aspect, y) - a
                let along = length > 0 ? min(1, max(0, simd_dot(to, path) / length)) : 1
                let near = 1 - simd_length_squared(to - path * along) / (radius * radius)
                if near > 0 {
                    let index = row * Self.columns + column, target = min(1.35, near * (2 - near) * strength)
                    var cell = vapour[index]
                    if target > cell.x { cell.x += (target - cell.x) * rise }
                    cell.y += (wind.x - cell.y) * near * rise
                    cell.z += (wind.y - cell.z) * near * rise
                    vapour[index] = cell
                    isOpen = isOpen || cell.x > 0
                }
                column += 1
            }
            row += 1
        }
    }

    // MARK: - 按下

    /// 閃電從雲底穿過按下的地方打到地面；按在雲上時，從那一點竄出來。
    private mutating func strike(_ point: SIMD2<Float>, aspect: Float, base: Float, ground: Float, power: Float, number: Int) {
        let stretch = aspect / 2.6
        var dice = StormDice((Float(number % 4096) * 0.618_034 + 0.21).truncatingRemainder(dividingBy: 1))
        let isInCloud = point.y > base
        let heart = SIMD3(point.x / stretch, min(0.68, max(base + 0.10, point.y)), 0.08)
        func add(_ kind: StormStrike.Kind, at place: SIMD3<Float>, radius: Float, power: Float, foot: Float = 0, delay: Float = 0,
                 pace: Float = 0.62, _ segments: [StormSegment] = []) {
            if strikes.count >= Self.strikeLimit { strikes.removeFirst() }
            strikes.append(StormStrike(kind: kind, place: place, radius: radius, power: power, foot: foot, age: -delay * pace, segments: segments, pace: pace))
        }
        // 「減少動態效果」：只有雲從裡面亮起來。
        guard !calm else { add(.cloud, at: heart, radius: 0.24, power: 1.2 * power, pace: 0.5); return }

        let root = isInCloud ? point : SIMD2(point.x + dice.spread(0.12), base + 0.05)
        let foot = SIMD2(point.x + dice.spread(0.16), min(ground - 0.004, point.y))
        var trunk = isInCloud ? [] : StormChannel.path(from: root, to: point, sway: 0.15, levels: 4, dice: &dice)
        trunk += StormChannel.path(from: point, to: foot, sway: 0.13, levels: isInCloud ? 5 : 4, dice: &dice).dropFirst(isInCloud ? 0 : 1)
        let first = StormChannel.tree(trunk, below: base, width: 0.0115, branches: 5, dice: &dice)
        add(.ground, at: heart, radius: 0.27, power: 1.55 * power, foot: foot.x, first)
        // 回擊走同一條通道，岔出去的枝每次不同。
        add(.ground, at: heart, radius: 0.22, power: 1.10 * power, foot: foot.x, delay: 0.27, pace: 0.8,
            StormChannel.tree(trunk, below: base, width: 0.0085, branches: 4, dice: &dice))
        add(.ground, at: heart, radius: 0.19, power: 0.75 * power, foot: foot.x, delay: 0.50, pace: 0.9,
            StormChannel.tree(trunk, below: base, width: 0.0060, branches: 2, dice: &dice))
        // 雲底爬開的細網；雲裡的光一團一團往兩側滾出去。
        let web = SIMD2(root.x, isInCloud ? point.y : base + 0.012)
        add(.spider, at: SIMD3(heart.x, web.y, 0.2), radius: 0.14, power: 0.95 * power, foot: web.x, pace: 0.55,
            StormChannel.spider(at: web, strength: 1, reach: 0.42, dice: &dice))
        var index = 0
        while index < 2 {
            let x = heart.x + (index == 0 ? -1 : 1) * (0.26 + 0.12 * dice.next())
            add(.cloud, at: SIMD3(x, base + 0.09 + 0.14 * dice.next(), 0.05), radius: 0.20, power: 0.75 * power, delay: 0.07 + 0.09 * dice.next())
            index += 1
        }
    }
}

extension StormChannel {
    /// 一條已經決定的主幹，加上這一次的分枝；雲底以上的部分畫在雲的前面。
    static func tree(_ trunk: [SIMD2<Float>], below base: Float, width: Float, branches: Int, dice: inout StormDice) -> [StormSegment] {
        var segments: [StormSegment] = []
        segments.reserveCapacity(200)
        guard trunk.count > 2, let top = trunk.first, let foot = trunk.last else { return segments }
        append(trunk, from: width, to: width * 0.75, light: 1.1, layer: 0, into: &segments)
        let span = max(0.12, simd_length(foot - top))
        var index = 0, side: Float = dice.next() < 0.5 ? -1 : 1
        while index < branches {
            let place = 0.06 + 0.70 * (Float(index) + dice.next() * 0.8) / Float(branches)
            let start = trunk[min(trunk.count - 2, Int(place * Float(trunk.count - 1)))]
            let reach = span * (0.26 + 0.50 * dice.next()) * (1.15 - 0.6 * place), angle = side * (0.30 + 0.62 * dice.next())
            let branch = path(from: start, to: start + SIMD2(sin(angle), -cos(angle)) * reach, sway: 0.16, levels: 4, dice: &dice)
            append(branch, from: width * 0.55, to: width * 0.10, light: 0.78, layer: 0, into: &segments)
            var twig = 5
            while twig < 12 {
                let lean = angle + (twig == 5 ? -0.55 : 0.45) * side
                append(path(from: branch[twig], to: branch[twig] + SIMD2(sin(lean), -cos(lean)) * reach * 0.40, sway: 0.16, levels: 3, dice: &dice),
                       from: width * 0.28, to: width * 0.07, light: 0.55, layer: 0, into: &segments)
                twig += 5
            }
            if dice.next() < 0.75 { side = -side }
            index += 1
        }
        index = 0
        while index < segments.count {
            if max(segments[index].line.y, segments[index].line.w) > base { segments[index].look.w = 1 }
            index += 1
        }
        return segments
    }
}
