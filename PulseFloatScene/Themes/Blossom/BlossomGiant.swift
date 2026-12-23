import simd

/// 爆點時所有的花瓣排成的那一朵巨大櫻花：五片帶缺口的花瓣、脈紋與花蕊（半徑 1，y 向下，z 朝觀眾）。
enum BlossomGiant {
    /// 花瓣在半徑 u（0 花心、1 瓣尖）處的半寬。
    static func halfWidth(_ u: Float) -> Float {
        let x = (u - 0.575) / 0.435
        guard abs(x) < 1 else { return 0 }
        return 0.425 * pow(1 - x * x, 0.46) * (0.42 + 0.58 * BlossomTree.smooth(0.10, 0.66, u))
    }

    /// 瓣尖的 V 形缺口。
    static func contains(_ u: Float, _ v: Float) -> Bool {
        abs(v) < halfWidth(u) && u < 0.86 + abs(v) * 1.75
    }

    /// 依畫的先後（由後往前）把位子分給每一朵花：先是五片花瓣，花蕊最後。
    static func assign(to blossoms: inout [BlossomTree.Blossom]) {
        var random = BlossomRandom(77)
        let count = blossoms.count, stamens = count / 15, surface = count - stamens, centre = count / 60
        let petals = max(1, surface - centre)
        var index = 0, fill = 0
        while index < count {
            if index < centre {
                heart(&blossoms[index], &random)
            } else if index < surface {
                petal(&blossoms[index], k: (index - centre) * 5 / petals, order: Float((index - centre) * 5 % petals) / Float(petals), fill: &fill, &random)
            } else {
                stamen(&blossoms[index], index - surface, of: stamens, &random)
            }
            index += 1
        }
    }

    /// 花心的底：墊在五片花瓣交會的地方。
    private static func heart(_ blossom: inout BlossomTree.Blossom, _ random: inout BlossomRandom) {
        let turn = random.next(0, 2 * .pi), radius = 0.21 * random.next().squareRoot()
        blossom.form = SIMD4(sin(turn) * radius, -cos(turn) * radius, 0.01, turn)
        blossom.tone = SIMD4(0.30 + 0.6 * radius, 0.9, 0, 0.10)
    }

    private static func petal(_ blossom: inout BlossomTree.Blossom, k: Int, order: Float, fill: inout Int, _ random: inout BlossomRandom) {
        var u: Float = 0.5, v: Float = 0
        // 最後畫的一批沿著瓣緣排，輪廓才俐落。
        let rim = order > 0.80
        if rim {
            let turn = random.next(0.06, 0.94)
            let side: Float = random.next() < 0.5 ? -1 : 1
            u = 0.17 + 0.83 * pow(turn, 0.75)
            v = side * halfWidth(u) * random.next(0.88, 0.97)
            if random.next() < 0.36 {
                // 瓣尖與缺口的兩道邊。
                v = side * random.next(0, 0.20)
                u = min(0.975, 0.845 + abs(v) * 1.75)
                v = side * min(abs(v), halfWidth(u))
            }
        } else {
            // 低差異序列：花瓣一片挨一片，不會有破洞也不會擠成一團。
            var tries = 0
            repeat {
                fill += 1
                let a = Double(fill) * 0.754_877_666, b = Double(fill) * 0.569_840_291
                u = 0.12 + 0.88 * Float(a - a.rounded(.down)) + random.next(-0.02, 0.02)
                v = 0.86 * (Float(b - b.rounded(.down)) - 0.5) + random.next(-0.02, 0.02)
                tries += 1
            } while !contains(u, v) && tries < 40
        }
        // 最底下一層是幾片大的，把縫隙墊滿；往內縮，才不會超出輪廓。
        let base = order < 0.26
        if base { (u, v) = (0.55 + (u - 0.55) * 0.84, v * 0.80) }
        let width = max(0.02, halfWidth(u)), across = max(-1, min(1, v / width))
        let turn = Float(k) * 2 * .pi / 5, c = cos(turn), s = sin(turn)
        // 花瓣微微往觀眾捲起，中肋凹下去。
        let fold = v / 0.42, height = 0.30 * u * u + 0.18 * fold * fold * u
        let vein = pow(abs(sin(across * 8.2 + u * 0.7 * across)), 10) * BlossomTree.smooth(0.16, 0.5, u) * (1 - BlossomTree.smooth(0.75, 0.95, u))
        let tone = 0.24 + 0.54 * BlossomTree.smooth(0.10, 0.85, u) + 0.15 * across - 0.16 * vein + (rim ? 0.16 : 0) + random.next(-0.035, 0.035)
        blossom.form = SIMD4(v * c + u * s, v * s - u * c, height, turn + across * 0.5 + random.next(-0.28, 0.28))
        blossom.tone = SIMD4(tone, 0.95 * exp(-max(0, u - 0.12) / 0.16), 0, rim ? random.next(0.034, 0.044) : (base ? random.next(0.100, 0.125) : random.next(0.052, 0.074)))
    }

    private static func stamen(_ blossom: inout BlossomTree.Blossom, _ index: Int, of count: Int, _ random: inout BlossomRandom) {
        let filaments = 26, filament = index % filaments, along = Float(index / filaments) / Float(max(1, (count - 1) / filaments))
        let turn = (Float(filament) + 0.5) * 2 * .pi / Float(filaments) + 0.12 * sin(Float(filament) * 7.3)
        let reach = 0.25 + 0.075 * sin(Float(filament) * 4.1), radius = 0.03 + reach * along
        let anther = along > 0.90
        blossom.form = SIMD4(sin(turn) * radius, -cos(turn) * radius, 0.10 + 0.34 * along, turn)
        blossom.tone = SIMD4(anther ? 1.0 : 0.72, 0.25 * (1 - along), anther ? 1 : 0.55, anther ? 0.046 : 0.022)
    }
}
