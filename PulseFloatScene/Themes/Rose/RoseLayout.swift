import Foundation
import simd

/// 花窗的作圖尺寸與每一片玻璃的資料。世界座標：畫面高 1、原點在視窗中央、y 向下。
/// 形狀本身由 `RoseBakeShaders` 用同樣的常數以距離場畫出；這裡只需要每片的編號、中心與外接半徑。
enum RoseLayout {
    /// 完整構圖的寬高比（804×310）；更寬或更高的視窗置中留白。
    static let aspect: Float = 2.594
    static let roseY: Float = -0.030
    static let roseRadius: Float = 0.425
    /// 尖拱窗：每側四扇，由內往外階梯式降低。
    static let lancetX: Float = 0.550
    static let lancetPitch: Float = 0.176
    static let lancetHalf: Float = 0.071
    static let lancetApex: Float = -0.335
    static let lancetStep: Float = 0.122
    static let lancetBottom: Float = 0.372
    /// 菱形玻璃的寬與高。
    static let quarry = SIMD2<Float>(0.071, 0.104)
    static let medallion: Float = 0.051

    /// 玻璃編號的起點；與著色器共用。
    static let petals = 7, quatrefoils = 79, circles = 139, outers = 151, eyelets = 247, spandrels = 271, lancets = 279
    static let lancetSlots = 85
    static let idCount = lancets + 8 * lancetSlots

    /// 一片玻璃。`role` 是顏色的角色（`RoseTones`），`frequency` 是它聽的頻率位置。
    struct Piece {
        var id = 0
        var center = SIMD2<Float>.zero
        var radius: Float = 0
        var role = 0
        var frequency: Float = 0
        /// 離玫瑰中心的距離（玫瑰半徑為 1）：光波、起飛與落定的先後都看它。
        var reach: Float = 0
        /// 尖拱窗裡的高度 0（底）...1（尖）；玫瑰窗的玻璃是 -1。
        var height: Float = -1
        /// 靜止時月光的亮度。
        var moon: Float = 1
        var seed: Float = 0
        /// 爆開後停在空中的位置（投影後）與深度。
        var target = SIMD2<Float>.zero
        var depth: Float = 0
        var spin: Float = 0
    }

    /// 全部玻璃，依爆開後的深度由遠到近排好（碎片直接照順序疊）。
    static let pieces: [Piece] = make().sorted { $0.depth < $1.depth }

    static func hash(_ value: Int, _ salt: Int) -> Float {
        var x = UInt64(bitPattern: Int64(value &* 7919 &+ salt &* 104_729 &+ 1))
        x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
        x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
        return Float((x ^ (x >> 31)) >> 40) / Float(1 << 24)
    }

    static func apex(_ index: Int) -> Float { lancetApex + lancetStep * Float(index) }

    private static func make() -> [Piece] {
        var all: [Piece] = []
        addRose(&all)
        addLancets(&all)
        return all.map(finished)
    }

    /// 玫瑰窗上的一片：angle 由正上方順時針（弧度），半徑以玫瑰半徑為 1。
    private static func rose(_ id: Int, _ angle: Float, _ r: Float, side: Float = 0, radius: Float, role: Int, _ low: Float, _ high: Float) -> Piece {
        let axis = SIMD2(sin(angle), -cos(angle)), across = SIMD2(cos(angle), sin(angle))
        let p = axis * r + across * side
        var piece = Piece(id: id, center: SIMD2(0, roseY) + p * roseRadius, radius: radius * roseRadius, role: role)
        // 同一圈的玻璃聽相鄰的頻段，左右對稱，整圈不會同時亮成一片。
        let turn = abs(atan2(p.x, -p.y)) / Float.pi
        let weave = 0.5 + 0.5 * cos(turn * Float.pi * 6)
        piece.frequency = low + (high - low) * weave
        return piece
    }

