import Foundation
import PulseFloatCore

/// 爆點的短片：光束（0）→ 大王一塊塊崩掉（0.1–0.8）→ 金幣噴泉與「過關！」（0.5–1.7）→ 世界翻牌（1.4–2.3）→ 落地續跑。
/// 除了開頭從醞釀接手的位置，全部是 age 的函數。
enum PixelDrop {
    static let coinCount = 44
    static let flipStart: Float = 1.42
    /// 主角落在新的一關的時刻。
    static let landing: Float = 2.12
    private static let tile = 13

    /// 台子托著主角，跳完最後一跳之後才降下來；nil 表示沒有爆點。
    static func lift(_ age: Float?) -> Float? {
        guard let age else { return nil }
        return 1 - smooth(1.55, 2.1, age)
    }

    /// 和 shader 的翻牌同一個公式（底排）：這一欄已經露出下一關了嗎。
    static func flipped(_ x: Int, _ width: Int, _ age: Float) -> Bool {
        let inside = x % tile, start = 0.56 * Float(x - inside) / Float(max(1, width))
        let turn = min(1, max(0, (age - flipStart - start) / 0.24))
        return Float(inside) >= Float(tile) * (1 - turn * turn)
    }

    /// 這一枚金幣什麼時候飛回主角手上。
    static func home(_ index: Int) -> Float { 1.42 + 0.42 * Float(index) / Float(coinCount) }
    static func arrived(_ age: Float) -> Int { min(coinCount, max(0, Int((age - 0.24 - home(0)) / 0.42 * Float(coinCount)) + 1)) }

    static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    /// 落地彈兩下的 0...1。
    static func bounce(_ x: Float) -> Float {
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        if x < 0.5 { return 4 * x * x }
        let t = x < 0.8 ? (x - 0.65) / 0.15 : (x - 0.9) / 0.1
        return 1 - (x < 0.8 ? 0.2 : 0.05) * (1 - t * t)
    }

    /// 拋出後會彈跳的高度；h0 是起點，時間從拋出算起。
    static func hop(_ time: Float, from h0: Float, speed v: Float, gravity g: Float) -> Float {
        let land = (v + (v * v + 2 * g * h0).squareRoot()) / g
        if time < land { return h0 + v * time - 0.5 * g * time * time }
        var t = time - land, speed = (v * v + 2 * g * h0).squareRoot() * 0.5, i = 0
        while i < 4 {
            let span = 2 * speed / g
            if t < span { return max(0, speed * t - 0.5 * g * t * t) }
            t -= span
            speed *= 0.5
            i += 1
        }
        return 0
    }
}

extension PixelPainter {
    /// 大王站在右邊三分之一；太窄的視窗也不會壓到主角。
    private var bossX: Int { max(heroX + 48, width - (compact ? 38 : 44)) }
    /// 縮圖比大王矮：頭頂貼著上緣，腳埋在地裡。
    private var bossFloor: Int { compact ? PixelBoss.height : height - 13 }
    /// 主角的手（光束的起點）。
    private var hand: (x: Int, y: Int) { (heroX + 13, floor(heroX) - 9) }

    // MARK: 醞釀

    func bossRising(_ game: PixelGame, _ beat: BeatField) {
        let frame = Int(game.clock * 12)
        sculpt(game.stage, frame: frame, hurt: false)
        let hidden = 1 - PixelDrop.smooth(0, 1, game.bossRise)
        // 一格一格頂上來，每格抖一下。
        let shake = hidden > 0.02 ? frame & 1 : 0
        world.stamp(boss, bossX + shake, bossFloor + Int(hidden * 62), anchorX: PixelBoss.width / 2, anchorY: PixelBoss.height - 1, flag: Ink.glowing)
    }

