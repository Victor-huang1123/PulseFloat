import simd

/// 固定亂數種子的 SplitMix64：佈局每次都相同。
struct ChipRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func unit() -> Float {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Float((z ^ (z >> 31)) >> 40) / Float(1 << 24)
    }
    /// 含兩端的整數。
    mutating func int(_ range: ClosedRange<Int>) -> Int { range.lowerBound + min(range.count - 1, Int(unit() * Float(range.count))) }
}

/// 晶片佈局：在 CPU 上由固定種子產生一次。座標以軌道間距為單位，晶粒中心是原點，x 向右、y 朝觀者。
struct ChipLayout {
    static let halfWidth = 80, halfDepth = 33
    /// 時脈樹的水平層與垂直層（疊在四層訊號線上面）。
    static let clockHorizontal = 4, clockVertical = 5
    /// 時脈樹每一級的半長：水平、垂直交替。
    static let clockSpans: [Float] = [32, 16, 16, 8, 8]
    static let coreDepth = 26

    enum MacroKind: Int { case sram = 3, pll = 4, analog = 5, rom = 6 }
    struct Macro {
        var kind: MacroKind
        var x0: Int, y0: Int, x1: Int, y1: Int
        func contains(_ x: Int, _ y: Int, margin: Int = 0) -> Bool { x >= x0 - margin && x <= x1 + margin && y >= y0 - margin && y <= y1 + margin }
    }
    /// 時脈樹的一段；start 是由根節點算起的路徑長。
    struct ClockSegment {
        var from: SIMD2<Float>, to: SIMD2<Float>
        var level: Int
        var start: Float
        var length: Float { simd_distance(from, to) }
    }
    /// 時脈樹的分支點（底下是緩衝器）；level 等於級數時是葉節點。
    struct ClockTap {
        var at: SIMD2<Float>
        var level: Int
        var distance: Float
    }
    struct Cell { var x0: Float, x1: Float, row: Int, isFlop: Bool, isFiller: Bool, seed: Float }
    struct Strap { var x: Float, y0: Float, y1: Float }
    /// 一條可以重繞的線；candidates 之間以及與其他線都不重疊，換到哪一條都合法。
    struct Reroute {
        var net: Int
        var candidates: [ChipGrid.Search]
    }

    let macros: [Macro]
    /// 會隨音樂升降的每一棟，由遠到近。
    let buildings: [ChipBuilding]
    private(set) var clock: [ClockSegment] = []
    private(set) var taps: [ClockTap] = []
    private(set) var cells: [Cell] = []
    private(set) var straps: [Strap] = []
    private(set) var pads: [SIMD4<Float>] = []
    private(set) var routes: [ChipRoute] = []
    private(set) var reroutes: [Reroute] = []

    static var clockReach: Float { clockSpans.reduce(0, +) }

    init(seed: UInt64 = 0x5EED_C819) {
        var random = ChipRandom(seed: seed)
        macros = [
            Macro(kind: .sram, x0: -73, y0: -25, x1: -43, y1: -5),
            Macro(kind: .sram, x0: -44, y0: 10, x1: -21, y1: 25),
            Macro(kind: .pll, x0: -6, y0: -26, x1: 6, y1: -14),
            Macro(kind: .rom, x0: 18, y0: -26, x1: 34, y1: -13),
            Macro(kind: .analog, x0: 50, y0: -26, x1: 73, y1: -11),
            Macro(kind: .sram, x0: 38, y0: 5, x1: 71, y1: 25),
            Macro(kind: .analog, x0: -73, y0: 6, x1: -56, y1: 25),
        ]
        buildings = Self.buildings(around: macros)
        growClock()
        placePads()
        placeCells(&random)
        placeStraps()
        routeSignals(&random)
    }

    // MARK: 時脈樹

    private mutating func growClock() {
        var ends = [ClockTap(at: .zero, level: 0, distance: 0)]
        taps = ends
        var level = 0
        while level < Self.clockSpans.count {
            let span = Self.clockSpans[level], axis: SIMD2<Float> = level % 2 == 0 ? SIMD2(1, 0) : SIMD2(0, 1)
            var next: [ClockTap] = []
            for end in ends {
                for side: Float in [-1, 1] {
                    let tip = end.at + axis * span * side
                    clock.append(ClockSegment(from: end.at, to: tip, level: level, start: end.distance))
                    next.append(ClockTap(at: tip, level: level + 1, distance: end.distance + span))
                }
            }
            taps += next
            ends = next
            level += 1
        }
    }