    private static func addRose(_ all: inout [Piece]) {
        let sector = Float.pi / 6
        all.append(rose(0, 0, 0, radius: 0.08, role: 3, 0, 0.02))
        for i in 0..<6 {
            all.append(rose(1 + i, (Float(i) + 0.5) * sector * 2, 0.106, radius: 0.10, role: i % 2 == 0 ? 5 : 4, 0.0, 0.05))
        }
        for k in 0..<12 {
            let a = Float(k) * sector, id = petals + k * 6, odd = k % 2
            all.append(rose(id, a, 0.27, radius: 0.10, role: odd == 0 ? 0 : 1, 0.04, 0.14))
            for s in 0..<2 {
                let side: Float = s == 0 ? -1 : 1
                all.append(rose(id + 1 + s, a, 0.385, side: side * 0.045, radius: 0.085, role: odd == 0 ? 1 : 0, 0.10, 0.24))
                all.append(rose(id + 4 + s, a, 0.505, side: side * 0.068, radius: 0.105, role: odd == 0 ? 0 : 2, 0.18, 0.34))
            }
            all.append(rose(id + 3, a, 0.475, radius: 0.066, role: odd == 0 ? 6 : 5, 0.16, 0.30))
        }
        for k in 0..<12 {
            let a = (Float(k) + 0.5) * sector, id = quatrefoils + k * 5
            all.append(rose(id, a, 0.640, radius: 0.034, role: 3, 0.30, 0.44))
            let offsets: [SIMD2<Float>] = [SIMD2(0.055, 0), SIMD2(0, 0.055), SIMD2(-0.055, 0), SIMD2(0, -0.055)]
            for j in 0..<4 {
                all.append(rose(id + 1 + j, a, 0.640 + offsets[j].y, side: offsets[j].x, radius: 0.056, role: 5, 0.34, 0.52))
            }
            all.append(rose(circles + k, Float(k) * sector, 0.655, radius: 0.050, role: 6, 0.40, 0.54))
        }
        for k in 0..<24 {
            let a = (Float(k) + 0.5) * sector / 2, id = outers + k * 4, odd = k % 2
            all.append(rose(id, a, 0.856, radius: 0.052, role: odd == 0 ? 3 : 2, 0.58, 0.80))
            all.append(rose(id + 1, a, 0.776, radius: 0.092, role: odd == 0 ? 4 : 1, 0.52, 0.72))
            for s in 0..<2 {
                let side: Float = s == 0 ? -1 : 1
                all.append(rose(id + 2 + s, a, 0.870, side: side * 0.055, radius: 0.090, role: odd == 0 ? 0 : 1, 0.62, 0.90))
            }
            all.append(rose(eyelets + k, Float(k) * sector / 2, 0.950, radius: 0.030, role: 6, 0.84, 1.0))
        }
    }

    private static func addLancets(_ all: inout [Piece]) {
        for half in 0..<2 {
            let side: Float = half == 0 ? -1 : 1
            // 玫瑰與第一扇尖拱之間的三角窗。
            let anchor = SIMD2<Float>(side * 0.394, 0.322)
            all.append(plain(spandrels + half * 4, anchor, 0.034, 6, 0.1))
            all.append(plain(spandrels + half * 4 + 1, anchor + SIMD2(side * 0.022, -0.110), 0.150, 0, 0.3))
            all.append(plain(spandrels + half * 4 + 2, anchor + SIMD2(-side * 0.075, 0.020), 0.110, 1, 0.1))
            all.append(plain(spandrels + half * 4 + 3, anchor + SIMD2(side * 0.030, 0.028), 0.060, 4, 0.1))
            for k in 0..<4 {
                let order = half == 0 ? 3 - k : 4 + k
                addLancet(&all, x: side * (lancetX + lancetPitch * Float(k)), top: apex(k), first: lancets + order * lancetSlots, order: order)
            }
        }
    }

    private static func plain(_ id: Int, _ center: SIMD2<Float>, _ radius: Float, _ role: Int, _ frequency: Float) -> Piece {
        Piece(id: id, center: center, radius: radius, role: role, frequency: frequency)
    }

