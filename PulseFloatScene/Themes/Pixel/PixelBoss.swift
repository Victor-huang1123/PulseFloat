import Foundation

/// 四位大王。全部面向左；`beat` 是 12 fps 的影格數，hurt 是被光束打中的表情。
enum PixelBoss {
    static let width = 80, height = 62
    /// 光束打中的位置（胸口的核心）。
    static let coreX = 32, coreY = 34

    static func paint(_ stage: PixelStage, frame: Int, hurt: Bool, on canvas: PixelCanvas) {
        canvas.clear()
        let s = PixelSculptor(canvas: canvas)
        let t = Float(frame) * .pi / 9
        switch stage {
        case .meadow: golem(s, t, hurt)
        case .desert: worm(s, t, hurt)
        case .snow: beast(s, t, hurt)
        case .castle: lantern(s, t, hurt)
        }
    }

    private static let body: PixelSculptor.Tones = [Ink.foe, Ink.foe, Ink.foe + 1, Ink.foe + 2]

    private static func eye(_ c: PixelCanvas, _ x: Int, _ y: Int, hurt: Bool, _ glow: UInt8 = Ink.gold + 2) {
        if hurt {
            // 痛到瞇起來的 > 形。
            c.put(x, y - 1, glow); c.put(x + 1, y, glow); c.put(x + 2, y, glow); c.put(x, y + 1, glow)
        } else {
            c.rect(x - 1, y - 2, 6, 5, Ink.line); c.rect(x, y - 1, 4, 3, glow); c.rect(x, y - 1, 2, 2, Ink.white); c.put(x + 3, y + 1, Ink.gold + 1)
        }
    }

    // MARK: 石大王

    private static func golem(_ s: PixelSculptor, _ t: Float, _ hurt: Bool) {
        let c = s.canvas, breath = Int((sin(t) * 1.4).rounded()), arm = hurt ? -9 : Int((sin(t + 0.8) * 2.5).rounded())
        let moss: PixelSculptor.Tones = [Ink.cover, Ink.cover + 1, Ink.cover + 2]
        // 後面的手臂。
        s.ball(66, Float(27 + breath), 8, 8, body); s.block(62, 34 - arm / 2, 11, 9, body, chip: 2); s.block(59, 43 - arm / 2, 15, 12, body, chip: 3)
        // 腿。
        s.block(23, 49, 13, 12, body, chip: 2); s.block(43, 49, 14, 12, body, chip: 2)
        // 身軀：一整塊巨石，裂縫裡透出光。
        s.block(20, 18 + breath, 42, 33, body, chip: 6)
        for (x, y) in [(24, 25), (25, 26), (25, 27), (26, 28), (52, 24), (51, 25), (51, 26), (50, 27), (50, 28), (54, 40), (53, 41), (53, 42), (52, 43), (23, 44), (24, 45), (25, 45)] {
            c.put(x, y + breath, Ink.line); c.put(x + 1, y + breath, Ink.foe)
        }
        // 核心：刻在胸口的符文。
        s.ball(Float(coreX) + 5, Float(coreY + breath), 7, 7, [Ink.line, Ink.gold, Ink.gold + 1, Ink.gold + 2])
        c.rect(coreX + 4, coreY - 3 + breath, 2, 8, Ink.white); c.rect(coreX + 1, coreY + breath, 8, 1, Ink.white)
        // 頭埋在肩膀之間；頭頂長了苔與一朵小花。
        s.block(19, 7 + breath, 22, 15, body, chip: 3)
        c.rect(20, 13 + breath, 19, 2, Ink.foe); c.rect(20, 15 + breath, 18, 1, Ink.line)
        eye(c, 21, 15 + breath, hurt: hurt); eye(c, 30, 15 + breath, hurt: hurt)
        c.rect(24, 19 + breath, 9, 1, Ink.line)
        if hurt { c.rect(25, 19 + breath, 7, 2, Ink.line) }
        for (x, y, r) in [(24, 7, Float(3)), (29, 6, 4), (35, 7, 3.4)] { s.ball(Float(x), Float(y + breath), r, 2.4, moss) }
        c.rect(30, 0 + breath, 1, 4, Ink.cover); c.rect(29, 0 + breath, 3, 2, Ink.cloth + 2); c.put(30, 1 + breath, Ink.gold + 2)
        // 肩膀的苔與垂下來的藤。
        s.ball(57, Float(20 + breath), 7, 3.4, moss); s.ball(51, Float(18 + breath), 4, 2.6, moss)
        c.rect(54, 23 + breath, 1, 5, Ink.cover + 1); c.rect(59, 23 + breath, 1, 7, Ink.cover); c.put(60, 29 + breath, Ink.cover + 2)
        // 前面的手臂：拳頭比頭還大。
        s.ball(17, Float(25 + breath), 8.5, 8.5, body)
        s.block(9, 32 + arm, 12, 9, body, chip: 2)
        s.block(3, 40 + arm, 19, 15, body, chip: 3)
        for k in 0..<3 { c.rect(4 + k * 5, 46 + arm, 1, 7, Ink.foe); c.put(5 + k * 5, 45 + arm, Ink.foe + 2) }
    }

