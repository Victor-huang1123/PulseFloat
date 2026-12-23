import CoreGraphics
import simd

/// 爆點時星星排成的星座圖形：手繪的輪廓，畫在 260×104 的格子裡（y 向下）。
/// 每一點是 `x,y[,星等[,接法]]`，座標以 0.1 格為單位；星等 0...9（0 只是轉折、沒有星）。
/// 接法：0 平滑曲線、1 尖角、2 尖角而且到下一點的線不畫、3 平滑而且到下一點的線不畫（被翅膀或鰭遮住的地方）。
struct StarFigure: Sendable {
    /// body 是封閉的身體輪廓（填滿雲氣）、line 是主線條、etch 是淡淡的雕版細線。
    enum Stroke: Sendable { case body, line, etch }

    struct Node: Sendable {
        var place: SIMD2<Float>
        /// 0...1。
        var magnitude: Float
    }

    /// 與 MSL 的 `FigureLine` 相同：兩端座標；look 是兩端在這一筆裡的進度 0...1、粗細 0...1、保留。
    struct Line: BitwiseCopyable {
        var ends: SIMD4<Float>
        var look: SIMD4<Float>
    }

    static let size = SIMD2<Float>(260, 104)
    static let all = [swan, whale, pegasus, dragon]

    let name: String
    /// 名字的中心。
    let label: SIMD2<Float>
    /// 由左到右排序：星星從低音到高音依序入座，路線不會交錯。
    private(set) var nodes: [Node] = []
    private(set) var lines: [Line] = []
    private var bodies: [[SIMD2<Float>]] = []

    private init(name: String, label: SIMD2<Float>, strokes: [(Stroke, String)]) {
        self.name = name
        self.label = label
        for (stroke, text) in strokes {
            let points = text.split(whereSeparator: \.isWhitespace).map { word in
                let parts = word.split(separator: ",").map { Float($0) ?? 0 }
                return SIMD4(parts[0] / 10, parts.count > 1 ? parts[1] / 10 : 0, parts.count > 2 ? parts[2] : 0, parts.count > 3 ? parts[3] : 0)
            }
            for point in points where point.z > 0 { nodes.append(Node(place: SIMD2(point.x, point.y), magnitude: point.z / 9)) }
            guard points.count > 1 else { continue }
            let path = Self.smooth(points, closed: stroke == .body)
            if stroke == .body { bodies.append(path.map { SIMD2($0.x, $0.y) }) }
            let total = zip(path, path.dropFirst()).reduce(Float(0)) { $0 + simd_length(SIMD2($1.1.x - $1.0.x, $1.1.y - $1.0.y)) }
            var walked: Float = 0
            for (a, b) in zip(path, path.dropFirst()) {
                let next = walked + simd_length(SIMD2(b.x - a.x, b.y - a.y))
                if a.z == 0 { lines.append(Line(ends: SIMD4(a.x, a.y, b.x, b.y), look: SIMD4(walked / total, next / total, stroke == .etch ? 0 : 1, 0))) }
                walked = next
            }
        }
        nodes.sort { $0.place.x < $1.place.x }
    }

    /// Catmull-Rom 曲線；尖角兩側各自收尾。z 是 1 表示從這一點出發的線不畫。
    private static func smooth(_ points: [SIMD4<Float>], closed: Bool) -> [SIMD3<Float>] {
        let count = points.count
        func at(_ i: Int) -> SIMD4<Float> { closed ? points[(i + count) % count] : points[min(count - 1, max(0, i))] }
        func place(_ i: Int) -> SIMD2<Float> { SIMD2(at(i).x, at(i).y) }
        var path: [SIMD3<Float>] = []
        for i in 0..<(closed ? count : count - 1) {
            let a = place(i), b = place(i + 1), chord = b - a, reach = 1.2 * simd_length(chord)
            func tangent(_ k: Int) -> SIMD2<Float>? {
                guard at(k).w == 0 || at(k).w == 3 else { return nil }
                let raw = (place(k + 1) - place(k - 1)) / 2
                return raw * min(1, reach / max(simd_length(raw), 1e-4))
            }
            let first = tangent(i), last = tangent(i + 1)
            let from = first ?? (last.map { chord * 1.5 - $0 * 0.5 } ?? chord), to = last ?? (first.map { chord * 1.5 - $0 * 0.5 } ?? chord)
            let steps = first == nil && last == nil ? 1 : 4
            for step in 0..<steps {
                let t = Float(step) / Float(steps), t2 = t * t, t3 = t2 * t
                let p = a * (2 * t3 - 3 * t2 + 1) + from * (t3 - 2 * t2 + t) + b * (3 * t2 - 2 * t3) + to * (t3 - t2)
                path.append(SIMD3(p, at(i).w > 1 ? 1 : 0))
            }
        }
        path.append(SIMD3(closed ? place(0) : place(count - 1), 0))
        return path
    }