    // MARK: 擺放

    private mutating func placePads() {
        var x: Float = -75
        while x <= 75 {
            for side: Float in [-1, 1] { pads.append(SIMD4(x, side * 29.4, 1.6, 1.35)) }
            x += 5
        }
        var y: Float = -25
        while y <= 25 {
            for side: Float in [-1, 1] { pads.append(SIMD4(side * 76.4, y, 1.35, 1.6)) }
            y += 5
        }
    }

    /// 標準元件列：高 2 軌，寬度是 0.4 的整數倍；巨集周圍留一軌空隙（halo）。
    private mutating func placeCells(_ random: inout ChipRandom) {
        let site: Float = 0.4
        var row = -Self.coreDepth
        while row < Self.coreDepth {
            var x = Float(-73)
            while x < 73 {
                if let macro = macros.first(where: { Float($0.x1) + 1 > x && Float($0.x0) - 1 <= x + 0.01 && $0.y1 + 1 > row && $0.y0 - 1 < row + 2 }) {
                    x = Float(macro.x1) + 1
                    continue
                }
                let pick = random.unit()
                let isFiller = pick > 0.88, isFlop = pick < 0.20
                var width = site * Float(isFlop ? 9 : isFiller ? random.int(1...4) : random.int(2...7))
                for macro in macros where macro.y1 + 1 > row && macro.y0 - 1 < row + 2 && Float(macro.x0) - 1 > x { width = min(width, Float(macro.x0) - 1 - x) }
                width = min(width, 73 - x)
                cells.append(Cell(x0: x, x1: x + width, row: row, isFlop: isFlop && width > 3.5, isFiller: isFiller || width < 0.7, seed: random.unit()))
                x += max(0.2, width)
            }
            row += 2
        }
    }

    /// 垂直的電源條（VDD、VSS 成對）走在第二層金屬，遇到巨集就斷開。
    private mutating func placeStraps() {
        var base = -77
        while base < 73 {
            for x in [base, base + 3] where abs(x) < 73 {
                var start: Int?
                var y = -Self.coreDepth
                while y <= Self.coreDepth + 1 {
                    let open = y <= Self.coreDepth && !macros.contains { $0.contains(x, y, margin: 1) }
                    if open, start == nil { start = y }
                    if !open, let from = start {
                        if y - from > 5 { straps.append(Strap(x: Float(x), y0: Float(from), y1: Float(y - 1))) }
                        start = nil
                    }
                    y += 1
                }
            }
            base += 16
        }
    }

    // MARK: 繞線

    static func column(_ x: Int) -> Int { x + halfWidth }
    static func track(_ y: Int) -> Int { y + halfDepth }