    func charge(_ game: PixelGame, _ beat: BeatField) {
        // 音樂停了：手上的光先縮回去，主角才坐下。
        let level = min(1, game.bossRise) * max(0, 1 - game.idle / 0.5), at = hand, tick = Int(game.clock * 12)
        guard level > 0 else { return }
        // 光從四面八方被吸進手裡：起步慢、越近越快、越近越小。
        let count = Int((fine ? 34 : 18) * level)
        var i = 0
        while i < count {
            let offset = game.clock * 1.35 + Double(pixelHash(i, 81)), turn = Int(offset.rounded(.down))
            let p = Float(offset - Double(turn)), a = pixelHash(i, turn) * 2 * .pi, far = 34 + 46 * pixelHash(i, turn + 7)
            let d = far * (1 - p * p * p), swirl = a + p * 0.9
            let x = at.x + Int(cos(swirl) * d), y = at.y + Int(sin(swirl) * d * 0.7)
            let size = p < 0.35 ? 1 : 2
            actors.rect(x, y, size, size, i % 3 == 0 ? Ink.white : (i % 3 == 1 ? Ink.gold + 2 : Ink.cloth + 2))
            if p > 0.55 { actors.put(x + Int(cos(swirl) * 3), y + Int(sin(swirl) * 2), Ink.gold + 1) }
            i += 1
        }
        let r = 1 + level * 3.6 + (tick & 1 == 0 ? 0 : 0.8) + beat.snap * 2, swell = min(1, level * 3.5)
        actors.disc(at.x + 2, at.y, (r + 1.6) * swell, Ink.cloth + 1)
        actors.disc(at.x + 2, at.y, (r + 0.6) * swell, Ink.gold + 2)
        actors.disc(at.x + 2, at.y, (r - 0.6) * swell, Ink.white)
        light(at.x + 3, at.y, 20 + 26 * level, 2.6 * level)
        light(bossX - 6, bossFloor - 30, 30, 1.1 * level)
        if height > 60 { nameplate(game.stage, level: beat.tension, slide: level) }
    }

    /// 能量條與名字：張力走到哪，血就補到哪。
    private func nameplate(_ stage: PixelStage, level: Float, slide: Float) {
        let w = 58, x = 16, y = 7 - Int((1 - min(1, slide * 1.6)) * 20)
        guard y > -16 else { return }
        for (i, glyph) in [PixelArt.kings[stage.rawValue], PixelArt.great, PixelArt.king].enumerated() {
            stamp.clear(); stamp.draw(glyph, 1, 1); stamp.outline()
            actors.stamp(stamp, x + i * 11, y, anchorX: 0, anchorY: 0)
        }
        actors.rect(x + 1, y + 11, w - 2, 5, Ink.line); actors.rect(x, y + 12, w, 3, Ink.line)
        let filled = Int(Float(w - 4) * min(1, max(0, level)))
        var i = 0
        while i < w - 4 {
            let on = i < filled
            actors.put(x + 2 + i, y + 12, on ? Ink.gold + 2 : Ink.ground + 1)
            actors.put(x + 2 + i, y + 13, on ? Ink.gold + 1 : Ink.ground)
            actors.put(x + 2 + i, y + 14, on ? Ink.cloth + 1 : Ink.ground)
            i += 1
        }
    }

    // MARK: 崩解

    func bossInDrop(_ game: PixelGame, _ t: Float) {
        guard t < 1.75 else { return }
        sculpt(game.previous, frame: 0, hurt: true)
        // 醞釀還沒滿就爆點：剩下的一小段在 0.1 秒內補完。
        let rise = game.riseAtDrop + (1 - game.riseAtDrop) * min(1, t / 0.1)
        let left = bossX - PixelBoss.width / 2, top = bossFloor - PixelBoss.height + 1 + Int((1 - PixelDrop.smooth(0, 1, rise)) * 62)
        let push = Int(5 * PixelDrop.smooth(0, 0.12, t)), shake = t < 0.6 ? (Int(t * 24) & 1) * 2 - 1 : 0
        // 只有大王自己閃：先白、再金，各一次。
        let flash: UInt8 = t < 0.09 ? Ink.white : (t > 0.2 && t < 0.28 ? Ink.gold + 2 : 0)
        let columns = PixelBoss.width / 4, rows = PixelBoss.height / 4 + 1
        var row = 0
        while row < rows {
            var column = 0
            while column < columns {
                let dx = Float(column * 4 + 2 - PixelBoss.coreX), dy = Float(row * 4 + 2 - PixelBoss.coreY)
                let far = (dx * dx + dy * dy).squareRoot(), n = row * columns + column, h = pixelHash(n, 91)
                let leave = 0.13 + far / 62 * 0.46 + h * 0.10, u = t - leave
                if u <= 0 {
                    chunk(column, row, left + push + shake, top, 4, flash)
                } else if u < 0.95 {
                    // 由核心往外崩：先被光束推向右上，再掉下來、在地上彈一下。
                    let vx = dx / max(8, far) * 42 + 26 + 40 * h, vy = 58 + 78 * pixelHash(n, 92) - dy * 0.6
                    let x = Float(left + push + column * 4) + vx * u, startUp = Float(bossFloor - top - row * 4)
                    let y = bossFloor - Int(PixelDrop.hop(u, from: max(0, startUp), speed: vy, gravity: 260))
                    let size = u < 0.45 ? 4 : (u < 0.7 ? 3 : (u < 0.85 ? 2 : 1))
                    piece(column, row, Int(x), y, size, recolor: u < 0.06 ? Ink.white : 0)
                }
                column += 1
            }
            row += 1
        }
    }

