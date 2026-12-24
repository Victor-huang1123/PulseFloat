import Foundation

/// 每一關的四層背景：天體（不捲動）、雲、遠景、中景。每一關第一次出現前畫一次，之後由 shader 捲動。
/// 所有形狀在 `span` 格後接得起來。
enum PixelBackdrop {
    static let span = 320, height = 96, layers = 4
    /// 由畫布底部往上數的座標比較好想：地形在 14...38。
    private static func up(_ y: Int) -> Int { height - 1 - y }

    static func paint(_ stage: PixelStage, layer: Int, on canvas: PixelCanvas) {
        canvas.clear()
        switch (stage, layer) {
        case (.meadow, 0): sun(canvas, x: 226, y: 60, radius: 7, low: false)
        case (.meadow, 1): clouds(canvas, count: 7, low: 44, high: 68, seed: 3, body: Ink.white, shade: Ink.sky + 4, under: Ink.sky + 3)
        case (.meadow, 2): hills(canvas, base: 34, swing: 9, seed: 1); hills(canvas, base: 25, swing: 6, seed: 5, dark: true)
        case (.meadow, _): grove(canvas); windmill(canvas, x: 150)
        case (.desert, 0): sun(canvas, x: 196, y: 40, radius: 17, low: true)
        case (.desert, 1): streaks(canvas)
        case (.desert, 2): mesas(canvas)
        case (.desert, _): ruins(canvas)
        case (.snow, 0): stars(canvas, count: 14, seed: 9)
        case (.snow, 1): clouds(canvas, count: 5, low: 52, high: 70, seed: 11, body: Ink.sky + 4, shade: Ink.sky + 3, under: Ink.sky + 2)
        case (.snow, 2): peaks(canvas)
        case (.snow, _): pines(canvas)
        case (.castle, 0): stars(canvas, count: 70, seed: 4); moon(canvas, x: 214, y: 58)
        case (.castle, 1): clouds(canvas, count: 5, low: 40, high: 62, seed: 21, body: Ink.sky + 3, shade: Ink.sky + 2, under: Ink.sky + 1)
        case (.castle, 2): castle(canvas)
        case (.castle, _): rampart(canvas)
        }
    }

    /// 同一個東西畫兩次，跨過接縫的部分才會完整。
    private static func wrapped(_ x: Int, _ draw: (Int) -> Void) { draw(x); draw(x - span); draw(x + span) }

    /// 週期性的起伏 -1...1。
    private static func swell(_ x: Int, _ seed: Int) -> Float {
        let a = Float(x) / Float(span) * 2 * .pi, s = Float(seed)
        return 0.5 * sin(a * 3 + s) + 0.3 * sin(a * 7 + s * 2.3) + 0.2 * sin(a * 13 + s * 4.1)
    }

    // MARK: 天體

    private static func sun(_ c: PixelCanvas, x: Int, y: Int, radius: Int, low: Bool) {
        c.disc(x, up(y), Float(radius), Ink.gold + 2)
        guard low else { return }
        // 夕陽的下半部被熱氣切成一條條。
        var row = 0
        while row < radius * 2 {
            let from = row - radius
            if from > 1, (from - 2) % 5 < 1 + from / 7 { c.rect(x - radius - 1, up(y) + from, radius * 2 + 3, 1, Ink.clear) }
            var column = -radius - 1
            while column <= radius + 1 {
                if from > -2, c.get(x + column, up(y) + from) != 0, pixelDither(x + column, from) < Float(from + 4) / Float(radius) {
                    c.put(x + column, up(y) + from, Ink.gold + 1)
                }
                column += 1
            }
            row += 1
        }
    }

