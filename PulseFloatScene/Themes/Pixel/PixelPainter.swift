import Foundation
import PulseFloatCore

/// 把遊戲狀態畫成兩層索引畫布：world 會跟著換關翻面，actors（主角、特效、字）不翻。
final class PixelPainter {
    /// 光源：x、y、半徑、強度（階數）。
    private(set) var lights = [SIMD4<Float>](repeating: .zero, count: 6)
    var beam = SIMD4<Float>.zero
    let world = PixelCanvas(width: 1, height: 1), actors = PixelCanvas(width: 1, height: 1)
    let hero = PixelHero(), boss = PixelCanvas(width: PixelBoss.width, height: PixelBoss.height)
    /// 需要自己描邊的小圖先畫在這裡。
    let stamp = PixelCanvas(width: 40, height: 40)
    private var bossKey = -1
    private(set) var heights: [Int] = []
    var width: Int { world.width }
    var height: Int { world.height }
    /// 縮圖：主角靠左、大王只露出上半身，讓出最多的位置。
    var compact: Bool { height <= 60 }
    private(set) var heroX = 0, amount: Float = 1, fine = true
    private var lightCount = 0

    /// 有人碰的時候才有。
    private var touch: PixelTouch?

    func paint(_ game: PixelGame, _ beat: BeatField, width: Int, height: Int, amount: Float, fine: Bool, touch: PixelTouch? = nil) {
        self.touch = touch
        world.resize(width: width, height: height)
        actors.resize(width: width, height: height)
        world.clear()
        actors.clear()
        if heights.count != width { heights = [Int](repeating: 0, count: width) }
        self.amount = amount
        self.fine = fine
        heroX = Int((Float(width) * Self.heroPlace(height)).rounded())
        lightCount = 0
        beam = .zero
        var i = 0
        while i < lights.count { lights[i] = .zero; i += 1 }

        let drop: Float? = beat.drop.strength > 0 ? beat.drop.age : nil
        measureGround(game, beat, drop)
        if let drop { bossInDrop(game, drop) } else if game.bossRise > 0 { bossRising(game, beat) }
        ground(game, beat, drop)
        if fine, height > 60 { weather(game, drop) }
        road(game, drop)
        if let drop {
            film(game, drop)
        } else {
            if let touch, game.bossRise <= 0.12 { watch(game, touch) } else { star(game) }
            if game.bossRise > 0 { charge(game, beat) }
        }
        effects(game)
        if let touch { touched(game, touch) }
        if height > 60 { purse(game, drop) }
    }

    /// 主角站在畫面寬度的幾成。
    static func heroPlace(_ height: Int) -> Float { height > 60 ? 0.35 : 0.26 }

    func light(_ x: Int, _ y: Int, _ radius: Float, _ power: Float) {
        guard fine, lightCount < lights.count else { return }
        lights[lightCount] = SIMD4(Float(x) + 0.5, Float(y) + 0.5, radius, power)
        lightCount += 1
    }

    /// 地面在 x 這一欄的高度（由畫布頂端算起的 y）。
    func floor(_ x: Int) -> Int { heights.isEmpty ? height : height - heights[min(heights.count - 1, max(0, x))] }

    /// 一欄屬於哪一關：翻牌翻到一半時換成下一關。
    func stage(_ x: Int, _ game: PixelGame, _ drop: Float?) -> PixelStage {
        guard let drop else { return game.stage }
        return PixelDrop.flipped(x, width, drop) ? game.stage : game.previous
    }

    // MARK: 地形就是頻譜