    private func chunk(_ column: Int, _ row: Int, _ left: Int, _ top: Int, _ size: Int, _ flash: UInt8) {
        var y = 0
        while y < 4 {
            var x = 0
            while x < 4 {
                let ink = boss.get(column * 4 + x, row * 4 + y)
                if ink != 0 { world.put(left + column * 4 + x, top + row * 4 + y, (flash == 0 || ink == Ink.line ? ink : flash) | Ink.glowing) }
                x += 1
            }
            y += 1
        }
    }

    /// 飛在空中的一塊：取原圖的左上角，保留它自己的花紋。
    private func piece(_ column: Int, _ row: Int, _ px: Int, _ py: Int, _ size: Int, recolor: UInt8) {
        var y = 0
        while y < size {
            var x = 0
            while x < size {
                let ink = boss.get(column * 4 + x, row * 4 + y)
                if ink != 0 { actors.put(px + x, py + y, recolor == 0 ? ink : recolor) }
                x += 1
            }
            y += 1
        }
    }

    // MARK: 光束之後

    func film(_ game: PixelGame, _ t: Float) {
        let core = (x: bossX - PixelBoss.width / 2 + PixelBoss.coreX + 5, y: bossFloor - PixelBoss.height + PixelBoss.coreY)
        blasts(core.x, core.y, t)
        coins(core.x, core.y, t, game)
        confetti(t)
        banner(t)
        if height > 60 {
            // 血條跟著光束見底，再滑出畫面。
            if t < 0.75, game.riseAtDrop > 0.2 { nameplate(game.previous, level: 1 - PixelDrop.smooth(0, 0.42, t), slide: 1 - PixelDrop.smooth(0.5, 0.75, t)) }
        }
        lead(game, t)
        if t < 0.62 { ray(t) }
        light(core.x, core.y, 64, 1.7 * (1 - PixelDrop.smooth(0.55, 1.0, t)))
    }

    private func lead(_ game: PixelGame, _ t: Float) {
        let ground = floor(heroX), tick = Int(t * 12)
        if t < 0.58 {
            // 後座力把他往後推，鞋底磨出煙。
            let slide = Int(4 * PixelDrop.smooth(0, 0.3, t))
            stand(PixelHeroPose(kind: .fire, frame: Int(t * 24)), heroX - slide, ground)
            var i = 0
            while i < 5 {
                let p = (t * 3 + Float(i) * 0.2).truncatingRemainder(dividingBy: 1)
                actors.rect(heroX - 9 - slide - Int(p * 16), ground - 2 - Int(p * 7 * pixelHash(i, 4)), p < 0.5 ? 3 : 2, p < 0.5 ? 3 : 2, i & 1 == 0 ? Ink.white : Ink.grey)
                i += 1
            }
        } else if t < 0.8 {
            stand(PixelHeroPose(kind: .land, frame: tick), heroX - 4 + Int((t - 0.58) / 0.22 * 4), ground)
        } else if t < 1.5 {
            let hop = abs(sin((t - 0.8) / 0.35 * .pi)) * 6
            stand(PixelHeroPose(kind: .cheer, frame: tick, lift: hop * 0.6), heroX, ground - Int(hop))
        } else if t < PixelDrop.landing {
            // 世界翻面時高高跳起，落在新的一關。
            let p = (t - 1.5) / (PixelDrop.landing - 1.5), up = min(4 * 24 * p * (1 - p), Float(max(0, ground - 20)))
            stand(PixelHeroPose(kind: p < 0.62 ? .cheer : .fall, frame: tick, lift: p < 0.5 ? 3 : -5), heroX, ground - Int(up))
        } else if t < 2.2, game.camp == 0 {
            stand(PixelHeroPose(kind: .land, frame: tick), heroX, ground)
        } else {
            // 落地之後就是平常的主角：繼續跑，沒有音樂了就坐下。
            star(game)
        }
        if t > PixelDrop.landing { landing(ground, t - PixelDrop.landing) }
    }

    private func landing(_ ground: Int, _ age: Float) {
        var i = 0
        while i < 10, age < 0.26 {
            let side = i & 1 == 0 ? -1 : 1, p = age / 0.26
            actors.rect(heroX + side * (3 + Int(p * 22 * (0.4 + pixelHash(i, 6)))), ground - 2 - Int(p * 4), p < 0.5 ? 3 : 2, 2, i % 3 == 0 ? Ink.white : Ink.grey)
            i += 1
        }
    }

