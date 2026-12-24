import simd

/// 圖紙上的一筆，與 MSL 的 `PopupStroke` 逐位元相同。
struct PopupStroke: BitwiseCopyable {
    /// 橢圓（中心、半徑）、方塊（中心、半寬高）、線段（兩端）；多邊形是（起點、點數）。
    var a: SIMD4<Float>
    /// x 種類（0 橢圓、1 方塊、2 線段、3 多邊形）、y 通道、z 1 挖掉、w 圓角或線寬的一半。
    var b: SIMD4<Float>
}

/// 一張剪紙的圖稿：外形、兩層印刷（或貼上去的紙）與墨線，各是一個帶正負號的距離場。
/// 座標原點在底邊中央、y 向上，單位就是書裡的長度。
struct PopupDrawing {
    enum Ink: Int { case cut, first, second, line }

    let size: SIMD2<Float>
    /// 在圖集裡的高度（px）。
    let pixels: Int
    private(set) var strokes: [PopupStroke] = []
    private(set) var points: [SIMD2<Float>] = []

    init(_ width: Float, _ height: Float, pixels: Int) {
        size = SIMD2(width, height)
        self.pixels = pixels
    }

    private mutating func add(_ a: SIMD4<Float>, _ kind: Float, _ ink: Ink, _ cut: Bool, _ round: Float) {
        strokes.append(PopupStroke(a: a, b: SIMD4(kind, Float(ink.rawValue), cut ? 1 : 0, round)))
    }

    mutating func oval(_ ink: Ink, _ x: Float, _ y: Float, _ rx: Float, _ ry: Float, cut: Bool = false) {
        add(SIMD4(x, y, rx, ry), 0, ink, cut, 0)
    }

    mutating func disc(_ ink: Ink, _ x: Float, _ y: Float, _ r: Float, cut: Bool = false) { oval(ink, x, y, r, r, cut: cut) }

    /// 由左下角到右上角。
    mutating func box(_ ink: Ink, _ x0: Float, _ y0: Float, _ x1: Float, _ y1: Float, round: Float = 0, cut: Bool = false) {
        add(SIMD4((x0 + x1) / 2, (y0 + y1) / 2, (x1 - x0) / 2, (y1 - y0) / 2), 1, ink, cut, round)
    }

    mutating func line(_ ink: Ink, _ x0: Float, _ y0: Float, _ x1: Float, _ y1: Float, _ half: Float, cut: Bool = false) {
        add(SIMD4(x0, y0, x1, y1), 2, ink, cut, half)
    }

    mutating func poly(_ ink: Ink, _ list: [SIMD2<Float>], round: Float = 0, cut: Bool = false) {
        add(SIMD4(Float(points.count), Float(list.count), 0, 0), 3, ink, cut, round)
        points += list
    }

    /// 通過每一點的封閉平滑曲線（Catmull–Rom）。
    mutating func curve(_ ink: Ink, _ list: [SIMD2<Float>], cut: Bool = false) {
        let n = list.count, steps = 5
        var smooth: [SIMD2<Float>] = []
        for i in 0..<n {
            let p0 = list[(i + n - 1) % n], p1 = list[i], p2 = list[(i + 1) % n], p3 = list[(i + 2) % n]
            for k in 0..<steps {
                let t = Float(k) / Float(steps), t2 = t * t, t3 = t2 * t
                let a = 2 * p1 + (p2 - p0) * t, b = (2 * p0 - 5 * p1 + 4 * p2 - p3) * t2
                smooth.append(0.5 * (a + b + (3 * p1 - p0 - 3 * p2 + p3) * t3))
            }
        }
        poly(ink, smooth, cut: cut)
    }

    /// 一格格的窗：每格 w×h，圓角 round。
    mutating func windows(_ ink: Ink, columns: [Float], from y0: Float, to y1: Float, step: Float, w: Float, h: Float, round: Float = 0) {
        var y = y1
        while y >= y0 {
            for x in columns { box(ink, x - w / 2, y - h / 2, x + w / 2, y + h / 2, round: round) }
            y -= step
        }
    }
}