    /// 身體的剪影（每格一個像素，邊緣稍微柔化），給星雲填滿用。
    func silhouette() -> [UInt8] {
        let width = Int(Self.size.x), height = Int(Self.size.y)
        var pixels = [UInt8](repeating: 0, count: width * height)
        pixels.withUnsafeMutableBytes { raw in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            context.setFillColor(gray: 1, alpha: 1)
            for body in bodies {
                context.addLines(between: body.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) })
                context.fillPath()
            }
        }
        // 兩次 3×3 平均：剪影的邊緣有兩格寬的坡，著色器用它描內側的亮邊。
        for _ in 0..<2 {
            let source = pixels
            for y in 1..<(height - 1) {
                for x in 1..<(width - 1) {
                    var sum = 0
                    for dy in -1...1 { for dx in -1...1 { sum += Int(source[(y + dy) * width + x + dx]) } }
                    pixels[y * width + x] = UInt8(sum / 9)
                }
            }
        }
        return pixels
    }

    static let swan = StarFigure(name: "Cygnus", label: SIMD2(232, 92), strokes: [
        (.body, """
        50,580,4,1 130,530 200,480,3 270,470,6 340,510 420,570,2 540,610,3 700,600 860,560,3 1020,510,0,3 1180,480,0,3 1400,480,0,3 1600,535,3
        1840,610 2100,620,5,1 1960,670,2,1 2070,730,4,1 1860,750 1640,800,4 1400,820 1200,780,5 1040,710 900,650,3 720,670 540,680,2
        400,650 310,580,3 240,560 160,580,2
        """),
        (.body, """
        1120,600,6,1 1110,460 1190,280,4 1340,150 1540,80,5 1820,50 2120,30,4 2520,30,9,1 2300,120,2,1 2380,160,4,1 2130,200,2,1
        2190,250,4,1 1950,290,2,1 1990,340,3,1 1770,370,2,1 1790,430,3,1 1590,460,2,1 1590,530,3,1 1420,600 1260,650,4,3
        """),
        (.body, """
        1080,520,0,1 1030,380,3 950,240 820,110,5 580,20,8,1 660,120,2,1 590,150,4,1 720,230,2,1 660,280,4,1 790,340,2,1 750,390,3,1
        860,460 940,540,0,2
        """),
        (.etch, "1220,360 1460,230 1800,160 2160,100"),
        (.etch, "1210,470 1440,330 1700,250 1980,190"),
        (.etch, "1240,560 1420,450 1600,370 1780,290"),
        (.etch, "1000,440 900,280 760,150"),
        (.line, "240,515,3,1"),
    ])

    static let whale = StarFigure(name: "Cetus", label: SIMD2(140, 9), strokes: [
        (.body, """
        140,540,5 240,420 400,330,4 620,270,5 920,230 1200,250,4 1380,290,0,1 1500,230,5,1 1550,340,0,1 1780,420,4 2000,440 2140,360,4
        2190,270,0,1 2080,190 1900,140,7,1 2040,80 2220,100 2310,170,4,1 2380,80 2480,40 2560,50,8,1 2510,160 2400,250 2310,310,0,1
        2280,420,4 2140,550 1940,640,4 1640,730 1340,810,5 1080,847,0,3 840,848 680,840,4 420,770 240,670,4
        """),
        (.body, "820,680,4,1 840,820 940,940,4 1160,990,6,1 1140,900 1060,780,3 1040,700,0,2"),
        (.line, "140,540,0,1 300,580 480,600,3 640,540 720,500,6,1"),
        (.etch, "300,680 480,710 720,740 820,750"),
        (.etch, "380,740 560,780 760,800 860,800"),
        (.etch, "340,635 520,660 720,680 820,680"),
        (.line, "600,270,0,1 580,150,3 500,60 400,50,4 340,110,2"),
        (.line, "620,270,0,1 650,140 730,50,4 840,50 900,120,3"),
        (.etch, "610,270,0,1 610,140 610,30"),
    ])

    static let pegasus = StarFigure(name: "Pegasus", label: SIMD2(140, 96), strokes: [
        (.body, """
        2430,400,5,1 2410,450,2 2350,450 2270,400 2190,390,3 2130,440 2100,540,3 2110,630 2190,640 2310,610,4 2400,670 2510,770,6,1
        2460,820,2,1 2360,740 2270,700,2 2140,750 2040,770 2120,840,3 2190,910 2300,970,5,1 2250,1010,2,1 2120,960 2030,890 1900,780,3
        1700,750 1460,730,3 1300,700 1180,740,2 1020,790 880,790,4 740,850 560,980,5,1 500,950,2,1 660,800 770,720,2 740,660 600,690,3
        460,770 280,900,6,1 230,860,2,1 400,700 560,590,4 740,540 880,470,5 1020,410 1200,410,0,3 1460,440,0,3 1680,430 1820,360,4 1920,240
        2030,140,4 2080,120,0,1 2110,30,4,1 2160,130,2,1 2240,210,4 2340,310
        """),
        (.body, """
        1800,540,6,1 1760,400 1630,270,4 1420,160 1160,80,5 840,40 480,10,9,1 680,110,2,1 590,150,4,1 840,210,2,1 770,260,4,1
        1010,300,2,1 960,350,3,1 1180,380,2,1 1150,440,3,1 1360,470,2,1 1360,530,3,1 1560,590 1700,610,3
        """),
        (.line, "880,470,0,1 720,400 540,410,4 360,380 80,450,7,1"),
        (.line, "880,470,0,1 720,470 540,510,2 360,500 160,580,4,1"),
        (.etch, "880,470,0,1 720,435 540,460 360,440 180,500,0,1"),
        (.line, "2030,140,0,1 1900,120 1800,180,3 1680,160,2"),
        (.line, "1960,200,0,1 1840,220 1760,280,2 1640,270,2"),
        (.line, "1880,290,0,1 1780,320 1700,370"),
        (.etch, "1700,380 1460,250 1120,160 780,90"),
        (.etch, "1710,460 1500,350 1220,270 920,210"),
        (.etch, "1680,540 1520,450 1300,380"),
        (.line, "2240,250,3,1"),
    ])

    static let dragon = StarFigure(name: "Draco", label: SIMD2(96, 98), strokes: [
        (.body, """
        2120,230,3 2190,190,4 2260,250 2360,250 2440,200,4 2520,250,6 2490,320 2380,330,2 2250,370,3,1 2360,410 2470,410,5,1 2420,490
        2280,510,3 2160,530 2022,540 1993,621 1963,715,4 1888,815 1761,869 1606,874,2 1457,840 1337,764 1267,655,4 1243,548 1231,466
        1210,409,2 1165,364 1082,329 975,316,4 871,329 794,364 743,415,2 710,486 681,572 633,659,4 553,727 446,767 326,775,2 210,753
        122,695,6,1 219,722,2 327,731 433,714 520,674,3 576,617 607,547 629,462,2 662,369 729,282 835,220,3 968,191 1109,195 1238,236,2
        1337,317 1390,423 1413,519,3 1433,589 1464,631 1524,664,2 1622,684 1726,681 1771,664,3 1790,639 1815,566 1858,459,2
        """),
        (.etch, """
        1872,435,0,1 1778,502,0,1 1821,550,0,1 1747,599,0,1 1792,633,0,1 1738,624,0,1 1772,663,0,1 1730,628,0,1 1727,681,0,1 1650,637,0,1
        1618,684,0,1 1554,625,0,1 1517,662,0,1 1499,601,0,1 1458,626,0,1 1475,576,0,1 1429,578,0,1 1454,515,0,1 1408,498,0,1 1428,410,0,1
        1379,391,0,1 1361,287,0,1 1307,285,0,1 1239,197,0,1 1189,215,0,1 1090,158,0,1 1046,189,0,1 933,162,0,1 900,201,0,1 790,206,0,1
        773,250,0,1 681,289,0,1 683,333,0,1 621,394,0,1 638,430,0,1 595,493,0,1 614,523,0,1 573,572,0,1 585,601,0,1 535,633,0,1
        533,664,0,1 465,681,0,1 447,710,0,1 365,710,0,1 337,731,0,1 255,711,0,1 223,723,0,1
        """),
        (.etch, "2029,429 1952,572 1902,714 1766,811 1541,808 1364,715 1296,563 1269,425 1186,327 1017,280 836,306 725,393 674,522 609,656 470,744"),
        (.line, "2140,220,0,1 2060,130 1950,80,3 1800,70,5,1"),
        (.line, "2030,110,0,1 1990,40 1910,10,3,1"),
        (.line, "2460,200,0,1 2530,130 2490,50,3 2400,40,2,1"),
        (.line, "2480,310,0,1 2570,380 2530,500 2580,620,4,1"),
        (.etch, "2080,270,0,1 1980,210 1880,210 1800,170,0,1"),
        (.etch, "2050,310,0,1 1960,270 1860,290 1770,260,0,1"),
        (.etch, "2290,510,0,1 2270,580 2310,640 2280,700,0,1"),
        (.etch, "2220,520,0,1 2180,600 2210,660,0,1"),
        (.line, "1959,669,0,1 2059,709,3,1 2139,779,2,1"),
        (.etch, "2139,779,0,1 2204,777,0,1"),
        (.etch, "2139,779,0,1 2192,817,0,1"),
        (.etch, "2139,779,0,1 2159,841,0,1"),
        (.line, "1252,487,0,1 1332,547,3,1 1272,627,2,1"),
        (.etch, "1272,627,0,1 1279,692,0,1"),
        (.etch, "1272,627,0,1 1238,683,0,1"),
        (.etch, "1272,627,0,1 1211,651,0,1"),
        (.line, "777,363,0,1 867,413,3,1 817,493,2,1"),
        (.etch, "817,493,0,1 829,557,0,1"),
        (.etch, "817,493,0,1 788,551,0,1"),
        (.etch, "817,493,0,1 759,522,0,1"),
        (.line, "2285,270,4,1"),
    ])
}
