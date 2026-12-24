import Foundation
import simd

/// 手帶起的氣流：把前排的大燈推開、火苗吹旺，天上的小燈往兩旁散；按下就在那裡點起一盞新的，慢慢升進燈海。
///
/// 只在有人碰、還沒平復的時候存在。全部是疊在 `LanternRow` 上面的位移，最後剛好回到 0，前排自己的高度與亂數一步也沒有走偏。
/// 座標和 `LanternRow` 相同：畫面高 = 1、x 以中央為 0、y 向下。
struct LanternTouch {
    /// 天上氣流的格子；和 MSL 的 `lantern_draught` 相同。
    static let columns = 16, rows = 8
    private static let wishLimit = 6
    /// 新的一盞飛多久（秒）。
    private static let flight: Float = 2.5

    private struct Push {
        var x = TouchSpring(), y = TouchSpring()
        /// 火苗旺起來的程度。
        var flare: Float = 0
        var isStill: Bool { x.isStill && y.isStill && flare == 0 }
        /// 畫的時候用的位移：快停時收得更細，最後一步才看不出來。
        var shift: SIMD2<Float> {
            let v = SIMD2(x.value, y.value), length = simd_length(v)
            return v * (1.18 * length / (length + 0.030))
        }
    }
    private struct Wish {
        /// x 是寬度的比例。
        var from: SIMD2<Float>
        var glyph: Float, tint: Float, side: Float
        var age: Float = 0
    }

    private var pushes = [Push](repeating: Push(), count: LanternRow.most)
    private var air = [Push](repeating: Push(), count: columns * rows)
    private var wishes: [Wish] = []
    /// 前排還沒被推開時的位置（x、y、燈高），由上一幀記下。
    private var homes = [SIMD3<Float>](repeating: .zero, count: LanternRow.most)
    private var time: Float = 0
    private(set) var isActive = true
    /// 這一幀要畫的燈：原本的加上新點的。
    private(set) var lights: [LanternLight] = []
    /// 給 shader 的氣流：x、y 位移，z 火光。
    private(set) var draught = [SIMD4<Float>](repeating: .zero, count: columns * rows)

    init(row: LanternRow) {
        lights.reserveCapacity(row.lights.count + Self.wishLimit)
        remember(row)
    }

    // MARK: - 每一幀

    /// - Parameters:
    ///   - loud: 0 安靜…1 有音樂：有音樂時少推一點高度，頻譜才讀得出來。
    ///   - weight: 爆點與張力進行中小於 1。
    mutating func update(_ pointer: PointerField, row: LanternRow, aspect: Float, loud: Float, weight: Float, dt: Float) {
        time += dt
        let unit = 1 / pointer.size.y, place = SIMD2(pointer.position.x * unit - aspect / 2, pointer.position.y * unit)
        let from = SIMD2(pointer.previous.x * unit - aspect / 2, pointer.previous.y * unit)
        var wind = pointer.velocity * unit * 0.030
        let speed = simd_length(wind)
        if speed > 0.16 { wind *= 0.16 / speed }
        let hand = Hand(from: from, to: place, wind: wind, presence: pointer.presence, pace: pointer.pace, sway: pointer.sway, calm: pointer.calm, weight: weight)
        var stillness = blow(hand, count: row.count, loud: loud, dt: dt)
        bump(row.count, dt: dt)
        stillness = drift(hand, aspect: aspect, dt: dt) && stillness
        var index = 0
        while index < wishes.count {
            wishes[index].age += dt
            if wishes[index].age >= Self.flight { wishes.remove(at: index) } else { index += 1 }
        }
        if let press = pointer.press {
            light(SIMD2(press.x * unit - aspect / 2, press.y * unit), aspect: aspect, number: pointer.pressCount, calm: pointer.calm, count: row.count, weight: weight)
        }
        isActive = !pointer.isIdle || !stillness || !wishes.isEmpty || !pushes.allSatisfy(\.isStill)
    }

    private struct Hand {
        var from: SIMD2<Float>, to: SIMD2<Float>, wind: SIMD2<Float>
        var presence: Float, pace: Float, sway: SIMD2<Float>, calm: Bool, weight: Float

        /// 手離 `point` 多近 0...1，以及從手指向它的方向；tall 讓氣流往上下吹得更遠。
        func reach(_ point: SIMD2<Float>, radius: Float, tall: Float) -> (near: Float, away: SIMD2<Float>) {
            guard presence > 0 else { return (0, .zero) }
            let squash = SIMD2<Float>(1, 1 / tall), a = from * squash, path = to * squash - a, p = point * squash
            let length = simd_length_squared(path), along = length > 0 ? min(1, max(0, simd_dot(p - a, path) / length)) : 1
            let away = p - a - path * along, distance = simd_length(away), t = max(0, 1 - distance * distance / (radius * radius))
            return (presence * weight * t * t * (3 - 2 * t), away / (distance + 0.05))
        }
    }