    /// 橫貫視窗的光束：九排厚，外緣是往右奔流的鋸齒，最後收成一條線。
    private func ray(_ t: Float) {
        let y = hand.y, x0 = hand.x - Int(4 * PixelDrop.smooth(0, 0.3, t))
        let swell = t < 0.05 ? 6.2 : 4.4 + 0.6 * sin(t * 60)
        let half = swell * (1 - PixelDrop.smooth(0.42, 0.62, t))
        beam = SIMD4(Float(y) + 0.5, 34, 2.6 * (1 - PixelDrop.smooth(0.4, 0.62, t)), Float(x0))
        let flow = Int(t * 420), reach = Int(half) + 3
        var x = x0
        while x < width {
            // 出口處由細變粗。
            let open = min(1, Float(x - x0 + 3) / 12), h = half * open
            var dy = -reach
            while dy <= reach {
                let d = abs(Float(dy)), ragged = pixelHash((x - flow) >> 2, dy) * 2.2
                if d <= h * 0.42 { actors.put(x, y + dy, Ink.white) }
                else if d <= h * 0.68 { actors.put(x, y + dy, Ink.gold + 2) }
                else if d <= h * 0.9 { actors.put(x, y + dy, Ink.gold + 1) }
                else if d <= h + ragged, h > 0.5 { actors.put(x, y + dy, Ink.cloth + 1) }
                dy += 1
            }
            if h > 1.5, pixelHash((x - flow) >> 3, 17) > 0.86 { actors.rect(x, y - Int(h * 0.55) + Int(pixelHash((x - flow) >> 3, 18) * h), 1, 1, Ink.gold + 1) }
            x += 1
        }
        let r = half * 1.25 + 1.2
        actors.disc(x0 + 2, y, r, Ink.cloth + 1); actors.disc(x0 + 2, y, r - 1.2, Ink.gold + 2); actors.disc(x0 + 2, y, r - 2.6, Ink.white)
        // 沿著光束飛散的星屑。
        var i = 0
        while i < 14 {
            let p = (t * 2.4 + pixelHash(i, 51)).truncatingRemainder(dividingBy: 1), side: Float = i & 1 == 0 ? -1 : 1
            actors.rect(x0 + Int((pixelHash(i, 52) * 0.6 + p * 0.5) * Float(width - x0)), y + Int(side * (half + 2 + p * 13)), p < 0.5 ? 2 : 1, p < 0.5 ? 2 : 1, i % 3 == 0 ? Ink.white : Ink.gold + 2)
            i += 1
        }
    }

    /// 連環小爆炸，最後在核心一個大的。
    private func blasts(_ x: Int, _ y: Int, _ t: Float) {
        for (at, dx, dy, size) in [(Float(0), 0, 0, Float(13)), (0.14, 16, -14, 9), (0.24, -10, 12, 8), (0.34, 22, 10, 10), (0.44, 2, -20, 9), (0.56, 6, 0, 24)] {
            let age = t - at
            if age >= 0, age < 0.42 { blast(x + dx, y + dy, age / 0.42, size) }
        }
    }

    private func blast(_ x: Int, _ y: Int, _ p: Float, _ size: Float) {
        let grown = size * (1 - pow(1 - p, 3))
        if p < 0.22 {
            actors.disc(x, y, max(3, grown + size * 0.35), Ink.gold + 2)
            actors.disc(x, y, max(2, grown), Ink.white)
            return
        }
        // 白心打開成一圈火，邊緣是十六瓣鋸齒，越往外、越晚越暗。
        let q = (p - 0.22) / 0.78, outer = grown * 1.12, n = Int(outer) + 4
        var dy = -n
        while dy <= n {
            var dx = -n
            while dx <= n {
                let d = Float(dx * dx + dy * dy).squareRoot(), petal = Int((atan2(Float(dy), Float(dx)) + .pi) * 16 / (2 * .pi)) & 15
                let edge = outer - 3.5 * pixelHash(petal, Int(size)) * (0.4 + q), hole = outer * (0.25 + 0.9 * q) - 4 * pixelHash(petal, 7)
                if d <= edge, d > hole {
                    let heat = (edge - d) / max(1, edge - hole) + 0.45 - q * 1.1 + pixelDither(dx, dy) * 0.2
                    actors.put(x + dx, y + dy - Int(q * 4), heat > 0.85 ? Ink.white : (heat > 0.45 ? Ink.gold + 2 : (heat > 0.05 ? Ink.gold + 1 : (heat > -0.3 ? Ink.cloth + 1 : Ink.cloth))))
                }
                dx += 1
            }
            dy += 1
        }
        if size > 20 { ring(x, y, size * (0.8 + 2.6 * p), Ink.white, squash: 0.8); ring(x, y, size * (0.75 + 2.6 * p), Ink.gold + 2, squash: 0.8) }
    }

