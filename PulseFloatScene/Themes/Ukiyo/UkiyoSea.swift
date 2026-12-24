import simd

/// 一道浪：像一隻彎角，由外側（浪背）與內側（浪腹）兩條曲線圍成，各 8 個控制點，由浪底走到浪尖。
/// 浪身的條紋順著這兩條線走，浪爪長在浪尖附近。與 MSL 的 `UkHorn` 逐位元相同。
struct UkiyoHorn: BitwiseCopyable {
    /// 每個元素：浪背 xy、浪腹 xy。
    var p0, p1, p2, p3, p4, p5, p6, p7: SIMD4<Float>
    /// 層次 0（遠）...3（近）、4 是巨浪；白沫 0...1；浪爪張開 0...1；種子。
    var look: SIMD4<Float>
    /// 浪爪大小、墨線寬度、是否可以蓋出畫框、往下延伸多深。
    var size: SIMD4<Float>

    /// 平靜的浪：對稱、尖而低；單位是半寬與高，y 向上。
    static let calm: [SIMD4<Float>] = [
        SIMD4(-1.25, 0, 1.25, 0), SIMD4(-1.00, 0.03, 0.94, 0.02), SIMD4(-0.78, 0.11, 0.70, 0.09), SIMD4(-0.57, 0.26, 0.50, 0.21),
        SIMD4(-0.38, 0.48, 0.33, 0.41), SIMD4(-0.21, 0.73, 0.19, 0.65), SIMD4(-0.07, 0.94, 0.085, 0.89), SIMD4(0.02, 1, 0.02, 1),
    ]
    /// 將碎的浪：往右彎下來，浪腹凹進去。
    static let breaking: [SIMD4<Float>] = [
        SIMD4(-1.25, 0, 1.25, 0), SIMD4(-0.92, 0.08, 0.74, 0.02), SIMD4(-0.64, 0.28, 0.36, 0.10), SIMD4(-0.42, 0.56, 0.12, 0.27),
        SIMD4(-0.16, 0.83, 0.06, 0.48), SIMD4(0.18, 0.99, 0.18, 0.67), SIMD4(0.52, 0.96, 0.44, 0.77), SIMD4(0.78, 0.70, 0.78, 0.70),
    ]

    init(points: (Int) -> SIMD4<Float>, look: SIMD4<Float>, size: SIMD4<Float>) {
        (p0, p1, p2, p3) = (points(0), points(1), points(2), points(3))
        (p4, p5, p6, p7) = (points(4), points(5), points(6), points(7))
        self.look = look
        self.size = size
    }
}

/// 把 `UkiyoMotion` 的狀態排成一片海：遠、中、主浪、近四列，由遠到近、每列由右到左（左邊的浪蓋住右邊的）。
struct UkiyoSea {
    /// 主要設計高度；視窗更高時多出來的是天空。
    static let height: Float = 155
    struct Row {
        var spacing, base, low, high, halfWidth, claw, line: Float
    }
    static let rows = [
        Row(spacing: 37, base: 111, low: 3.4, high: 8, halfWidth: 26, claw: 0, line: 0.55),
        Row(spacing: 58, base: 121, low: 7, high: 20, halfWidth: 36, claw: 5.5, line: 0.7),
        Row(spacing: 51, base: 135, low: 11, high: 43, halfWidth: 34, claw: 11, line: 0.95),
        Row(spacing: 92, base: 157, low: 16, high: 12, halfWidth: 64, claw: 7, line: 1.1),
    ]
    /// 主浪那一列在 `rows` 的位置。
    static let main = 2
    /// 相位每漂這麼多個間距就扣掉一圈，浪的亂數也以它為週期，繞回去的那一格才接得上。
    static let lap: Float = 512

    /// 一道浪此刻的樣子。
    struct Crest {
        var x: Float = 0, base: Float = 0, height: Float = 0, halfWidth: Float = 0, curl: Float = 0, open: Float = 0, seed: Float = 0
        /// 浪尖的位置。
        var tip: SIMD2<Float> { SIMD2(x + 0.78 * curl * halfWidth, base - height * (1 - 0.3 * curl)) }
    }