    private func measureGround(_ game: PixelGame, _ beat: BeatField, _ drop: Float?) {
        let scroll = Int(game.distance.rounded(.down)), base: Float = compact ? 8 : 13, range: Float = compact ? 15 : 27, place = Self.heroPlace(height)
        let lift = PixelDrop.lift(drop) ?? min(1, game.bossRise * 1.15)
        let calm = min(1, max(0, (game.idle - 0.3) / 0.9))
        var x = 0
        while x < width {
            // 每個方塊 5 格寬，跟著世界捲動；高度取自它現在所在位置的頻段。
            let inBlock = (x + scroll) % 5, middle = x - inBlock + 2
            let u = min(1, max(0, (Float(middle) + 0.5) / Float(width)))
            var level = BeatField.sample(game.levels, at: u)
            let away = abs(Float(middle - heroX))
            // 主角腳下的幾塊取附近的平均，跑起來才不會一步一跳。
            if away < 14 {
                let near = (BeatField.sample(game.levels, at: place - 0.06) + BeatField.sample(game.levels, at: place) + BeatField.sample(game.levels, at: place + 0.06)) / 3
                level += (near - level) * min(1, (14 - away) / 7)
            }
            var h = base + range * level * (0.55 + 0.45 * level) + shock(beat, middle, drop) * (1 - calm)
            if lift > 0 {
                // 醞釀時方塊把主角托高成一座台子。
                let dome = max(0, 1 - max(0, away - 9) / 16)
                h += (max(h, base + 13) - h) * dome * dome * lift
                if middle > heroX { h += (min(h, base + (compact ? 0 : 5)) - h) * lift * 0.7 * min(1, Float(middle - heroX) / 40) }
            }
            if let touch { h += touch.lift(middle) }
            heights[x] = max(3, Int(h.rounded()))
            x += 1
        }
    }

    /// 大鼓：由主角腳下往兩側傳出去的一道起伏。
    private func shock(_ beat: BeatField, _ x: Int, _ drop: Float?) -> Float {
        var sum: Float = 0, i = 0
        let d = abs(Float(x - heroX))
        while i < beat.kicks.slots.count {
            let p = beat.kicks.slots[i]
            if p.strength > 0.15, p.age < 0.7 {
                let w = (d - p.age * 190) / 9
                sum += exp(-w * w) * exp(-p.age * 2.6) * p.strength * p.strength * 6 * min(1.4, amount)
            }
            i += 1
        }
        if let drop, drop < 0.9 {
            let w = (d - drop * 240) / 16
            sum += exp(-w * w) * exp(-drop * 1.8) * 11
        }
        return min(13, sum)
    }

    private func ground(_ game: PixelGame, _ beat: BeatField, _ drop: Float?) {
        let scroll = Int(game.distance.rounded(.down))
        var x = 0
        while x < width {
            let worldX = x + scroll, inBlock = worldX % 5, block = worldX / 5, top = height - heights[x]
            let middle = x - inBlock + 2, stage = stage(x, game, drop), soil = PixelArt.soil[stage.rawValue]
            let level = BeatField.sample(game.levels, at: min(1, max(0, Float(middle) / Float(width))))
            // 越響的方塊草皮越厚越亮；波前經過時最上排變成白的。
            let isTouched = touch.map { $0.lift(middle) > 2.2 } ?? false, hot = shock(beat, middle, drop) > 2.4 || level > 0.82 || isTouched
            let depth = 2 + Int(pixelHash(worldX % 640, 3) * 2.99) + (stage == .snow ? 1 : 0)
            var y = top
            while y < height {
                let d = y - top
                var ink: UInt8
                if d == 0 { ink = hot ? Ink.white : Ink.cover + 2 }
                else if d == 1 { ink = hot ? Ink.cover + 2 : (inBlock == 4 ? Ink.cover : Ink.cover + 1) }
                else if d <= depth { ink = d == depth || inBlock == 4 ? Ink.cover : Ink.cover + 1 }
                else if d == depth + 1 { ink = Ink.ground }
                else {
                    ink = soil.pixels[(d % 10) * 10 + worldX % 10]
                    if inBlock == 4 { ink = d < 16 ? Ink.ground : max(Ink.ground, ink - 1) } else if inBlock == 0, ink < Ink.ground + 3 { ink += 1 }
                    // 往深處兩段變暗，交界抖動。
                    let deep = Float(d - 12) / 14 + pixelDither(worldX, y) * 0.8
                    if deep > 0.9, ink > Ink.ground { ink -= 1 }
                    // 每根活塞一盞小燈：這一段頻率響了才亮。
                    if inBlock == 2, d == depth + 3 || d == depth + 4, level > 0.42 || isTouched { ink = Ink.gold + (level > 0.68 ? 2 : 1) }
                }
                world.put(x, y, ink)
                y += 1
            }
            // 站在這一塊上的小東西；營火旁的空地不放。
            let clearing = game.idle > 0.3 && abs(middle - heroX - 6) < 24
            if inBlock == 2, height > 60, !clearing, block % 4 == 1, pixelHash(block % 128, 5) > 0.42 {
                let set = PixelArt.decor[stage.rawValue], sprite = set[Int(pixelHash(block % 128, 6) * 2.99)]
                world.draw(sprite, x - sprite.width / 2, top - sprite.height + 1)
            }
            x += 1
        }
    }