    private static func moon(_ c: PixelCanvas, x: Int, y: Int) {
        let r = 11
        c.disc(x, up(y), Float(r), Ink.white)
        var dy = -r
        while dy <= r {
            var dx = -r
            while dx <= r {
                // 右下的陰影：一道抖動的交界，不是整塊灰。
                if c.get(x + dx, up(y) + dy) != 0, Float(dx + dy) / Float(r) + pixelDither(dx, dy) * 0.5 > 0.95 { c.put(x + dx, up(y) + dy, Ink.grey) }
                dx += 1
            }
            dy += 1
        }
        for (px, py, s) in [(-4, -3, 2), (3, -5, 1), (1, 3, 2), (-5, 4, 1), (5, 1, 1)] {
            c.rect(x + px, up(y) + py, s + 1, s, Ink.grey)
        }
    }

    private static func stars(_ c: PixelCanvas, count: Int, seed: Int) {
        for i in 0..<count {
            let x = Int(pixelHash(i, seed) * Float(span)), y = 34 + Int(pixelHash(i, seed + 1) * 46)
            c.put(x, up(y), i % 5 == 0 ? Ink.white : Ink.grey)
            if i % 13 == 0 {
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] { c.put(x + dx, up(y) + dy, Ink.sky + 4) }
            }
        }
    }

    // MARK: 雲

    private static func clouds(_ c: PixelCanvas, count: Int, low: Int, high: Int, seed: Int, body: UInt8, shade: UInt8, under: UInt8) {
        for i in 0..<count {
            let cx = i * span / count + Int(pixelHash(i, seed) * 26)
            let base = low + Int(pixelHash(i, seed + 1) * Float(high - low)), size = 0.7 + pixelHash(i, seed + 2) * 0.7
            let puffs = 4 + Int(pixelHash(i, seed + 3) * 3)
            func each(_ draw: (Int, Int, Float) -> Void) {
                for k in 0..<puffs {
                    let t = Float(k) / Float(puffs - 1) * 2 - 1
                    let r = (1 - t * t * 0.62) * (4.2 + pixelHash(i * 9 + k, seed) * 2.6) * size
                    draw(cx + Int(t * 13 * size), base + Int(r * 0.55), r)
                }
            }
            // 底部切平；亮面只留在左上，陰影讓每一朵圓球分得開。
            each { x, y, r in wrapped(x) { flat($0, y, r, base, shade) } }
            each { x, y, r in wrapped(x) { flat($0 - 1, y + 1, r - 1.4, base + 2, body) } }
            wrapped(cx) { x in
                for dx in -Int(12 * size)...Int(12 * size) where pixelHash(dx + 90, i) > 0.35 && c.get(x + dx, up(base)) != 0 { c.put(x + dx, up(base), under) }
            }
        }
        func flat(_ x: Int, _ y: Int, _ r: Float, _ floor: Int, _ ink: UInt8) {
            let n = Int(r.rounded(.up))
            guard n > 0 else { return }
            for dy in -n...n where y + dy >= floor {
                for dx in -n...n where Float(dx * dx + dy * dy) <= r * r + r * 0.6 { c.put(x + dx, up(y + dy), ink) }
            }
        }
    }

    private static func streaks(_ c: PixelCanvas) {
        for i in 0..<15 {
            let x = Int(pixelHash(i, 31) * Float(span)), y = 42 + Int(pixelHash(i, 32) * 30), length = 16 + Int(pixelHash(i, 33) * 34)
            wrapped(x) { at in
                c.rect(at, up(y), length, 1, Ink.sky + (y > 58 ? 2 : 4))
                c.rect(at + length / 5, up(y + 1), length / 2, 1, Ink.sky + (y > 58 ? 3 : 4))
            }
        }
    }

    // MARK: 遠景

    private static func hills(_ c: PixelCanvas, base: Int, swing: Float, seed: Int, dark: Bool = false) {
        for x in 0..<span {
            let h = base + Int(swing * swell(x, seed)), slope = swell(x + 3, seed) - swell(x - 3, seed)
            for y in 0...max(0, h) {
                let lit = !dark && slope > -0.02 && Float(h - y) < 5 + slope * 60 + pixelDither(x, y) * 3
                c.put(x, up(y), lit ? Ink.far + 1 : (dark && h - y > 1 ? Ink.mid + 2 : Ink.far))
            }
        }
    }

    private static func mesas(_ c: PixelCanvas) {
        for x in 0..<span { for y in 0...(24 + Int(3 * swell(x, 8))) { c.put(x, up(y), Ink.far) } }
        for (x, w, h) in [(18, 46, 44), (92, 30, 36), (150, 22, 50), (176, 40, 38), (248, 52, 47)] {
            for y in 0..<h {
                // 岩壁分兩層台階，越往下越寬。
                let step = y < h - 14 ? 5 + (h - 14 - y) / 3 : (y < h - 6 ? 1 : 0)
                let left = x - step + Int(pixelHash(y / 2, x) * 2), right = x + w + step - Int(pixelHash(y / 2, x + 1) * 2)
                for px in left..<right {
                    let across = Float(px - left) / Float(max(1, right - left))
                    let strata = (h - y) % 7 == 3 || y == h - 1
                    let lit = across < 0.34 + pixelDither(px, y) * 0.16
                    wrapped(px) { c.put($0, up(y), strata ? (lit ? Ink.sky + 3 : Ink.far + 1) : (lit ? Ink.far + 1 : Ink.far)) }
                }
            }
        }
    }

    private static func peaks(_ c: PixelCanvas) {
        // 由後往前三座一組的尖峰；雪線以下是岩石，稜線左邊受光。
        for (x, h, w) in [(20, 52, 44), (118, 47, 40), (206, 58, 50), (290, 48, 40), (66, 40, 34), (162, 38, 34), (250, 41, 34)] {
            for dx in -w...w {
                let jag = Int(3 * swell(x * 5 + dx * 9, h))
                let top = h - abs(dx) * h / w + (abs(dx) > 1 ? jag : 0)
                guard top > 0 else { continue }
                for y in 0...top {
                    let ridge = Int(2.4 * sin(Float(h - y) * 0.7) + Float(h - y) * 0.16)
                    let lit = dx < ridge
                    let snowline = h - 17 + Int(pixelHash((dx + 90) / 2, x) * 9)
                    let ink: UInt8 = y > snowline ? (lit ? Ink.white : Ink.far + 1) : (lit ? Ink.far + 1 : Ink.far)
                    wrapped(x + dx) { c.put($0, up(y), ink) }
                }
            }
        }
    }

    private static func castle(_ c: PixelCanvas) {
        for x in 0..<span { for y in 0...(23 + Int(5 * swell(x, 2))) { c.put(x, up(y), Ink.far) } }
        func tower(_ x: Int, _ w: Int, _ h: Int, roof: Bool) {
            wrapped(x) { x in
                for px in 0..<w { for y in 0..<h { c.put(x + px, up(y), px < 2 ? Ink.far + 1 : Ink.far) } }
                for px in stride(from: -1, to: w + 1, by: 3) { c.rect(x + px, up(h + 1), 2, 2, Ink.far) }
                c.rect(x - 1, up(h - 1), w + 2, 2, Ink.far + 1)
                if roof {
                    for y in 0...(w + 3) { let half = (w + 3 - y) / 2; c.rect(x + w / 2 - half, up(h + 2 + y), half * 2 + 1, 1, Ink.far) }
                    c.rect(x + w / 2, up(h + w + 10), 1, 6, Ink.far + 1)
                    c.rect(x + w / 2 + 1, up(h + w + 10), 4, 2, Ink.cloth)
                }
                for k in 0..<(h / 11) where pixelHash(k, x + w) > 0.35 { c.rect(x + w / 2 - 1 + k % 2 * 2 - 1, up(h - 5 - k * 9), 2, 3, Ink.gold + 1) }
            }
        }
        tower(196, 60, 34, roof: false)
        tower(204, 9, 48, roof: true); tower(238, 11, 53, roof: true); tower(220, 13, 42, roof: false)
        tower(262, 8, 38, roof: true); tower(40, 10, 40, roof: true); tower(56, 24, 30, roof: false); tower(84, 8, 44, roof: true)
    }

    // MARK: 中景

    private static func grove(_ c: PixelCanvas) {
        func bank(_ x: Int) -> Int { 19 + Int(4 * swell(x, 12)) }
        for x in 0..<span { for y in 0...bank(x) { c.put(x, up(y), y == bank(x) ? Ink.mid + 1 : Ink.mid) } }
        for i in 0..<17 {
            let x = i * span / 17 + Int(pixelHash(i, 40) * 12)
            guard abs(x - 154) > 17 else { continue }
            let r = 4.5 + pixelHash(i, 41) * 4.5, ground = bank(x % span), y = ground + Int(r) + (r > 6 ? 5 : 1)
            wrapped(x) { x in
                if r > 6 { c.rect(x - 1, up(y), 3, y - ground + 2, Ink.ground); c.rect(x - 1, up(y), 1, y - ground, Ink.ground + 1) }
                // 樹冠是三團葉子，亮面偏左上、邊緣用葉片碎開。
                for (dx, dy, s) in [(0, 0, Float(1)), (-Int(r * 0.6), -2, 0.62), (Int(r * 0.65), -2, 0.58)] {
                    foliage(c, x + dx, up(y + dy), r * s)
                }
            }
        }
    }

    private static func foliage(_ c: PixelCanvas, _ cx: Int, _ cy: Int, _ r: Float) {
        let n = Int(r) + 1
        for dy in -n...n { for dx in -n...n {
            let d = Float(dx * dx + dy * dy).squareRoot(), ragged = pixelHash(dx + 30, dy + cy) * 1.3
            guard d <= r + 0.4 - (d > r - 1 ? ragged : 0) else { continue }
            let light = (-Float(dx) * 0.6 - Float(dy)) / r + (pixelHash((dx + 40) / 2, (dy + 40) / 2) - 0.5) * 0.7
            c.put(cx + dx, cy + dy, light > 0.55 ? Ink.mid + 2 : (light > -0.35 ? Ink.mid + 1 : Ink.mid))
        } }
    }

    private static func windmill(_ c: PixelCanvas, x: Int) {
        for y in 0..<20 {
            let half = 6 - y / 7
            c.rect(x - half, up(20 + y), half * 2 + 1, 1, Ink.grey)
            c.rect(x - half, up(20 + y), half, 1, Ink.white)
        }
        for y in 0..<6 { c.rect(x - 5 + y, up(40 + y), 11 - y * 2, 1, y == 0 ? Ink.cloth : Ink.cloth + 1) }
        c.rect(x - 1, up(24), 3, 5, Ink.ground); c.rect(x, up(33), 2, 2, Ink.ground + 1)
        // 四片帆布葉片，斜斜地停著。
        for (ax, ay) in [(1, 1), (-1, 1), (1, -1), (-1, -1)] {
            for k in 1..<12 {
                c.put(x + ax * k, up(39 + ay * k), Ink.ground)
                if k > 3 { c.put(x + ax * k + ay, up(39 + ay * k), Ink.white); c.put(x + ax * k + ay * 2, up(39 + ay * k), k % 3 == 0 ? Ink.grey : Ink.white) }
            }
        }
        c.rect(x - 1, up(40), 2, 2, Ink.gold)
    }

    private static func ruins(_ c: PixelCanvas) {
        func dune(_ x: Int) -> Int { 21 + Int(6 * swell(x, 15)) }
        for x in 0..<span {
            let h = dune(x), lit = swell(x + 2, 15) > swell(x - 2, 15)
            for y in 0...h { c.put(x, up(y), h - y < (lit ? 3 : 1) && (h == y || pixelDither(x, y) < 0.6) ? Ink.mid + 2 : (lit ? Ink.mid + 1 : Ink.mid)) }
        }
        for (x, arms, h) in [(24, 2, 17), (92, 1, 12), (206, 2, 20), (300, 1, 13)] {
            let base = dune(x) - 1
            wrapped(x) { x in
                func stem(_ x: Int, _ y: Int, _ h: Int) {
                    c.rect(x, up(y + h - 1), 4, h, Ink.mid); c.rect(x, up(y + h - 2), 1, h - 1, Ink.mid + 2); c.rect(x + 1, up(y + h), 2, 1, Ink.mid + 1)
                }
                stem(x, base, h)
                c.rect(x - 5, up(base + 7), 6, 3, Ink.mid); stem(x - 6, base + 7, 5)
                if arms > 1 { c.rect(x + 4, up(base + 10), 5, 3, Ink.mid); stem(x + 7, base + 10, 5) }
            }
        }
        // 沉在沙裡的石像：只露出一張打瞌睡的臉。
        let x = 148, base = dune(148) - 3
        c.rect(x - 8, up(base + 19), 18, 20, Ink.mid + 1); c.rect(x - 8, up(base + 19), 2, 20, Ink.mid + 2)
        c.rect(x - 10, up(base + 23), 22, 4, Ink.mid + 1); c.rect(x - 10, up(base + 23), 22, 1, Ink.mid + 2)
        c.rect(x - 5, up(base + 14), 5, 1, Ink.line); c.rect(x + 3, up(base + 14), 5, 1, Ink.line)
        c.rect(x, up(base + 14), 3, 7, Ink.mid + 2); c.rect(x + 3, up(base + 13), 1, 6, Ink.mid); c.rect(x - 2, up(base + 4), 7, 1, Ink.line)
    }

    private static func pines(_ c: PixelCanvas) {
        func bank(_ x: Int) -> Int { 20 + Int(4 * swell(x, 18)) }
        for x in 0..<span { for y in 0...bank(x) { c.put(x, up(y), bank(x) - y < 3 ? Ink.mid + 2 : (pixelDither(x, y) < 0.3 && bank(x) - y < 5 ? Ink.mid + 2 : Ink.far + 1)) } }
        for i in 0..<23 {
            let x = i * span / 23 + Int(pixelHash(i, 50) * 8), h = 14 + Int(pixelHash(i, 51) * 15), base = bank(x % span) - 1
            wrapped(x) { x in
                c.rect(x, up(base + 2), 2, 4, Ink.ground)
                for y in 0..<h {
                    // 三到四層裙擺，每層的上緣積雪。
                    let tier = y % 6, half = max(0, (h - y) * 7 / h * (8 - tier) / 8 + (tier == 0 ? 1 : 0))
                    for dx in -half...half {
                        let snow = tier >= 4 && dx < half / 2 || y > h - 3
                        c.put(x + dx, up(base + 2 + y), snow ? Ink.mid + 2 : (dx < -half / 3 ? Ink.mid + 1 : Ink.mid))
                    }
                }
            }
        }
    }

    private static func rampart(_ c: PixelCanvas) {
        for x in 0..<span {
            let block = x % 40, high = 24 + (block < 26 ? 0 : 0) + ((x / 4) % 2 == 0 ? 3 : 0)
            for y in 0..<high {
                let brick = (y % 4 == 0) || (x + (y / 4 % 2) * 4) % 8 == 0
                c.put(x, up(y), y == high - 1 ? Ink.mid + 2 : (brick ? Ink.mid : Ink.mid + 1))
            }
        }
        for i in 0..<4 {
            let x = i * 80 + 22
            // 柱子、旗幟與火把。
            c.rect(x, up(37), 10, 38, Ink.mid + 1); c.rect(x, up(37), 2, 38, Ink.mid + 2); c.rect(x + 8, up(37), 2, 38, Ink.mid)
            c.rect(x - 1, up(39), 12, 3, Ink.mid + 2); c.rect(x - 1, up(36), 12, 1, Ink.mid)
            c.rect(x + 3, up(34), 5, 9, Ink.cloth); c.rect(x + 3, up(34), 1, 9, Ink.cloth + 1); c.put(x + 5, up(25), Ink.mid + 1); c.put(x + 5, up(30), Ink.gold + 1)
            let t = x + 45
            c.rect(t, up(31), 2, 6, Ink.ground + 1); c.rect(t - 1, up(33), 4, 2, Ink.gold + 1); c.rect(t, up(35), 2, 2, Ink.gold + 2); c.put(t, up(36), Ink.gold + 1)
        }
    }
}