    /// 前排：推開、吹起來、火苗旺一下；放手後各自以不同的快慢晃回來。
    private mutating func blow(_ hand: Hand, count: Int, loud: Float, dt: Float) -> Bool {
        var index = 0, still = true
        while index < count {
            var push = pushes[index]
            let home = homes[index], center = SIMD2(home.x, home.y - home.z * 0.5)
            let (near, away) = hand.reach(center, radius: 0.40 + 0.10 * hand.pace, tall: 1.5)
            let own = Float((index * 5) % 7) / 6
            var target = SIMD2<Float>.zero
            if !hand.calm {
                target = near * (away * SIMD2(0.105, 0.070) + hand.wind * SIMD2(1.0, 0.5) + SIMD2(0, -0.085))
                target.y *= 1 - 0.65 * loud
                target += hand.sway * SIMD2(0.115, 0.045) * (0.75 + 0.5 * own) * hand.weight
            }
            let pace: Float = 1.45 + 0.65 * own
            push.x.advance(dt: dt, to: target.x, frequency: pace, damping: 0.28, snap: 9e-4)
            push.y.advance(dt: dt, to: target.y, frequency: pace * 1.2, damping: 0.32, snap: 9e-4)
            push.flare = approach(push.flare, near, dt: max(dt, 0.008), attack: 0.035, release: 0.30, snap: 3e-3)
            pushes[index] = push
            still = still && push.isStill
            index += 1
        }
        while index < pushes.count { pushes[index] = Push(); index += 1 }
        return still
    }

    /// 相鄰的兩盞擠在一起時輕輕互推，推力一盞傳一盞。
    private mutating func bump(_ count: Int, dt: Float) {
        var index = 0
        while index + 1 < count {
            let a = homes[index], b = homes[index + 1]
            let overlap = pushes[index].x.value - pushes[index + 1].x.value - 0.022
            if overlap > 0, abs(a.y + pushes[index].y.value - b.y - pushes[index + 1].y.value) < 0.8 * max(a.z, b.z) {
                let force = min(0.10, overlap) * 95 * dt
                pushes[index].x.velocity -= force
                pushes[index + 1].x.velocity += force
            }
            index += 1
        }
    }

    /// 天上的氣流：每一格是一個彈簧，小燈在 shader 裡跟著附近的格子飄。
    private mutating func drift(_ hand: Hand, aspect: Float, dt: Float) -> Bool {
        var row = 0, still = true
        while row < Self.rows {
            var column = 0
            while column < Self.columns {
                let index = row * Self.columns + column
                let point = SIMD2((Float(column) / Float(Self.columns - 1) - 0.5) * aspect, Float(row) / Float(Self.rows - 1) * 0.8)
                var push = air[index]
                let (near, away) = hand.reach(point, radius: 0.36 + 0.10 * hand.pace, tall: 1)
                var target = SIMD2<Float>.zero
                if !hand.calm {
                    target = near * (away * 0.115 + hand.wind * 0.9) + hand.sway * SIMD2(0.055, 0.03) * hand.weight
                }
                push.x.advance(dt: dt, to: target.x, frequency: 1.0, damping: 0.52, snap: 8e-4)
                push.y.advance(dt: dt, to: target.y, frequency: 1.0, damping: 0.52, snap: 8e-4)
                push.flare = approach(push.flare, near, dt: max(dt, 0.008), attack: 0.03, release: 0.32, snap: 3e-3)
                air[index] = push
                let shift = push.shift
                draught[index] = SIMD4(shift.x, shift.y, push.flare, 0)
                still = still && push.isStill
                column += 1
            }
            row += 1
        }
        return still
    }

    // MARK: - 按下