    private(set) var horns: [UkiyoHorn] = []
    /// 每一列在 `horns` 的範圍。
    private(set) var ranges = [Range<Int>](repeating: 0..<0, count: 4)

    static func count(_ row: Int, width: Float) -> Int { min(64, Int(width / rows[row].spacing) + 4) }

    static func crest(_ row: Int, _ index: Int, width: Float, motion: UkiyoMotion) -> Crest {
        let r = rows[row], phase = motion.phases[row], whole = phase.rounded(.down)
        var wave = Float(index) - whole
        let slot = wave + motion.stops[row], life = motion.life
        // 同時看得到的浪最多 64 道：比這更早的編號就是下一圈的浪。
        if wave < 65 - lap { wave += lap }
        let seed = hash(wave + Float(row) * 17.3)
        // 靜止時每道浪只看它停下來的位置；播放中跟著浪走的差異才慢慢出現，停在哪裡都是同一張圖。
        let place = hash(slot * 1.7 + Float(row) * 5.1)
        let varied = place + (seed - place) * life
        var crest = Crest()
        // 停下來時每道浪在不同的時刻換回靜止的線條，像手繪動畫重畫一格。
        crest.seed = life > 0.2 + 0.6 * place ? seed : place
        crest.x = (Float(index) - 1.5 + phase - whole + (varied - 0.5) * 0.34) * r.spacing
        let u = crest.x / max(1, width), level = motion.level(at: u, row: row)
        let surge = motion.surge(at: crest.x, width: width) * (row == main ? 1 : row == 1 ? 0.35 : row == 3 ? 0.3 : 0.12)
        let calm = r.low * (0.5 + 0.95 * varied) * (1 - 0.45 * motion.draw)
        // 富士山前面留一道浪谷、畫題底下壓低一點，山和字才看得見；高矮差得多，才不會像一排一樣的浪。
        let window = (u - 0.625) / 0.085, valley = 1 - (row == main ? 0.5 : 0.25) * exp(-window * window) - 0.28 * smooth(0.84, 0.95, u)
        let loud = r.high * pow(level, 1.35) * (0.5 + 0.85 * seed) * valley * (1 - 0.8 * motion.draw)
        crest.height = calm + loud + 49 * surge * (0.75 + 0.4 * seed) * (0.45 + 0.55 * valley) * (1 - 0.45 * motion.draw)
        crest.base = r.base + motion.draw * (3 + 5 * Float(row))
        crest.halfWidth = r.halfWidth * (0.9 + 0.25 * varied) * (1.55 - 0.55 * smooth(crest.height / 34)) + min(16, crest.height * 0.16)
        guard row > 0 else { return crest }
        let steep = row == 3 ? (crest.height - 20) / 22 : (crest.height - r.low * 1.75) / (row == main ? 30 : 17)
        // 平靜的浪也微微前傾，才是浪，不是山。
        crest.curl = 0.16 + 0.22 * varied + smooth(steep) * (0.62 - 0.22 * varied + 0.36 * seed)
        crest.open = min(1, smooth(steep * 1.1 - 0.12) + 0.5 * surge)
        return crest
    }

    mutating func build(width: Float, height: Float, motion: UkiyoMotion, drop: (age: Float, strength: Float)) {
        horns.removeAll(keepingCapacity: true)
        let lift = height - Self.height
        var row = 0
        while row < Self.rows.count {
            let start = horns.count, r = Self.rows[row]
            var index = Self.count(row, width: width) - 1
            while index >= 0 {
                let c = Self.crest(row, index, width: width, motion: motion)
                let origin = SIMD4(c.x, c.base + lift, c.x, c.base + lift), scale = SIMD4(c.halfWidth, -c.height, c.halfWidth, -c.height)
                horns.append(UkiyoHorn(points: { origin + (UkiyoHorn.calm[$0] + (UkiyoHorn.breaking[$0] - UkiyoHorn.calm[$0]) * c.curl) * scale },
                                       look: SIMD4(Float(row), 0.25 + 0.75 * max(c.open, c.curl), c.open, c.seed),
                                       size: SIMD4(r.claw * (0.7 + 0.45 * min(1.3, c.height / 45)), r.line, 0, 60)))
                index -= 1
            }
            ranges[row] = start..<horns.count
            row += 1
        }
        if drop.strength > 0, let great = UkiyoGreatWave.horn(age: drop.age, width: width, lift: lift) { horns.append(great) }
    }

