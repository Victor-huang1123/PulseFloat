import PulseFloatCore
import simd

/// 一塊小板在空間裡的樣子（與 MSL 的 `LedTile` 逐位元相同）：三個軸、位置；w 依序是不透明度、裂縫、閃光、保留。
struct LedTile: BitwiseCopyable {
    var x = SIMD4<Float>(1, 0, 0, 1), y = SIMD4<Float>(0, 1, 0, 0), z = SIMD4<Float>(0, 0, 1, 0), at = SIMD4<Float>.zero
}

/// 爆點的舞台演出，全部只用燈。張力：燈由外往內一圈一圈熄掉，最後剩中央一顆在發抖。
/// 爆點：那一顆炸開，方形震波往外跑，整面牆跟著裂成小板翻飛、排成旋轉的隧道，鏡頭從一塊塊發光的燈板之間穿過，
/// 最後由中央往外一塊接一塊折回平的點陣。
struct LedShow {
    private(set) var tense: Float = 0
    private(set) var age: Float = -1
    /// 每塊板有兩份：飛出去時一塊分成兩塊，隧道才夠密；回來時再疊成一塊。後半是第二份。
    private(set) var tiles: [LedTile] = []
    /// 每塊板離開牆面多少 0...1。
    private(set) var away: [Float] = []
    /// 至少有一塊板離開了牆面；全部到位時整面牆就照平常畫。
    private(set) var isApart = false
    /// 由遠到近的順序。
    private(set) var order: [Int] = []
    private var power: Float = 1, side: Float = 1, tremble: Float = 0

    static let end: Float = 2.3
    var isFilming: Bool { age >= 0 }
    /// 炸開那一下的強光與飛行中較濃的光暈。
    var glare: Float { isFilming ? 0.55 * power * exp(-age / 0.10) + 0.14 * Self.smooth(age / 0.4) * (1 - Self.smooth((age - 1.7) / 0.5)) : 0 }
    /// 飛行中的畫面在視窗邊緣淡出多少。
    var vignette: Float { isFilming ? Self.smooth((age - 0.13) / 0.2) * (1 - Self.smooth((age - 1.75) / 0.4)) : 0 }
    /// 牆還完整的時候才跟著視窗晃。
    var steady: Float { isFilming ? max(1 - Self.smooth(age / 0.12), Self.smooth((age - 2.2) / 0.1)) : 1 }
    var isActive: Bool { isFilming || tense > 0 }

    mutating func update(_ beat: BeatField) {
        let isPlaying = beat.drop.strength > 0 && beat.drop.age < Self.end
        if beat.dropHit != nil { (power, side) = (0.6 + 0.4 * beat.drop.strength, beat.drop.seed < 0.5 ? -1 : 1) }
        tense = isPlaying ? 0 : approach(tense, beat.tension, dt: beat.dt, attack: 0.24, release: 0.30, snap: 4e-3)
        age = isPlaying ? beat.drop.age : -1
        tremble = tense > 0 ? tremble + beat.dt * (20 + 40 * tense) : 0
    }

    // MARK: - 燈

    private static func smooth(_ x: Float) -> Float { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }

    /// 把演出疊到這一幀的燈上。
    func paint(_ panel: inout LedPanel, amount: Float) {
        guard isActive else { return }
        let columns = panel.columns, rows = panel.rows, middle = SIMD2(columns / 2, rows / 2)
        if isFilming { burst(&panel, middle, amount) } else { hush(&panel, middle, columns, rows) }
    }

    private func hush(_ panel: inout LedPanel, _ middle: SIMD2<Int>, _ columns: Int, _ rows: Int) {
        let k = Self.smooth(min(1, tense * 1.12)), radius = 1.32 * (1 - k), alone = Self.smooth((tense - 0.45) / 0.4)
        let shiver = sin(tremble) * 0.6 + sin(tremble * 1.73) * 0.4
        let half = SIMD2(Float(columns) / 2, Float(rows) / 2)
        panel.adjust { column, row, lamp in
            if column == middle.x, row == middle.y {
                lamp.light.x = max(lamp.light.x, alone * (1.05 + 0.22 * shiver))
                lamp.light.y = max(lamp.light.y, alone * (0.55 + 0.2 * shiver))
                lamp.lean.x += alone * 0.5 * (1 + shiver)
                return
            }
            let out = SIMD2(abs(Float(column - middle.x)) / half.x, abs(Float(row - middle.y)) / half.y), d = max(out.x, out.y) * 0.75 + simd_length(out) * 0.25
            let keep = Self.smooth((radius - d) / 0.10 + 0.5), rim = k > 0.02 ? 1 - min(1, abs(radius - d) / 0.09) : 0
            lamp.light.x = lamp.light.x * keep + max(0, rim) * 0.5 * k
            lamp.light.y = lamp.light.y * keep + max(0, rim) * 0.4 * k
            lamp.light.w *= keep
            // 剩下的那一顆把旁邊的燈罩映亮。
            let near = Float(max(abs(column - middle.x), abs(row - middle.y)))
            if near <= 2 { lamp.light.x = max(lamp.light.x, alone * (near == 1 ? 0.16 : 0.05) * (1 + 0.4 * shiver)) }
        }
    }