    private func weather(_ game: PixelGame, _ drop: Float?) {
        var i = 0
        let count = 26
        while i < count {
            let seedX = pixelHash(i, 71), seedY = pixelHash(i, 72), rate = 0.6 + pixelHash(i, 73) * 0.8
            let fall = Double(seedY) * 90 + game.clock * Double(rate) * 13
            let drift = Double(seedX) * Double(width) - game.distance * Double(rate) * 0.5 + 6 * sin(game.clock * Double(rate) + Double(i))
            var x = Int(drift.truncatingRemainder(dividingBy: Double(width)))
            if x < 0 { x += width }
            let y = Int(fall.truncatingRemainder(dividingBy: Double(height)))
            switch stage(x, game, drop) {
            case .snow: if y < floor(x) { world.put(x, y, Ink.white); if i % 4 == 0 { world.put(x + 1, y, Ink.white) } }
            case .desert: if i % 3 == 0, y < floor(x), y > height / 3 { world.rect(x, y, 3, 1, Ink.cover + 1) }
            case .castle:
                // 餘火往上飄。
                if i % 3 == 0 { let up = height - 1 - y; if up < floor(x) { world.put(x, up, up > height / 2 ? Ink.gold + 1 : Ink.foe + 1) } }
            case .meadow:
                if i % 4 == 0, y < floor(x) { world.put(x, y, Ink.cloth + 2); world.put(x + (Int(game.clock * 6) + i) % 2, y + 1, Ink.cloth + 1) }
            }
            i += 1
        }
    }

    // MARK: 路上

    /// 描好邊的小圖；底部中央對準 (x, y)。
    func put(_ sprite: PixelSprite, _ x: Int, _ y: Int, on canvas: PixelCanvas, recolor: UInt8 = 0) {
        stamp.clear()
        stamp.draw(sprite, 1, 1, recolor: recolor)
        stamp.outline()
        canvas.stamp(stamp, x, y, anchorX: 1 + sprite.width / 2, anchorY: sprite.height)
    }

    /// 爆點期間只畫在已經翻開的地方。
    private func road(_ game: PixelGame, _ drop: Float?) {
        func shown(_ x: Int) -> Bool { stage(min(width - 1, max(0, x)), game, drop) == game.stage }
        var i = 0
        while i < game.coins.count {
            let c = game.coins[i], x = heroX + Int(c.x.rounded())
            if x > -6, x < width + 6, shown(x) {
                let y = floor(heroX) - Int(c.y) - (c.taken > 0 ? Int(c.taken * 46) : 0)
                let phase = Int(game.spin * (c.taken >= 0 ? 2 : 1)) + i
                if c.taken < 0.2 { put(PixelArt.coin[phase & 3], x, y, on: world) } else { put(PixelArt.spark, x, y, on: world) }
            }
            i += 1
        }
        i = 0
        while i < game.crates.count {
            let x = heroX + 19 + Int((game.crates[i].due * PixelGame.pace).rounded())
            if x < width + 8, shown(x) { put(PixelArt.crate, x, floor(x) + 1 - (touch?.bump(game.crates[i].seed) ?? 0), on: world) }
            i += 1
        }
        i = 0
        let set = PixelArt.foes[game.stage.rawValue]
        while i < game.walkers.count {
            let w = game.walkers[i], x = heroX + Int((w.due * PixelGame.pace).rounded())
            if x > -8, x < width + 8, shown(x), touch?.hides(w.seed) != true {
                let step = Int(game.clock * (game.bossRise > 0.05 ? 14 : 7)) + w.seed
                let hop = step & 1 == 0 ? 0 : (game.stage == .castle ? 2 : 1)
                // 和木箱走到同一個位置時，就站到箱子上。
                let feet = floor(x) + 1 - hop - ride(x, game)
                put(set[step & 1], x, feet, on: world)
                // 大王要來了，或是手指伸到面前：嚇一跳。
                if game.bossRise > 0.05 || startled(x) { put(PixelArt.bang, x, feet - 14, on: world) }
            }
            i += 1
        }
    }