    static func smooth(_ x: Float) -> Float { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }
    static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float { smooth((x - a) / (b - a)) }
    static func hash(_ x: Float) -> Float { let v = sin(x * 12.9898 + 4.1414) * 43758.547; return v - v.rounded(.down) }
}

/// 爆點的巨浪：三個手工擺好的姿勢（起、停、落），完全由經過的秒數決定。座標以 402×155 的畫面為準。
enum UkiyoGreatWave {
    /// 爆點那一幀：浪頭剛從左邊闖進畫面。
    private static let rise: [SIMD4<Float>] = [
        SIMD4(-164, 164, 100, 168), SIMD4(-144, 140, 58, 158), SIMD4(-124, 116, 28, 146), SIMD4(-100, 98, 8, 134),
        SIMD4(-70, 86, -4, 122), SIMD4(-36, 80, -4, 111), SIMD4(-2, 84, 8, 105), SIMD4(28, 102, 28, 102),
    ]
    /// 停在最高點：富士山在浪的懷裡。
    private static let hold: [SIMD4<Float>] = [
        SIMD4(-96, 172, 338, 166), SIMD4(-88, 122, 246, 150), SIMD4(-66, 76, 180, 130), SIMD4(-28, 38, 136, 105),
        SIMD4(32, 18, 119, 80), SIMD4(116, 12, 138, 59), SIMD4(204, 20, 196, 45), SIMD4(270, 57, 270, 57),
    ]
    /// 砸下來。
    private static let fall: [SIMD4<Float>] = [
        SIMD4(-90, 178, 440, 174), SIMD4(-84, 150, 372, 164), SIMD4(-50, 118, 316, 152), SIMD4(20, 84, 286, 138),
        SIMD4(120, 56, 282, 124), SIMD4(228, 50, 304, 112), SIMD4(318, 74, 340, 112), SIMD4(388, 138, 388, 138),
    ]
    static let gone: Float = 1.7

    static func horn(age: Float, width: Float, lift: Float) -> UkiyoHorn? {
        guard age < gone else { return nil }
        let stretch = min(1.5, max(0.8, width / 402)), sink = 175 * UkiyoSea.smooth(1.42, gone, age)
        func point(_ i: Int) -> SIMD4<Float> {
            // 浪尖比浪底慢一點到，像鞭子一樣甩上去；停住的半秒仍有極慢的前傾。
            let lag = Float(i) * 0.022
            let up = 1 - pow(1 - min(1, max(0, (age + 0.06 - lag * 0.6) / 0.54)), 3.2)
            let creep = 0.05 * UkiyoSea.smooth(0.5, 1.02, age)
            let down = pow(min(1, max(0, (age - 0.96 - (0.154 - lag) * 0.25) / 0.38)), 1.9)
            var p = rise[i] + (hold[i] - rise[i]) * up
            p += (fall[i] - p) * min(1, creep + down)
            return SIMD4(p.x * stretch, p.y + lift + sink, p.z * stretch, p.w + lift + sink)
        }
        let open = 0.35 + 0.65 * UkiyoSea.smooth(0.04, 0.55, age)
        return UkiyoHorn(points: point, look: SIMD4(4, 1, open, 0.37),
                         size: SIMD4(22 * (0.55 + 0.45 * open) * (1 + 0.55 * UkiyoSea.smooth(1.0, 1.32, age)), 1.35, 1, 40))
    }
}