    private func burst(_ panel: inout LedPanel, _ middle: SIMD2<Int>, _ amount: Float) {
        let t = age + 0.012, strength = power * min(1.25, 0.5 + 0.5 * amount), grid = tileGrid(panel), columns = Float(panel.columns)
        let speed = max(60, columns * 1.7), unit = max(1, height / 155)
        panel.adjust { column, row, lamp in
            let index = min(away.count - 1, row / LedLayout.tile.y * grid.x + column / LedLayout.tile.x)
            let far = index >= 0 ? away[index] : 0, ring = Float(max(abs(column - middle.x), abs(row - middle.y)))
            // 剛炸開時牆是暗的，震波掃過才亮起來。
            let quiet = 1 - Self.smooth((0.55 - t) / 0.2) * (1 - Self.smooth((t - 1.2) / 0.3))
            var light = lamp.light * max(quiet * (1 - 0.86 * far), t > 1.3 ? 1 - 0.86 * far : 0)
            if far > 0.02 {
                // 飛行中：每塊板仍播著自己那幾個頻段，亮度跟著一道道往後掠過的光。
                let tile = tiles[index], lane = Float(row / LedLayout.tile.y), wave = 0.5 + 0.5 * cos((tile.at.z / unit) * 0.011 + t * 15)
                let bar = lamp.light.x > 0.12 ? 1 : Float(0), stripe = Float((column + row + Int(t * 26)) % 6) < 2 ? Float(1) : 0
                let level = (0.20 + 0.26 * bar + 0.42 * stripe) + 0.95 * wave * wave * wave
                let hue = (0.08 + 0.42 * lane + 0.10 * Float(column % LedLayout.tile.x) / 5).truncatingRemainder(dividingBy: 1.6)
                light.x += far * level * strength
                light.y += far * 0.75 * wave * wave * wave * wave
                light.z += (hue - light.z) * min(1, far * 1.5)
            }
            var j = 0
            while j < 4 {
                let front = (t - Float(j) * 0.075) * speed + (j == 0 ? 2.5 : 0), behind = front - ring
                j += 1
                guard behind > -1 else { continue }
                let shape = behind < 0 ? 1 + behind : exp(-behind / (j == 1 ? 3.4 : 2.2)), force = shape * strength * exp(-t * 1.9)
                guard force > 0.02 else { continue }
                let hue: Float = j == 1 ? 0.1 : (j == 2 ? 0.55 : (j == 3 ? 1.0 : 1.4))
                if force > light.x * 0.6 { light.z += (hue - light.z) * min(1, force * 1.4) }
                light.x = max(light.x, 1.35 * force)
                light.y = max(light.y, (j == 1 ? 1.0 : 0.45) * force * force)
                lamp.lean.x += 1.3 * force
            }
            if index >= 0, tiles[index].z.w > 0 {
                light.x += 0.38 * tiles[index].z.w
                light.y += 0.22 * tiles[index].z.w
            }
            lamp.light = light
        }
    }

    private func tileGrid(_ panel: LedPanel) -> SIMD2<Int> {
        SIMD2((panel.columns + LedLayout.tile.x - 1) / LedLayout.tile.x, (panel.rows + LedLayout.tile.y - 1) / LedLayout.tile.y)
    }
    /// 上一次擺位時的畫面高（像素）。
    private var height: Float = 310

    // MARK: - 小板

