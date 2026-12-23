import Foundation
import simd

/// 隧道的 CPU 狀態：飛行距離、每一環的頻譜、小鼓撥動的面板、視野彈簧與星芒。
///
/// 每一環在出口出現時記下當時的頻譜，之後跟著牆面衝向鏡頭；離鏡頭越近，越多地混入「現在」的頻譜，
/// 所以眼前的牆與聲音同步，遠處則是剛剛進來的音樂。
struct TunnelMotion {
    /// 半邊周長的頻道數（左右對稱，共兩倍）。
    static let lanes = 16
    /// 同時看得到的環數（含鏡頭後面正要離開的一環）。
    static let rows = 24
    /// 一環的長度；出口距離。單位是隧道半高。
    static let rowLength: Float = 0.62
    static let exit: Float = 11
    /// 面板最大凸起。
    static let relief: Float = 0.30
    static let streakCount = 40

    /// 飛行距離（Double：播放數小時後相位仍然精確）。
    private(set) var travel = 23.0
    private(set) var speed: Float = 0
    /// 躍遷與張力（`TunnelDrop`）；平常都是 0。
    var warp: Float = 0, hush: Float = 0
    /// 躍遷時一幀飛過的距離，給 shader 當作快門的模糊。
    private(set) var blur: Float = 0
    /// 靜止 0...演奏 1。
    private(set) var presence: Float = 0
    /// 視野推近量（彈簧，會略為回彈到負值）。
    private(set) var punch: Float = 0
    private var punchSpeed: Float = 0
    /// 給 shader 的面板：x 凸起高度、y 亮度；[環][右、左][頻道]。
    private(set) var cells = [SIMD2<Float>](repeating: .zero, count: rows * 2 * lanes)
    /// 星芒：截面位置 xy、深度、亮度；亮度 0 是空位。
    private(set) var streaks = [SIMD4<Float>](repeating: .zero, count: streakCount)
    private(set) var streaksAlive = false

    private var live = [Float](repeating: 0, count: lanes)
    /// 以環號取餘數的環形歷史。
    private var history = [Float](repeating: 0, count: rows * lanes)
    private var nudge = [Float](repeating: 0, count: rows * 2 * lanes)
    private var nudgesAlive = false
    private var newestRow = 0
    private var nextStreak = 0
    private var hitCount = 0

    init() {
        // 還沒有音樂時牆面也有平緩的起伏，靜止畫面與縮圖才完整。
        newestRow = Int(((travel + Double(Self.exit)) / Double(Self.rowLength)).rounded(.down)) + 1
        var row = newestRow - Self.rows + 1
        while row <= newestRow {
            write(row: row)
            row += 1
        }
        rebuildCells()
    }

    var isAtRest: Bool { speed == 0 && presence == 0 && punch == 0 && punchSpeed == 0 && !streaksAlive && !nudgesAlive }

    /// 最近一環的相位（鏡頭在這一環裡走了多遠）。
    var phase: Float { Float(travel - (travel / Double(Self.rowLength)).rounded(.down) * Double(Self.rowLength)) }

    /// 最近一環的環號，只用來決定每塊面板固定的亂數（4096 環內不重複）。
    var rowSeed: Float { Float((travel / Double(Self.rowLength)).rounded(.down).truncatingRemainder(dividingBy: 4096)) }

    mutating func update(values: [Float], beat: BeatField, amount: Float) {
        let dt = beat.dt, active = beat.activity
        presence = approach(presence, active > 0.02 ? 1 : 0, dt: dt, attack: 0.25, release: 0.4, snap: 0.002)
        let cruise = active * (1.5 + 3.4 * beat.energy)
        speed = approach(speed, cruise, dt: dt, attack: 0.45, release: 0.40, snap: 0.01)
        // 每一下大鼓都往前竄一小步。
        let forward = speed + beat.kick * beat.kick * 7 * amount * min(1, speed)
        if warp > 0 || hush > 0 {
            // 張力讓飛行慢下來，躍遷衝到平常的五倍以上；速度是 warp 的函數，減速完自然接回平常。
            let rush = warp * warp * 24 * min(1.25, 0.6 + 0.4 * amount)
            travel += Double((forward * (1 - 0.72 * hush) + rush) * dt)
            blur = rush * dt * 0.9
        } else {
            travel += Double(forward * dt)
            blur = 0
        }

        var sum: Float = 0, mean: Float = 0
        var lane = 0
        while lane < Self.lanes {
            mean += BeatField.resample(values, lane, of: Self.lanes) / Float(Self.lanes)
            lane += 1
        }
        lane = 0
        while lane < Self.lanes {
            // 拉開頻段之間的差距，牆面才有高低，不是整圈一起動。
            let raw = BeatField.resample(values, lane, of: Self.lanes)
            let target = BeatField.unit(raw * 0.75 + (raw - mean) * 1.3 + 0.06) * min(1, active * 4)
            live[lane] = approach(live[lane], target, dt: dt, attack: 0.018, release: 0.13, snap: 0.002)
            sum += live[lane]
            lane += 1
        }
        // 靜音時不再記錄，牆上留著最後聽到的地形。
        if sum > 0 || active > 0.02 { recordRows() }
        updatePunch(beat, amount: amount)
        updateNudges(beat, amount: amount)
        updateStreaks(beat, amount: amount)
        rebuildCells()
    }