/// 所有剪紙的圖稿；四章共用一張圖集。
enum PopupArt: Int, CaseIterable {
    case plain, cloud, longCloud, rosette, bird
    case gable, stepped, waterTank, mansard, clockTower, skyline, tram, hedge, streetlamp, envelope, basket
    case fir, spruce, birch, poplar, castle, hills, bigFir, mushroom, fern, deer, dragonHead, dragonPlate, dragonWing, dragonTail
    case kelp, coral, sponge, crest, bigWave, surf, lighthouse, boat, fish, whale, fluke, whaleFin, spout
    case lattice, probe, dish, habitat, ridge, planet, ring, dome, rover, star, rocketHull, rocketFin, flame

    var drawing: PopupDrawing {
        switch self {
        case .plain, .cloud, .longCloud, .rosette, .bird: common
        case .gable, .stepped, .waterTank, .mansard, .clockTower, .skyline, .tram, .hedge, .streetlamp, .envelope, .basket: city
        case .fir, .spruce, .birch, .poplar, .castle, .hills, .bigFir, .mushroom, .fern, .deer, .dragonHead, .dragonPlate, .dragonWing, .dragonTail: forest
        case .kelp, .coral, .sponge, .crest, .bigWave, .surf, .lighthouse, .boat, .fish, .whale, .fluke, .whaleFin, .spout: sea
        case .lattice, .probe, .dish, .habitat, .ridge, .planet, .ring, .dome, .rover, .star, .rocketHull, .rocketFin, .flame: space
        }
    }
}

/// 圖集的排版與給 GPU 烘焙的資料；整個程式只建立一次。
struct PopupAtlas: Sendable {
    static let shared = PopupAtlas()
    static let width = 2048, height = 2048

    /// 每一格在烘焙時的資料，與 MSL 的 `PopupCell` 相同：rect 是圖集裡的位置（0...1），frame 是圖稿的寬高、第一筆、筆數。
    struct Cell: BitwiseCopyable, Sendable { var rect, frame: SIMD4<Float> }

    let cells: [Cell]
    let strokes: [PopupStroke]
    let points: [SIMD2<Float>]

    private init() {
        let drawings = PopupArt.allCases.map(\.drawing)
        var cells = [Cell](repeating: Cell(rect: .zero, frame: .zero), count: drawings.count)
        var strokes: [PopupStroke] = [], points: [SIMD2<Float>] = []
        // 由高到低一列一列排；格子之間留 6 px，縮小取樣時不會滲進隔壁。
        let gap = 6
        var x = gap, y = gap, row = 0
        for index in drawings.indices.sorted(by: { (-drawings[$0].pixels, $0) < (-drawings[$1].pixels, $1) }) {
            let art = drawings[index], h = art.pixels, w = Int((Float(h) * art.size.x / art.size.y).rounded(.up))
            if x + w + gap > Self.width { (x, y, row) = (gap, y + row + gap, 0) }
            let rect = SIMD4(Float(x), Float(y), Float(w), Float(h)) / SIMD4(Float(Self.width), Float(Self.height), Float(Self.width), Float(Self.height))
            cells[index] = Cell(rect: rect, frame: SIMD4(art.size.x, art.size.y, Float(strokes.count), Float(art.strokes.count)))
            for stroke in art.strokes {
                var moved = stroke
                if stroke.b.x == 3 { moved.a.x += Float(points.count) }
                strokes.append(moved)
            }
            points += art.points
            x += w + gap
            row = max(row, h)
        }
        assert(y + row + gap <= Self.height, "立體書的圖集放不下：\(y + row)")
        self.cells = cells
        self.strokes = strokes
        self.points = points
    }

    func size(_ art: PopupArt) -> SIMD2<Float> { SIMD2(cells[art.rawValue].frame.x, cells[art.rawValue].frame.y) }
}