    /// 每塊小板這一刻的位置與角度；座標是像素、原點在畫面中央、z 朝向觀眾。distance 是眼睛到牆面的距離。
    mutating func arrange(_ layout: LedLayout, distance: Float) {
        guard isFilming else {
            if !tiles.isEmpty { (tiles, away, order) = ([], [], []) }
            isApart = false
            return
        }
        height = layout.size.y
        let grid = layout.tiles, single = grid.x * grid.y, count = single * 2, unit = height / 155, t = age
        if tiles.count != count {
            tiles = [LedTile](repeating: LedTile(), count: count)
            away = [Float](repeating: 0, count: single)
            order = Array(0..<count)
        }
        let spacing = 1400 / Float(max(1, grid.x)) * unit, range = Float(grid.x) * spacing
        // 隧道往觀眾這邊流：炸開時最快，回家前慢下來。
        let flow = (1500 * t - 330 * t * t) * unit
        isApart = false
        var slot = 0
        while slot < count {
            let index = slot % single, tx = index % grid.x, ty = index / grid.x
            let left = Float(tx * LedLayout.tile.x), low = Float(ty * LedLayout.tile.y)
            let wide = min(Float(LedLayout.tile.x), Float(layout.columns) - left), high = min(Float(LedLayout.tile.y), Float(layout.rows) - low)
            let home = layout.origin + SIMD2(left + wide / 2, Float(layout.rows) - low - high / 2) * layout.pitch - layout.size / 2
            let far = simd_length(home / layout.size) * 1.8, seed = Self.hash(index)
            // 由震波掃到的先飛；回家由中央往外。
            let leave = Self.smooth((t - 0.13 - 0.15 * far) / 0.36), back = (t - 1.40 - 0.26 * far - 0.08 * seed) / 0.42
            let stay = 1 - Self.settle(back), w = min(leave, max(-0.08, stay))
            away[index] = min(1, max(0, w))
            if w != 0 { isApart = true }
            let twin: Float = slot < single ? 0 : Self.smooth(w)

            let lane = (Float(ty) + 0.5 * twin) / Float(grid.y) * 2 * .pi, turn = side * (lane + 0.45 * Float(tx) + 1.5 * t) - .pi * 0.75
            var depth = (Float(tx) + Float(ty) / Float(grid.y) + (slot < single ? 0 : 0.5)) * spacing - flow
            depth -= (depth / range).rounded(.down) * range
            let z = distance * 0.86 - depth, radius = (84 + 10 * seed) * unit
            let there = SIMD3(-sin(turn) * radius * 1.5, cos(turn) * radius, z)
            let lift = sin(min(1, max(0, w)) * .pi) * (50 + 90 * seed) * unit
            let at = simd_mix(SIMD3(home, 0), there, SIMD3(repeating: w)) + SIMD3(0, 0, lift)
            // 躺在隧道壁上、微微朝向觀眾；離開與回來的途中各多翻一圈。
            let roll = turn * w, tilt = -0.92 * w, flip = side * (seed < 0.5 ? 1 : -1) * .pi * 2 * Self.smooth(w), grown = 1 + 0.75 * Self.smooth(w)
            let (cr, sr, ct, st, cf, sf) = (cos(roll), sin(roll), cos(tilt), sin(tilt), cos(flip), sin(flip))
            func turned(_ p: SIMD3<Float>) -> SIMD3<Float> {
                let a = SIMD3(cf * p.x + sf * p.z, p.y, -sf * p.x + cf * p.z)
                let b = SIMD3(a.x, ct * a.y - st * a.z, st * a.y + ct * a.z)
                return SIMD3(cr * b.x - sr * b.y, sr * b.x + cr * b.y, b.z) * grown
            }
            let near = 1 - Self.smooth((z / distance - 0.56) / 0.22), horizon = Self.smooth((range - depth) / (0.22 * range)), seen = near * horizon
            let click = back > 0.6 ? exp(-(back - 0.6) * 3.4) * min(1, max(0, (Self.end - t) / 0.12)) : 0
            tiles[slot] = LedTile(x: SIMD4(turned(SIMD3(1, 0, 0)), 1 + (seen - 1) * min(1, max(0, w))), y: SIMD4(turned(SIMD3(0, 1, 0)), min(1, max(0, w) * 12)),
                                   z: SIMD4(turned(SIMD3(0, 0, 1)), click * (back < 3 ? 1 : 0)), at: SIMD4(at, 0))
            slot += 1
        }
        order.sort { tiles[$0].at.z < tiles[$1].at.z }
    }

    /// 衝過頭一點點再卡回去；0 以前是 0、1 以後正好是 1。
    private static func settle(_ x: Float) -> Float {
        let u = min(1, max(0, x)) - 1
        return 1 + u * u * (2.2 * u + 1.2)
    }

    private static func hash(_ index: Int) -> Float {
        let v = Float(index) * 0.618_034 + 0.31
        return v - v.rounded(.down)
    }
}