    // MARK: 歷史

    private static func wrap(_ row: Int) -> Int { ((row % rows) + rows) % rows }

    /// 固定的淺浮雕（環號與頻道的純函數），讓沒有聲音的面板也有層次。
    private static func idle(row: Int, lane: Int) -> Float {
        let a = sin(Float(row % 4096) * 0.83 + Float(lane) * 0.55), b = sin(Float(row % 4096) * 0.37 - Float(lane) * 1.31)
        let wave = 0.5 + 0.25 * (a + b)
        return 0.20 + 0.60 * wave * wave
    }

    private static func variation(row: Int, lane: Int, side: Int) -> Float {
        var bits = UInt32(truncatingIfNeeded: row &* 73_856_093 ^ (lane + side * 37) &* 19_349_663)
        bits = (bits ^ (bits >> 15)) &* 0x2c1b_3c6d
        bits ^= bits >> 12
        return Float(bits & 0xffff) / 65_535
    }

    private mutating func write(row: Int) {
        let base = Self.wrap(row) * Self.lanes
        var lane = 0
        while lane < Self.lanes {
            history[base + lane] = max(live[lane], Self.idle(row: row, lane: lane))
            lane += 1
        }
    }

    private mutating func recordRows() {
        let wanted = Int(((travel + Double(Self.exit)) / Double(Self.rowLength)).rounded(.down)) + 1
        while newestRow < wanted {
            newestRow += 1
            write(row: newestRow)
        }
        // 還在出口霧裡的一環持續記住最大的聲音，短促的鼓點也會留下一圈。
        let base = Self.wrap(newestRow) * Self.lanes
        var lane = 0
        while lane < Self.lanes {
            history[base + lane] = max(history[base + lane], live[lane])
            lane += 1
        }
    }

    private mutating func rebuildCells() {
        let first = Int((travel / Double(Self.rowLength)).rounded(.down))
        let offset = phase
        // 靜止時地形留在原地但壓低、變暗。
        let rest = 0.72 + 0.28 * presence
        var row = 0
        while row < Self.rows {
            let z = Float(row) * Self.rowLength - offset
            let now = 0.62 * (1 - min(1, max(0, (z - 1.5) / 6)))
            let source = Self.wrap(first + row) * Self.lanes
            var side = 0
            while side < 2 {
                let base = (row * 2 + side) * Self.lanes, nudgeBase = (Self.wrap(first + row) * 2 + side) * Self.lanes
                var lane = 0
                while lane < Self.lanes {
                    let past = history[source + lane]
                    // 每塊面板固定的個性：同一條頻道上也有高有低。
                    let vary = 0.72 + 0.42 * Self.variation(row: first + row, lane: lane, side: side)
                    var level = (past * (1 - now * presence) + live[lane] * now * presence) * rest * vary
                    // 躍遷太快，一格一格的面板會閃：整條頻道連成一道與聲音同步的光軌。
                    if warp > 0 { level += ((0.30 + 0.62 * live[lane]) * (lane % 2 == 0 ? 1 : 0.8) - level) * min(1, warp * 1.5) }
                    let push = nudge[nudgeBase + lane]
                    let height = min(1, max(0.02, level * level * (1.5 - 0.5 * level) + push * 0.45)) * Self.relief
                    cells[base + lane] = SIMD2(height, min(1.4, level * level * 1.05 + push * 1.2))
                    lane += 1
                }
                side += 1
            }
            row += 1
        }
    }

    // MARK: 鼓點