    // MARK: 沙大王

    private static func worm(_ s: PixelSculptor, _ t: Float, _ hurt: Bool) {
        let c = s.canvas
        // 身體是一條由地面拱起來的弧，每一節晚一點擺動。
        var i = 0
        while i < 13 {
            let u = Float(i) / 12, sway = sin(t - u * 3.2) * (1.6 - u)
            let angle = u * 2.5
            let x = 45 + cos(angle) * 21 + sway + u * 4, y = 60 - sin(angle) * 40 * (1 - 0.12 * u) + sway
            let r = 10.5 + sin(u * .pi) * 2.2
            s.ball(x, y, r, r, body)
            // 背上的骨板。
            if i > 1, i < 12 {
                let bx = Int(x + cos(angle - 0.2) * (r - 1)), by = Int(y - sin(angle + 0.1) * (r - 1))
                s.ball(Float(bx), Float(by), 3.6, 3, [Ink.cover, Ink.cover + 1, Ink.cover + 2])
            }
            i += 1
        }
        // 頭：一圈牙齒的大嘴，正對主角。
        let x = 23 + Int((sin(t + 1) * 2).rounded()) + (hurt ? 5 : 0), y = 31 + Int((sin(t) * 1.6).rounded())
        s.ball(Float(x + 5), Float(y), 16, 16, body)
        let gape: Float = hurt ? 11 : 9.5 + sin(t * 2) * 1.2
        s.ball(Float(x), Float(y + 1), gape + 2, gape + 2.4, [Ink.cloth, Ink.cloth + 1, Ink.cloth + 2])
        s.ball(Float(x - 1), Float(y + 1), gape - 1, gape - 0.6, [Ink.line, Ink.line, Ink.line, Ink.cloth])
        s.ball(Float(x - 1), Float(y + 2), 3.4, 3.4, [Ink.gold, Ink.gold + 1, Ink.gold + 2])
        var k = 0
        while k < 12 {
            let a = Float(k) / 12 * 2 * .pi + 0.2, rx = Float(x) - 0.5 + cos(a) * (gape - 0.4), ry = Float(y) + 1 + sin(a) * (gape - 0.2)
            let tx = Float(x) - 0.5 + cos(a) * (gape - 4), ty = Float(y) + 1 + sin(a) * (gape - 4)
            c.line(Int(rx.rounded()), Int(ry.rounded()), Int(tx.rounded()), Int(ty.rounded()), Ink.white, thick: true)
            k += 1
        }
        eye(c, x + 4, y - 13, hurt: hurt); eye(c, x + 13, y - 9, hurt: hurt)
        // 觸鬚。
        for (dx, dy) in [(9, -16), (17, -12)] {
            c.line(x + dx, y + dy, x + dx + 3, y + dy - 6 + Int(sin(t * 1.5 + Float(dx)) * 2), Ink.line, thick: true)
            c.put(x + dx + 3, y + dy - 6 + Int(sin(t * 1.5 + Float(dx)) * 2), Ink.gold + 2)
        }
    }

    // MARK: 冰大王