    private func ride(_ x: Int, _ game: PixelGame) -> Int {
        var i = 0
        while i < game.crates.count {
            if abs(heroX + 19 + Int((game.crates[i].due * PixelGame.pace).rounded()) - x) < 10 { return 10 }
            i += 1
        }
        return 0
    }

    // MARK: 主角

    /// 平常的主角：跑、跳、揮劍、站定集氣，或在營火旁睡覺。
    func star(_ game: PixelGame) {
        if game.camp > 0 { camp(game); return }
        let ground = floor(heroX), x = heroX + Int(game.lunge.rounded())
        let up = min(Int(game.altitude.rounded()), max(0, ground - 21))
        var pose = PixelHeroPose(kind: .run, frame: Int(game.distance / 4.2))
        pose.lift = -game.climb * 7
        if game.bossRise > 0.12 { pose = PixelHeroPose(kind: .charge, frame: Int(game.clock * 12)) }
        else if game.slashAge < PixelGame.slashTime { pose.kind = .slash; pose.progress = game.slashAge / PixelGame.slashTime }
        else if up > 0 { pose.kind = game.climb > -0.15 ? .rise : .fall; pose.frame = Int(game.clock * 12) }
        else if game.jumpAge < game.jumpTime + 0.07, game.jumpHeight > 9 { pose.kind = .land }
        else if game.speed < 0.25 { pose.kind = .stand; pose.frame = Int(game.clock * 8) }
        stand(pose, x, ground - up)
        if game.slashAge < PixelGame.slashTime { slash(x + 3, ground - up - 9, game.slashAge / PixelGame.slashTime) }
    }

    private func startled(_ x: Int) -> Bool {
        guard let touch, touch.isWatching else { return false }
        return abs(Float(x) - touch.hand.x) < 11 && touch.hand.y < Float(height - floor(x)) + 26
    }

    func stand(_ pose: PixelHeroPose, _ x: Int, _ y: Int, recolor: UInt8 = 0, flipped: Bool = false) {
        hero.compose(pose)
        actors.stamp(hero.canvas, x, y, anchorX: PixelHero.anchorX, anchorY: PixelHero.anchorY - 1, recolor: recolor, flipped: flipped)
    }

    /// 劍光：一彎由上往下掃的月牙，頭寬尾細。
    func slash(_ x: Int, _ y: Int, _ p: Float) {
        let head = -2.0 + min(1, p * 2.6) * 3.2, tail = -2.0 + max(0, p * 2.2 - 0.75) * 3.2
        var dy = -19
        while dy <= 19 {
            var dx = -8
            while dx <= 21 {
                let r = Float(dx * dx + dy * dy).squareRoot(), a = atan2(Float(dy), Float(dx))
                if a < Float(head), a > Float(tail) {
                    let along = (a - Float(tail)) / Float(head - tail), thick = 1 + 5.5 * along * (1.25 - p)
                    if r < 18, r > 18 - thick { actors.put(x + dx, y + dy, r > 17 ? Ink.gold + 2 : (r > 18 - thick * 0.6 ? Ink.white : Ink.cloth + 2)) }
                }
                dx += 1
            }
            dy += 1
        }
    }

    private func camp(_ game: PixelGame) {
        let t = game.camp, x = heroX, ground = floor(x)
        let asleep = t > 1.1
        stand(PixelHeroPose(kind: asleep ? .sleep : .sit), x - 3, ground)
        campfire(game)
        guard asleep else { return }
        put(PixelArt.snore, x + 8, ground - 18, on: actors)
        if t > 1.3 { actors.draw(PixelArt.snore, x + 12, ground - 30) }
    }