    private static func addLancet(_ all: inout [Piece], x: Float, top: Float, first: Int, order: Int) {
        let length = lancetBottom - top
        let middle = (top + 0.1247 + lancetBottom) / 2
        func add(_ slot: Int, _ center: SIMD2<Float>, _ radius: Float, _ role: Int) {
            var piece = plain(first + slot, center, radius, role, (center.x / 1.147 + 1) / 2)
            piece.height = (lancetBottom - center.y) / length
            all.append(piece)
        }
        add(0, SIMD2(x, middle), 0.030, order % 2 == 0 ? 6 : 3)
        for j in 0..<4 {
            let a = Float(j) * Float.pi / 2
            add(1 + j, SIMD2(x + sin(a) * 0.037, middle - cos(a) * 0.037), 0.042, j % 2 == 0 ? 5 : 4)
        }
        let rows = Int(2 * length / quarry.y) + 2
        for e in -1...min(14, rows) {
            for c in -2...2 where (c + e) % 2 != 0 {
                let p = SIMD2(Float(c) * 0.5 * quarry.x, Float(e) * 0.5 * quarry.y)
                let y = lancetBottom - p.y
                // 完全落在拱外或被圓章蓋住的格子沒有玻璃。
                let spring = top + 0.1247
                let arch = y < spring ? simd_length(SIMD2(abs(p.x) + lancetHalf, y - spring)) - 2 * lancetHalf : abs(p.x) - lancetHalf
                if arch > 0.034 || y > lancetBottom + 0.045 || simd_length(SIMD2(p.x, y - middle)) < 0.012 { continue }
                let tone = [0, 1, 2, 0, 4, 1][(e + 6 + abs(c) * 2 + order) % 6]
                add(5 + (e + 1) * 5 + c + 2, SIMD2(x + p.x, y), 0.056, tone)
            }
        }
    }

    /// 平滑地限制在 ±limit 裡；中段不壓縮。
    private static func bounded(_ x: Float, _ limit: Float) -> Float { x / pow(1 + pow(abs(x) / limit, 5), 0.2) }

    /// 補上由位置決定的欄位：月光、先後順序與爆開後的落點。
    private static func finished(_ base: Piece) -> Piece {
        var piece = base
        let away = piece.center - SIMD2(0, roseY)
        piece.reach = simd_length(away) / roseRadius
        piece.seed = hash(piece.id, 1)
        // 月光從右上方斜斜照進來，只有一道。
        let beam = (piece.center.x * 0.80 + piece.center.y * 0.60) + 0.02
        piece.moon = 0.62 + 0.95 * exp(-beam * beam / 0.045) + 0.28 * (piece.seed - 0.5)
        let a = hash(piece.id, 2), b = hash(piece.id, 3), c = hash(piece.id, 4), d = hash(piece.id, 5)
        var goal: SIMD2<Float>
        if piece.reach < 1.02 {
            goal = SIMD2(away.x * (1.9 + 1.5 * a), away.y * (1.25 + 0.7 * b)) + SIMD2((c - 0.5) * 0.34, (d - 0.5) * 0.26)
        } else {
            goal = SIMD2(piece.center.x * (1.04 + 0.22 * a), piece.center.y * 0.7 - 0.12) + SIMD2((c - 0.5) * 0.20, (d - 0.5) * 0.66)
        }
        // 一半依照飛出的方向、一半平均散開，停在空中時才會鋪滿整個視窗。
        let even = SIMD2((hash(piece.id, 10) - 0.5) * 2.4, (hash(piece.id, 12) - 0.5) * 0.92)
        goal += (even - goal) * (piece.reach < 1.02 ? 0.45 : 0.10)
        piece.target = SIMD2(bounded(goal.x, 1.20), bounded(goal.y, 0.43))
        piece.depth = -0.35 + 1.45 * pow(hash(piece.id, 6), 2.0)
        // 停住時多半面向觀眾（才看得出玻璃的形狀），途中多翻一圈。
        let sign: Float = hash(piece.id, 7) < 0.5 ? -1 : 1
        piece.spin = sign * ((hash(piece.id, 13) < 0.6 ? 2 * Float.pi : 0) + 0.25 + 0.95 * hash(piece.id, 8))
        return piece
    }
}