    private static func beast(_ s: PixelSculptor, _ t: Float, _ hurt: Bool) {
        let c = s.canvas, breath = sin(t) * 1.2, by = Int(breath.rounded())
        let ice: PixelSculptor.Tones = [Ink.sky + 1, Ink.sky + 3, Ink.white], horn: PixelSculptor.Tones = [Ink.ground + 2, Ink.grey, Ink.white]
        // 背上的冰晶。
        s.shard(70, 6, 58, 32, 11, ice); s.shard(60, 1, 53, 26, 11, ice); s.shard(76, 18, 62, 38, 9, ice)
        // 後臂、腿。
        s.ball(66, 38 + breath, 8, 14, body, bias: -0.12); s.ball(68, 53, 8, 7, body, bias: -0.1)
        s.ball(32, 56, 9, 6, body); s.ball(54, 56, 9, 6, body)
        // 毛茸茸的身軀：一團團的毛疊上去。
        s.ball(44, 36 + breath, 23, 21, body)
        for (x, y, r) in [(28, 48, Float(6)), (38, 51, 6.5), (49, 51, 6.5), (59, 47, 6), (62, 36, 6), (58, 25, 6)] {
            fur(s, x, y + by, r)
        }
        // 冰做的心。
        s.ball(Float(coreX) + 7, Float(coreY + 9 + by), 5.5, 5.5, [Ink.sky, Ink.sky + 2, Ink.sky + 4, Ink.white])
        // 頭：深色的臉、兩支彎角、暴牙。
        let hx = 27 + (hurt ? 4 : 0), hy = 25 + by
        // 角由兩段組成，外彎再往上翹。
        s.shard(hx + 29, hy - 17, hx + 17, hy - 6, 9, horn); s.shard(hx + 31, hy - 25, hx + 28, hy - 14, 5, horn)
        s.shard(hx - 21, hy - 17, hx - 11, hy - 6, 9, horn); s.shard(hx - 22, hy - 25, hx - 20, hy - 14, 5, horn)
        s.ball(Float(hx) + 2, Float(hy), 17, 15, body, bias: 0.05)
        s.ball(Float(hx) - 2, Float(hy + 3), 12.5, 9.5, [Ink.ground, Ink.ground + 1, Ink.ground + 1, Ink.ground + 2])
        c.rect(hx - 12, hy - 4, 10, 2, Ink.foe + 2); c.rect(hx + 1, hy - 4, 9, 2, Ink.foe + 2)
        eye(c, hx - 8, hy, hurt: hurt); eye(c, hx + 2, hy, hurt: hurt)
        c.rect(hx - 10, hy + 6, 16, hurt ? 6 : 4, Ink.line); c.rect(hx - 8, hy + 8, 12, 1, Ink.cloth)
        for (x, h) in [(hx - 9, 4), (hx + 3, 4)] { c.rect(x, hy + 9 - h, 2, h, Ink.white); c.put(x + 1, hy + 9 - h, Ink.grey) }
        for x in stride(from: hx - 6, to: hx + 3, by: 3) { c.put(x, hy + 6, Ink.white) }
        // 前臂垂到地上，冰爪。
        let reach = hurt ? -6 : Int((sin(t + 1) * 2).rounded())
        s.ball(15, Float(43 + by), 7, 9, body); fur(s, 13, 47 + reach, 6.5)
        s.ball(12, Float(53 + reach / 2), 9, 7, body)
        for k in 0..<4 { s.shard(4 + k * 5, 61 + reach / 2, 6 + k * 5, 54 + reach / 2, 4, ice) }
    }

    private static func fur(_ s: PixelSculptor, _ x: Int, _ y: Int, _ r: Float) {
        s.ball(Float(x), Float(y), r, r * 0.8, body)
        // 下緣三撮尖毛蓋掉圓球的墨線，每撮左亮右暗。
        for k in -1...1 {
            let px = x + k * Int(r * 0.62), py = y + Int(r * 0.5) - abs(k)
            for row in 0..<6 {
                let half = (6 - row) / 2
                s.canvas.put(px - half - 2, py + row, Ink.line); s.canvas.put(px + half - 1, py + row, Ink.line)
                for dx in -half..<half { s.canvas.put(px + dx - 1, py + row, dx < 0 ? Ink.foe + 1 : Ink.foe) }
            }
            s.canvas.put(px - 1, py + 6, Ink.line)
        }
    }

    // MARK: 火大王