    /// 營火；blaze 是有人來時火燒旺一點。
    func campfire(_ game: PixelGame, blaze: Float = 0) {
        let t = game.camp, x = heroX
        // 木柴掉下來彈一下，再點著。
        let fall = min(1, t / 0.28), bounce = t < 0.28 ? Int(24 * (1 - fall * fall)) : (t < 0.42 ? Int(3 * sin((t - 0.28) / 0.14 * .pi)) : 0)
        let fireX = x + 18, fireY = floor(fireX) + 1
        put(PixelArt.logs, fireX, fireY - bounce, on: actors)
        guard t > 0.5 else { return }
        let frame = Int(t * 9), flame = PixelArt.flames[t > 1.4 ? 0 : frame & 1]
        actors.draw(flame, fireX - 5, fireY - 4 - flame.height)
        light(fireX, fireY - 8, min(46, (t - 0.5) * 90) + 14 * blaze, 1.9 + 0.5 * blaze)
        for i in 0..<4 { actors.put(fireX - 3 + i * 2 + (i & 1), fireY - 15 - i * 4, i > 2 ? Ink.gold : Ink.gold + 1) }
    }

    // MARK: 特效

    private func effects(_ game: PixelGame) {
        var i = 0
        while i < game.events.count {
            let e = game.events[i], x = heroX + Int(e.x.rounded()), y = floor(x) - Int(e.y)
            switch e.kind {
            case .stomp: stomp(e, x, y, game)
            case .smash: shatter(e, x, y)
            case .dust: dust(x, floor(heroX), e.age, count: e.value > 0 ? 8 : 4)
            case .puff: puff(x, y, e.age, size: e.value > 0 ? 9 : 6)
            case .twinkle: if e.age < 0.16 { put(PixelArt.spark, x, floor(heroX) - Int(e.y), on: actors) }
            }
            i += 1
        }
    }

    func stomp(_ e: PixelGame.Event, _ x: Int, _ y: Int, _ game: PixelGame) {
        // 先扁成一片閃白，下一瞬間炸成它自己顏色的方塊。
        if e.age < 0.07 {
            actors.rect(x - 8, y - 2, 17, 4, Ink.line); actors.rect(x - 7, y - 1, 15, 2, Ink.white)
        }
        let count = fine ? 16 : 8, power = min(1.3, 0.6 + amount * 0.4)
        var i = 0
        while i < count {
            let a = Float(i) / Float(count) * .pi, speed = (52 + 60 * pixelHash(i, e.seed)) * power
            let life = 0.32 + 0.24 * pixelHash(i, e.seed + 1)
            if e.age < life {
                let px = x + Int(cos(a) * speed * e.age), py = y - 2 - Int(sin(a) * speed * 1.1 * e.age - 170 * e.age * e.age)
                let size = e.age < life * 0.55 ? 3 : (e.age < life * 0.8 ? 2 : 1)
                actors.rect(px, py, size, size, i % 4 == 0 ? Ink.white : (i % 4 == 2 ? Ink.gold + 2 : Ink.foe + UInt8(i % 3)))
            }
            i += 1
        }
        if e.age < 0.2 { ring(x, y - 3, 6 + e.age * 90, Ink.gold + 2, squash: 0.45) }
        light(x, y - 4, 26, 1.6 * max(0, 1 - e.age * 4))
        if height > 60 { number(e.value * 100, x + 11, y - 15 - Int(26 * (1 - pow(1 - min(1, e.age / 0.5), 3))), on: actors, visible: e.age < 0.62) }
    }

    private func shatter(_ e: PixelGame.Event, _ x: Int, _ y: Int) {
        if e.age < 0.05 { put(PixelArt.crate, x, y + 6, on: actors, recolor: Ink.white) }
        var i = 0
        while i < 10 {
            let vx = 26 + 95 * pixelHash(i, e.seed), vy = 40 + 90 * pixelHash(i, e.seed + 3), life = 0.34 + 0.2 * pixelHash(i, e.seed + 5)
            if e.age < life {
                let px = x - 4 + (i % 3) * 4 + Int(vx * e.age), py = y - (i / 3) * 3 - Int(vy * e.age - 260 * e.age * e.age)
                let long = (i + Int(e.age * 16)) & 1 == 0
                // 木片：亮面加一道暗邊，不描整圈，碎片才不會糊成一團黑。
                actors.rect(px, py, long ? 5 : 2, long ? 2 : 5, i % 3 == 0 ? Ink.gold + 2 : Ink.gold + 1)
                actors.rect(px + (long ? 0 : 2), py + (long ? 2 : 0), long ? 5 : 1, long ? 1 : 5, Ink.ground)
            }
            i += 1
        }
        if e.age < 0.45 { put(PixelArt.coin[Int(e.age * 20) & 3], x + 8 + Int(e.age * 70), y - 8 - Int(110 * e.age - 190 * e.age * e.age), on: actors) }
    }