    /// 點起一盞新的：附近的燈被熱氣推開，火光也跟著旺一下。
    private mutating func light(_ point: SIMD2<Float>, aspect: Float, number: Int, calm: Bool, count: Int, weight: Float) {
        var index = 0
        while index < count {
            let home = homes[index], away = SIMD2(home.x, home.y - home.z * 0.5) - point, distance = simd_length(away)
            let power = exp(-distance / 0.34) * weight
            pushes[index].flare = max(pushes[index].flare, min(1.5, 1.7 * power))
            if !calm {
                pushes[index].x.velocity += away.x / (distance + 0.04) * 1.35 * power
                pushes[index].y.velocity += away.y / (distance + 0.04) * 0.8 * power
            }
            index += 1
        }
        index = 0
        while index < air.count {
            let at = SIMD2((Float(index % Self.columns) / Float(Self.columns - 1) - 0.5) * aspect, Float(index / Self.columns) / Float(Self.rows - 1) * 0.8)
            let away = at - point, distance = simd_length(away), power = exp(-distance / 0.26) * weight
            air[index].flare = max(air[index].flare, min(1.5, 1.7 * power))
            if !calm {
                air[index].x.velocity += away.x / (distance + 0.05) * 1.1 * power
                air[index].y.velocity += away.y / (distance + 0.05) * 1.1 * power
            }
            index += 1
        }
        guard !calm else { return }
        if wishes.count >= Self.wishLimit { wishes.removeFirst() }
        let count = max(0, number) % 4096, papers: [Float] = [0, 1, 3, 1, 4, 2]
        wishes.append(Wish(from: SIMD2(point.x / aspect, point.y), glyph: Float((count * 7 + 3) % 12), tint: papers[count % papers.count],
                           side: (Float(count) * 0.618_034).truncatingRemainder(dividingBy: 1) - 0.5))
    }

    // MARK: - 畫之前

    /// 把位移加到這一幀的燈上，接著放上新點的。
    mutating func arrange(_ row: LanternRow, aspect: Float, vanish: Float) {
        remember(row)
        lights.removeAll(keepingCapacity: true)
        let escaped = row.lights.count - LanternRow.most
        var index = 0
        while index < row.lights.count {
            var light = row.lights[index]
            if index >= escaped, index - escaped < row.count {
                let push = pushes[index - escaped], shift = push.shift, own = Float(index)
                light.place.x += shift.x
                light.place.y += shift.y
                // 線繫在竹圈上：燈頂傾得比燈腳多，每一盞輕重不同。
                light.place.w += shift.x * (2.6 + 1.1 * own.truncatingRemainder(dividingBy: 3) / 2)
                light.look.y += push.flare * (0.50 + 0.09 * sin(time * 23 + own * 2.1) + 0.06 * sin(time * 37 + own))
            }
            lights.append(light)
            index += 1
        }
        index = 0
        while index < wishes.count {
            lights.append(shown(wishes[index], aspect: aspect, vanish: vanish))
            index += 1
        }
    }

    private mutating func remember(_ row: LanternRow) {
        let first = row.lights.count - LanternRow.most
        var index = 0
        while index < homes.count {
            let place = row.lights[first + index].place
            homes[index] = SIMD3(place.x, place.y, place.z)
            index += 1
        }
    }

    private func shown(_ wish: Wish, aspect: Float, vanish: Float) -> LanternLight {
        let t = wish.age / Self.flight, start = SIMD2(wish.from.x * aspect, wish.from.y)
        // 點起來的那一刻紙袋還有點扁，熱氣一衝就鼓起來；先停一下，再越升越快、越來越遠。
        let puff = 1 - exp(-wish.age / 0.07) * cos(wish.age * 17), stretch = 0.72 + 0.28 * puff
        let go = max(0, t - 0.05) / 0.95, rise = go * go * (1.9 - 0.9 * go), far = 1 / (1 + 3.4 * go * go + 0.9 * go)
        let end = SIMD2(start.x * 0.62 + vanish * 0.25 + wish.side * 0.35, min(start.y - 0.26, 0.13 + 0.10 * abs(wish.side)))
        let size = LanternRow.tall * 1.50 * stretch * far
        let swing = sin(wish.age * 3.1 + wish.side * 5) * min(1, wish.age * 1.6)
        var light = LanternLight()
        light.place = SIMD4(start.x + (end.x - start.x) * rise + 0.030 * swing * (1 - 0.5 * go), start.y + (end.y - start.y) * rise + size * 0.45,
                            size, 0.17 * cos(wish.age * 3.1 + wish.side * 5) * min(1, wish.age * 2) * (1 - 0.4 * go))
        light.look = SIMD4(wish.side * 0.3 + wish.side * 1.4 * go, 1.12 - 0.20 * t + 1.1 * exp(-wish.age / 0.20) + 0.05 * sin(wish.age * 21), wish.glyph, wish.tint)
        light.air = SIMD4(min(1, (1 - t) / 0.32), 0, 0.40 * go, 0.20 + 0.25 * rise)
        return light
    }
}