    private mutating func updatePunch(_ beat: BeatField, amount: Float) {
        if let hit = beat.kickHit {
            // 打下的那一幀就先推近一步，其餘由彈簧完成。
            let force = hit.strength * hit.strength * amount
            punch += 0.035 * force
            punchSpeed += 1.5 * force
        }
        let steps = 4, h = beat.dt / Float(steps)
        var i = 0
        while i < steps {
            punchSpeed += (-420 * punch - 19 * punchSpeed) * h
            punch += punchSpeed * h
            i += 1
        }
        punch = min(0.16, max(-0.08, punch))
        if beat.kickHit == nil, abs(punch) < 2e-4, abs(punchSpeed) < 5e-3 { punch = 0; punchSpeed = 0 }
    }

    /// 面板錯位：強的高頻打擊推出幾塊牆上的面板並閃一下。
    private mutating func updateNudges(_ beat: BeatField, amount: Float) {
        if nudgesAlive {
            let fade = exp(-beat.dt / 0.075)
            var alive = false, i = 0
            while i < nudge.count {
                if nudge[i] > 0 {
                    nudge[i] *= fade
                    if nudge[i] < 0.01 { nudge[i] = 0 } else { alive = true }
                }
                i += 1
            }
            nudgesAlive = alive
        }
        guard let hit = beat.snapHit, hit.strength > 0.3 else { return }
        hitCount &+= 1
        let first = Int((travel / Double(Self.rowLength)).rounded(.down))
        let count = 2 + Int(hit.strength * 7)
        var i = 0
        while i < count {
            let row = Self.wrap(first + 2 + Int(noise(i, 0) * 6)), side = i % 2
            // 高頻打擊落在牆的上半部。
            let lane = min(Self.lanes - 1, Int((0.35 + 0.65 * noise(i, 1)) * Float(Self.lanes)))
            let index = (row * 2 + side) * Self.lanes + lane
            nudge[index] = max(nudge[index], hit.strength * min(1.2, amount))
            i += 1
        }
        nudgesAlive = true
    }

    private mutating func updateStreaks(_ beat: BeatField, amount: Float) {
        var alive = false, i = 0
        while i < streaks.count {
            if streaks[i].w > 0 {
                streaks[i].z -= (9 + speed) * beat.dt
                if streaks[i].z < 0.5 { streaks[i] = .zero } else { alive = true }
            }
            i += 1
        }
        if let hit = beat.snapHit {
            let count = 2 + Int(hit.strength * 5 * amount)
            i = 0
            while i < count {
                // 落在截面中央與牆之間的一圈，不會直接打在畫面中心。
                let angle = (Float(i) + 0.8 * noise(i, 2)) / Float(count) * 2 * .pi + hit.seed * 6.283
                let radius = 0.34 + 0.24 * noise(i, 3)
                streaks[nextStreak] = SIMD4(cos(angle) * radius * 2.2, sin(angle) * radius, 2.4 + 2.6 * noise(i, 4),
                                            (0.5 + 0.5 * hit.strength) * min(1, 0.7 + 0.3 * amount))
                nextStreak = (nextStreak + 1) % streaks.count
                i += 1
            }
            alive = true
        }
        streaksAlive = alive
    }

    /// 這一次打擊、第 index 件東西的固定亂數 0...1。
    private func noise(_ index: Int, _ salt: Int) -> Float {
        let value = sin(Double(hitCount % 4096) * 12.9898 + Double(index) * 78.233 + Double(salt) * 37.719) * 43_758.5453
        return Float(value - value.rounded(.down))
    }

    // MARK: 路徑

    /// 以三次多項式逼近前方的彎道：`C(z) = z²(a + b z)`，在一半與出口的位置精確。
    func bend() -> SIMD4<Float> {
        func offset(_ z: Double) -> SIMD2<Double> {
            func wave(_ amplitude: Double, _ rate: Double, _ shift: Double) -> Double {
                let at = travel * rate + shift
                return amplitude * (sin(at + z * rate) - sin(at) - z * rate * cos(at))
            }
            return SIMD2(wave(1.75, 0.15, 0) + wave(0.40, 0.093, 1.7), wave(0.95, 0.121, 0.6))
        }
        let far = Double(Self.exit), half = far / 2
        let c1 = offset(half) / (half * half), c2 = offset(far) / (far * far)
        let b = (c2 - c1) / half, a = c1 - b * half
        return SIMD4(Float(a.x), Float(a.y), Float(b.x), Float(b.y))
    }

    /// 視線慢慢飄移，消失點不會永遠釘在正中央。
    func gaze() -> SIMD2<Float> {
        SIMD2(Float(0.40 * sin(travel * 0.047 + 2.6)), Float(0.09 * sin(travel * 0.061 + 0.4)))
    }
}