    private func coins(_ x: Int, _ y: Int, _ t: Float, _ game: PixelGame) {
        let count = fine ? PixelDrop.coinCount : PixelDrop.coinCount / 2, g: Float = 250
        var i = 0
        while i < count {
            let start = 0.5 + 0.34 * Float(i) / Float(count), u = t - start, home = PixelDrop.home(i * PixelDrop.coinCount / count)
            if u > 0, t < home + 0.24 {
                let vx = (pixelHash(i, 61) - 0.68) * 150, up = 78 + 82 * pixelHash(i, 62)
                // 落地後越滾越慢。
                let run = min(u, 0.75) + max(0, u - 0.75) * 0.3
                var px = Float(x) + (pixelHash(i, 64) - 0.5) * 22 + vx * run
                px = px < 8 ? 16 - px : (px > Float(width - 8) ? Float(2 * width - 16) - px : px)
                let ground = floor(Int(px))
                var py = Float(ground) - PixelDrop.hop(u, from: Float(max(0, ground - y)), speed: up, gravity: g)
                if t > home {
                    let q = (t - home) / 0.24, e = q * q
                    px += (Float(heroX) - px) * e
                    py += (Float(floor(heroX) - 14) - py) * e
                }
                let frame = Int(t * 15 + pixelHash(i, 63) * 4) & 3
                if u < 0.09 { actors.rect(Int(px), Int(py) - 3, 3, 3, i & 1 == 0 ? Ink.gold + 2 : Ink.white) } else { put(PixelArt.coin[frame], Int(px), Int(py) + 1, on: actors) }
            }
            i += 1
        }
    }

    private func confetti(_ t: Float) {
        guard t > 0.7, t < 2.2 else { return }
        let count = fine ? 34 : 14, inks = [Ink.cloth + 2, Ink.gold + 2, Ink.white, Ink.cover + 2, Ink.foe + 2]
        var i = 0
        while i < count {
            let u = t - 0.7 - pixelHash(i, 41) * 0.5
            if u > 0, u < 1.1 {
                let x = Int(pixelHash(i, 42) * Float(width) + 4 * sin(u * 6 + Float(i))), y = Int(-4 + u * (46 + 30 * pixelHash(i, 43)))
                let flat = (Int(u * 12) + i) & 1 == 0
                if y < floor(x) { actors.rect(x, y, flat ? 3 : 1, flat ? 1 : 2, inks[i % inks.count]) }
            }
            i += 1
        }
    }

    /// 過關！：一個字一個字掉下來彈兩下，最後一個個往上跳出畫面。
    private func banner(_ t: Float) {
        guard t > 0.6, t < 2.05 else { return }
        let total = 60, rest: Float = compact ? 30 : 36
        var x = min(width - total - 12, max(12, Int(Float(width) * 0.6) - total / 2)), i = 0
        while i < PixelArt.clearBanner.count {
            let glyph = PixelArt.clearBanner[i], enter = (t - 0.62 - 0.11 * Float(i)) / 0.42, leave = max(0, (t - 1.72 - 0.06 * Float(i)) / 0.22)
            if enter > 0, leave < 1 {
                let y = -26 + Int(rest * PixelDrop.bounce(enter)) + Int(3 * sin(min(1, leave) * .pi)) - Int(leave * leave * 42)
                letter(glyph, x, y, glint: (t - 1.12 - Float(i) * 0.09) / 0.22)
            }
            x += glyph.width + 2
            i += 1
        }
    }

    private func letter(_ glyph: PixelSprite, _ x: Int, _ y: Int, glint: Float) {
        // 先描一層厚邊與往下兩格的立體側面，再上三段金色。
        var pass = 0
        while pass < 3 {
            var row = 0
            while row < glyph.height {
                var column = 0
                while column < glyph.width {
                    if glyph.pixels[row * glyph.width + column] != 0 {
                        switch pass {
                        case 0: actors.rect(x + column - 1, y + row - 1, 3, 5, Ink.line)
                        case 1: actors.rect(x + column, y + row + 1, 1, 2, Ink.cloth)
                        default:
                            let shine = abs(Float(column - row) + 22 - glint * 66) < 4 && glint > 0 && glint < 1
                            actors.put(x + column, y + row, shine || row < 2 ? Ink.white : (row < glyph.height * 5 / 9 ? Ink.gold + 2 : Ink.gold + 1))
                        }
                    }
                    column += 1
                }
                row += 1
            }
            pass += 1
        }
    }
}