    private static func lantern(_ s: PixelSculptor, _ t: Float, _ hurt: Bool) {
        let c = s.canvas, sway = Int((sin(t) * 2).rounded()), hover = Int((sin(t * 0.5) * 2).rounded())
        let cx = 40 + sway, cy = 34 + hover
        // 兩團鬼火繞著飄。
        for k in 0..<2 {
            let a = t * 0.5 + Float(k) * .pi, fx = 40 + cos(a) * 34, fy = Float(cy) - 6 + sin(a * 2) * 9
            s.ball(fx, fy, 4.4, 5, [Ink.cloth, Ink.cloth + 1, Ink.cloth + 2]); s.ball(fx, fy + 1, 2, 2.4, [Ink.gold + 2])
            c.rect(Int(fx) - 1, Int(fy) - 8, 2, 3, Ink.cloth + 1); c.put(Int(fx) + 1, Int(fy) - 9, Ink.cloth + 2)
        }
        // 提把與上蓋。
        c.rect(cx - 6, cy - 27, 12, 1, Ink.line); c.rect(cx - 7, cy - 26, 1, 5, Ink.line); c.rect(cx + 6, cy - 26, 1, 5, Ink.line)
        // 紙做的燈身：中間透出火光，竹骨一圈一圈。
        let w: Float = 26, h: Float = 20
        s.ball(Float(cx), Float(cy), w, h, [Ink.foe, Ink.foe + 1, Ink.foe + 1, Ink.foe + 2])
        var y = -Int(h)
        while y <= Int(h) {
            let half = w * (1 - Float(y * y) / (h * h)).squareRoot()
            var x = -Int(half) + 1
            while x < Int(half) {
                let d = (Float(x * x) / (w * w * 0.40) + Float((y - 3) * (y - 3)) / (h * h * 0.5)).squareRoot()
                let glow = 1 - d + (pixelDither(x, y) - 0.5) * 0.25
                if glow > 0.55 { c.put(cx + x, cy + y, Ink.gold + 2) } else if glow > 0.16 { c.put(cx + x, cy + y, Ink.gold + 1) }
                if (y + 60) % 6 == 0 {
                    let ink = c.get(cx + x, cy + y)
                    c.put(cx + x, cy + y, ink == Ink.gold + 2 ? Ink.gold + 1 : (ink == Ink.gold + 1 ? Ink.foe + 2 : Ink.foe))
                }
                x += 1
            }
            y += 1
        }
        s.block(cx - 13, cy - 22, 26, 5, [Ink.gold, Ink.gold, Ink.gold + 1, Ink.gold + 2])
        s.block(cx - 11, cy + 18, 22, 5, [Ink.gold, Ink.gold, Ink.gold + 1, Ink.gold + 2])
        // 一隻大眼睛，盯著主角。
        let ex = cx - 9, ey = cy - 6
        s.ball(Float(ex), Float(ey), 9, 7.5, [Ink.grey, Ink.white, Ink.white])
        if hurt {
            c.line(ex - 5, ey - 4, ex + 4, ey, Ink.line, thick: true); c.line(ex + 4, ey, ex - 5, ey + 4, Ink.line, thick: true)
        } else {
            s.ball(Float(ex - 3), Float(ey), 4.4, 4.8, [Ink.cloth, Ink.cloth + 1, Ink.cloth + 2]); c.rect(ex - 5, ey - 2, 3, 5, Ink.line); c.put(ex - 5, ey - 2, Ink.white)
        }
        c.line(ex - 9, ey - 9, ex + 7, ey - 10, Ink.line, thick: true); c.line(ex - 9, ey - 8, ex + 7, ey - 9, Ink.line, thick: true)
        // 裂開的嘴與長舌頭。
        let my = cy + 7
        var x = -22
        while x <= 9 {
            let jag = abs((x + 40) % 6 - 3)
            c.rect(cx + x, my - jag / 2, 1, 8 + jag - abs(x + 6) / 5, Ink.line)
            if jag >= 2 { c.rect(cx + x, my - jag / 2, 1, 3, Ink.white) }
            x += 1
        }
        var k = 0
        while k < 15 {
            let tx = cx - 10 - k / 3 + Int((sin(t * 1.4 - Float(k) * 0.35) * Float(k) * 0.16).rounded())
            c.rect(tx - 1, my + 4 + k, 8, 1, Ink.line); c.rect(tx, my + 4 + k, 6, 1, Ink.cloth + 1); c.rect(tx, my + 4 + k, 2, 1, Ink.cloth + 2); c.put(tx + 3, my + 4 + k, Ink.cloth)
            k += 1
        }
    }
}