    private mutating func routeSignals(_ random: inout ChipRandom) {
        var grid = ChipGrid()
        let w = Self.halfWidth, d = Self.halfDepth, core = Self.coreDepth + 1
        grid.block(x: 0...(2 * w), y: 0...(d - core - 1), layers: 0...3)
        grid.block(x: 0...(2 * w), y: (d + core + 1)...(2 * d), layers: 0...3)
        grid.block(x: 0...5, y: 0...(2 * d), layers: 0...3)
        grid.block(x: (2 * w - 5)...(2 * w), y: 0...(2 * d), layers: 0...3)
        for macro in macros {
            grid.block(x: Self.column(macro.x0)...Self.column(macro.x1), y: Self.track(macro.y0)...Self.track(macro.y1), layers: 0...1, as: ChipGrid.macro)
        }
        for strap in straps {
            grid.block(x: Self.column(Int(strap.x))...Self.column(Int(strap.x)), y: Self.track(Int(strap.y0))...Self.track(Int(strap.y1)), layers: 1...1)
        }
        // 時脈樹的分支要一路打 via 到底下的緩衝器，訊號線不能經過。
        for tap in taps {
            let x = Self.column(Int(tap.at.x)), y = Self.track(Int(tap.at.y))
            grid.block(x: x...x, y: y...y, layers: 0...3)
        }
        var net = 1
        func pin(_ x: Int, _ y: Int) -> ChipNode { ChipNode(Self.column(x), Self.track(y), -1) }
        func isLogic(_ x: Int, _ y: Int) -> Bool { abs(x) < 72 && abs(y) < Self.coreDepth && !macros.contains { $0.contains(x, y, margin: 1) } }

        // 匯流排：接腳排在巨集邊緣，轉角一層套一層。
        let buses: [(x: Int, y: Int, toX: Int, toY: Int, bits: Int)] = [
            (-44, -23, -29, 6, 10), (-44, -11, -14, 14, 8), (-44, -18, -20, -2, 5),
            (-22, 12, -4, -11, 8), (-22, 20, 10, 6, 6), (39, 7, 24, -10, 8),
            (39, 16, 12, 2, 8), (19, -24, 10, 4, 8), (33, -21, 45, 2, 7),
            (51, -24, 41, -3, 6), (51, -16, 28, 3, 5), (-57, 9, -48, 0, 7), (-57, 18, -51, 2, 5),
        ]
        for bus in buses {
            let nested = (bus.toX - bus.x).signum() * (bus.toY - bus.y).signum()
            var bit = 0
            while bit < bus.bits {
                let from = pin(bus.x, bus.y + bit), to = pin(bus.toX - nested * bit, bus.toY)
                if let path = grid.pattern(from: from, to: to, horizontal: 2, net: net) {
                    grid.claim(path, net: net)
                    routes.append(ChipRoute(net: net, path: path))
                    net += 1
                }
                bit += 1
            }
        }
        // IO：由 pad 內側往核心走。
        for pad in pads where abs(pad.y) > 29 && abs(pad.x) < 72 {
            let side = pad.y > 0 ? 1 : -1, x = Int(pad.x)
            let from = pin(x, side * core), to = pin(x + random.int(-11...11), side * random.int(3...22))
            guard isLogic(to.x - w, to.y - d), let path = grid.pattern(from: from, to: to, horizontal: 2, net: net) else { continue }
            grid.claim(path, net: net)
            routes.append(ChipRoute(net: net, path: path))
            net += 1
        }
        routeCandidates(&grid, &random, &net)
        // 元件之間的短線填滿下兩層。
        var tries = 0
        while tries < 900, net < 420 {
            tries += 1
            let x = random.int(-71...71), y = random.int(-25...25)
            let toX = x + random.int(-15...15), toY = y + random.int(-9...9)
            guard isLogic(x, y), isLogic(toX, toY), abs(toX - x) + abs(toY - y) > 3 else { continue }
            guard let path = grid.pattern(from: pin(x, y), to: pin(toX, toY), horizontal: 0, net: net) else { continue }
            grid.claim(path, net: net)
            routes.append(ChipRoute(net: net, path: path))
            net += 1
        }
    }

    /// 可重繞的線：依序搜尋三條路，每一條都把前面的候選當成障礙，所以彼此不重疊、輪流使用都合法。
    private mutating func routeCandidates(_ grid: inout ChipGrid, _ random: inout ChipRandom, _ net: inout Int) {
        var tries = 0
        while tries < 700, reroutes.count < 24 {
            tries += 1
            // 分區輪流取樣，整塊晶片都有。
            let zone = reroutes.count % 6
            let x = -52 + zone * 18 + random.int(0...14), y = random.int(-22...23)
            let toX = x + random.int(9...22) * (random.unit() < 0.5 ? -1 : 1), toY = y + random.int(6...17) * (random.unit() < 0.5 ? -1 : 1)
            guard abs(toX) < 60, abs(toY) < 25, !macros.contains(where: { $0.contains(x, y, margin: 1) || $0.contains(toX, toY, margin: 1) }) else { continue }
            let from = ChipNode(Self.column(x), Self.track(y), -1), to = ChipNode(Self.column(toX), Self.track(toY), -1)
            var trial = grid
            var found: [ChipGrid.Search] = []
            while found.count < 3 {
                // 接腳正上方的那一格三條候選共用，搜尋時先讓出來。
                var view = trial
                for end in [from, to] { view.block(x: end.x...end.x, y: end.y...end.y, layers: 0...3, as: grid.owner[ChipGrid.index(end.x, end.y, 2)]) }
                guard let search = view.search(from: from, to: to, horizontal: 2, margin: 9, net: net), search.reach < 60 else { break }
                found.append(search)
                trial.claim(search.path, net: net)
            }
            guard found.count == 3 else { continue }
            grid = trial
            for (i, search) in found.enumerated() { routes.append(ChipRoute(net: net, alternative: i, path: search.path)) }
            reroutes.append(Reroute(net: net, candidates: found))
            net += 1
        }
    }
}