    private func dust(_ x: Int, _ y: Int, _ age: Float, count: Int) {
        guard age < 0.32 else { return }
        var i = 0
        while i < count {
            let side: Float = i & 1 == 0 ? -1 : 1, spread = (6 + 26 * pixelHash(i, count)) * (1 - pow(1 - age / 0.32, 2))
            let size = max(1, Int(3.6 - age * 9)), px = x + Int(side * (3 + spread)), py = y - 1 - Int(age * 14 * pixelHash(i, 8))
            actors.rect(px, py - size + 1, size, size, i % 3 == 0 ? Ink.white : Ink.grey)
            i += 1
        }
    }

    func puff(_ x: Int, _ y: Int, _ age: Float, size: Float) {
        guard age < 0.36 else { return }
        var i = 0
        while i < 6 {
            let a = Float(i) / 6 * 2 * .pi, d = size * (0.3 + age * 2.2), r = size * 0.5 * (1 - age / 0.36)
            if r > 0.6 { actors.disc(x + Int(cos(a) * d), y - Int(sin(a) * d * 0.8 + age * 10), r, i & 1 == 0 ? Ink.white : Ink.grey) }
            i += 1
        }
    }

    func ring(_ cx: Int, _ cy: Int, _ radius: Float, _ ink: UInt8, squash: Float) {
        let n = Int(radius * 5)
        var i = 0
        while i < n {
            let a = Float(i) / Float(n) * 2 * .pi
            // 斷續的線段比完整的圓更像手繪。
            if (i * 12 / n) % 3 != 2 { actors.put(cx + Int((cos(a) * radius).rounded()), cy + Int((sin(a) * radius * squash).rounded()), ink) }
            i += 1
        }
    }

    // MARK: 抬頭顯示

    func number(_ value: Int, _ x: Int, _ y: Int, on canvas: PixelCanvas, visible: Bool = true) {
        guard visible else { return }
        stamp.clear()
        var digits = 1, rest = max(0, value)
        while rest >= 10 { rest /= 10; digits += 1 }
        rest = max(0, value)
        var i = digits - 1
        while i >= 0 {
            stamp.draw(PixelArt.digits[rest % 10], 1 + i * 4, 1)
            rest /= 10
            i -= 1
        }
        stamp.outline()
        canvas.stamp(stamp, x, y, anchorX: 1, anchorY: 1)
    }

    private func purse(_ game: PixelGame, _ drop: Float?) {
        var shown = game.purse, slide = max(game.idle / 0.4, game.bossRise * 2)
        if let drop {
            shown -= PixelDrop.coinCount - PixelDrop.arrived(drop)
            slide = max(0, min(1, (1.35 - drop) / 0.25))
        } else if let touch, touch.reward > 0 {
            // 按出金幣時，靜音中收起來的計數也滑出來。
            slide = min(slide, 1 - min(1, min(touch.reward / 0.25, (1.5 - touch.reward) / 0.12)))
        }
        let y = 9 - Int(min(1, slide) * 18)
        guard y > -8 else { return }
        put(PixelArt.coin[Int(game.spin / 2) & 3], 17, y + 6, on: actors)
        number(shown % 1000, 23, y, on: actors)
    }

    // MARK: 魔王的底圖

    /// 同一個姿勢只雕一次。
    func sculpt(_ stage: PixelStage, frame: Int, hurt: Bool) {
        let key = (stage.rawValue * 4096 + (frame & 1023)) * 2 + (hurt ? 1 : 0)
        guard key != bossKey else { return }
        bossKey = key
        PixelBoss.paint(stage, frame: frame, hurt: hurt, on: boss)
    }
}
