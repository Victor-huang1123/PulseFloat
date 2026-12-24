import simd

/// 晶片上會隨音樂升降的一棟：一個巨集，或標準元件列的一小區。
struct ChipBuilding: Equatable {
    /// 左後角與右前角。
    var rect: SIMD4<Float>
    /// 巨集的種類；元件區是 nil。
    var macro: ChipLayout.MacroKind?
    /// 對應的頻段範圍 0...1（低頻在左）。
    var band: SIMD2<Float>
    /// 離觀者多遠 0...1。
    var away: Float
    /// 離根節點的距離 0...1（爆點的波前由中央往外）。
    var reach: Float

    /// 靜止時的高度：巨集本來就是一塊板子，元件區貼著矽面。
    var ground: Float { macro == nil ? 0 : 0.9 }
    /// 在配色裡的位置 0...1。
    var hue: Float { min(1, max(0, ((rect.x + rect.z) * 0.5 + 58) / 116)) }
}

extension ChipLayout {
    /// 元件區的寬與深；相鄰兩區之間留 `street`。
    private static let district = SIMD2<Float>(8, 4), street: Float = 0.5

    /// 把巨集之外的元件列切成整齊的小區，連同巨集由遠到近排好（近的蓋住遠的）。
    static func buildings(around macros: [Macro]) -> [ChipBuilding] {
        var made = macros.map { building(SIMD4(Float($0.x0), Float($0.y0), Float($0.x1), Float($0.y1)), macro: $0.kind) }
        var y = Float(-coreDepth), row = 0
        while y < Float(coreDepth) {
            let end = y + district.y
            let walls = macros.filter { Float($0.y1) + 1 > y && Float($0.y0) - 1 < end }.map { SIMD2(Float($0.x0) - 1, Float($0.x1) + 1) }.sorted { $0.x < $1.x }
            var x: Float = -72
            for wall in walls + [SIMD2(72, 72)] {
                // 兩個巨集之間的空地等分成接近標準寬度的幾區。
                let room = wall.x - x, count = max(1, (room / district.x).rounded()), width = room / count
                var i: Float = 0
                while room > 3, i < count {
                    let left = x + width * i
                    made.append(building(SIMD4(left + street / 2, y + street / 2, left + width - street / 2, end - street / 2), row: row))
                    i += 1
                }
                x = max(x, wall.y)
            }
            y = end
            row += 1
        }
        return made.sorted { $0.rect.w < $1.rect.w }
    }

    private static func building(_ rect: SIMD4<Float>, macro: MacroKind? = nil, row: Int = 0) -> ChipBuilding {
        let centre = SIMD2(rect.x + rect.z, rect.y + rect.w) * 0.5, half = (rect.z - rect.x) * 0.5
        func at(_ x: Float) -> Float { min(1, max(0, (x + 60) / 120)) }
        // 同一欄的每一區各聽一小段頻率，整欄合起來剛好是這一欄的範圍。
        let shift = macro == nil ? (Float((row * 5) % 13) / 12 - 0.5) * half * 1.5 : 0, reach = macro == nil ? half * 0.4 : half * 0.8
        return ChipBuilding(rect: rect, macro: macro, band: SIMD2(at(centre.x + shift - reach), at(centre.x + shift + reach)),
                            away: min(1, max(0, (Float(coreDepth) - centre.y) / Float(2 * coreDepth))), reach: min(1, simd_length(centre * SIMD2(1, 1.5)) / 94))
    }
}

/// 晶片這座小城現在的樣子：每一棟跟著自己的頻段平滑升降、發光。
struct ChipCity {
    let buildings: [ChipBuilding]
    /// 每一棟的高度比例 0...1。
    private(set) var levels: [Float]
    /// 還沒平滑完的目標；兩段低通讓起步與落地都沒有折角。
    private var targets: [Float]
    /// 這個頻段最近一兩秒的平均：高過平均就多升一點，持續的聲音才不會讓整座城停住不動。
    private var usual: [Float]

    init(buildings: [ChipBuilding]) {
        self.buildings = buildings
        levels = [Float](repeating: 0, count: buildings.count)
        targets = levels
        usual = levels
    }

    var isStill: Bool {
        var i = 0
        while i < levels.count {
            if levels[i] != 0 || targets[i] != 0 || usual[i] != 0 { return false }
            i += 1
        }
        return true
    }

    mutating func update(bands: [Float], dt: Float) {
        guard bands.count > 1 else { return }
        var i = 0
        while i < buildings.count {
            let building = buildings[i], last = Float(bands.count - 1)
            let first = Int(building.band.x * last), end = min(bands.count - 1, Int((building.band.y * last).rounded(.up)))
            var sum: Float = 0, k = first
            while k <= end { sum += bands[k]; k += 1 }
            // 前排先升起，能量越大越往後排延伸。
            let level = sum / Float(end - first + 1)
            usual[i] = approach(usual[i], level, dt: dt, attack: 1.0, release: 0.32, snap: 0.003)
            let wanted = min(1, max(0, (level * 1.3 - 0.50 * building.away - 0.05) * 0.60 + (level - usual[i]) * 2.4))
            targets[i] = approach(targets[i], wanted, dt: dt, attack: 0.030, release: 0.13)
            levels[i] = approach(levels[i], targets[i], dt: dt, attack: 0.030, release: 0.11)
            i += 1
        }
    }

    /// 寫出每一棟的屋頂：x 高度、y 亮度。`low`、`high` 是第一層與第三層金屬現在的高度：屋頂永遠在它們底下。
    func fill(_ roofs: inout [SIMD4<Float>], low: Float, high: Float, scene: ChipDrop) {
        var i = 0
        while i < buildings.count {
            let building = buildings[i], surge = scene.surge(reach: building.reach)
            let level = 1 - (1 - levels[i] * scene.supply) * (1 - surge)
            let ground = building.ground, top = building.macro == nil ? low - 0.35 : high - 0.7
            roofs[i] = SIMD4(ground + max(0, top - ground) * level, level, 0, 0)
            i += 1
        }
    }
}
