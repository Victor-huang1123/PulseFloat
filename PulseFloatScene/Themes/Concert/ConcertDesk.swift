import Foundation
import PulseFloatCore
import simd

/// 燈光控台：每一幀決定每顆燈的方向、亮度與顏色。造型（look）是角度的函數，換造型時像馬達一樣加速再減速。
struct ConcertDesk {
    /// 一道光束；與 MSL 的 `ConcertBeam` 相同。
    struct Beam: BitwiseCopyable {
        /// 燈頭位置（公尺）與出光半徑。
        var from: SIMD4<Float>
        /// 方向與長度。
        var direction: SIMD4<Float>
        /// 乘上亮度的顏色、每公尺擴散的半徑。
        var color: SIMD4<Float>
        /// 地面光斑的亮度、鏡頭的亮度、是否為雷射、保留。
        var extra: SIMD4<Float>
    }

    static let laserLines = 11
    static let soloIndex = ConcertStage.fixtures.count
    private(set) var beams = [Beam](repeating: Beam(from: .zero, direction: .zero, color: .zero, extra: .zero), count: soloIndex + 1 + 2 * laserLines)

    /// 每個造型的兩個燈色（0 低、1 中、2 高、3 接近白）與各組的份量（桁架、後排、側塔、地面）。
    private static let programs: [(a: Int, b: Int, weight: SIMD4<Float>)] = [
        (0, 2, SIMD4(1, 0.75, 0.55, 0.9)), (1, 3, SIMD4(1, 0.2, 0.35, 0.8)), (2, 0, SIMD4(1, 0.5, 0.75, 0.5)),
        (0, 1, SIMD4(1, 0.8, 0.3, 0.7)), (2, 3, SIMD4(0.9, 0.4, 0.9, 0.45)), (1, 2, SIMD4(0.85, 0.7, 0.6, 1)),
    ]

    mutating func fill(motion: ConcertMotion, beat: BeatField, colors: ConcertColors, amount: Float) {
        let drop = beat.drop
        // 爆點：所有燈同時打開成一個巨大的扇形，1.55 秒後收回平常的造型。
        let fan = drop.strength > 0 ? 1 - ConcertMotion.smooth(1.5, 2.36, drop.age) : 0
        let blast = drop.strength * (0.55 + 0.45 * min(1.2, amount)) * exp(-drop.age / 0.5) * fan
        let kick = motion.punch * amount
        let program = Self.programs[motion.look], last = Self.programs[motion.previousLook]
        var i = 0
        while i < ConcertStage.fixtures.count {
            let lamp = ConcertStage.fixtures[i], outer = abs(lamp.u)
            // 由中間往外依序轉過去。
            let turn = ConcertMotion.smooth(0, 1.15, motion.lookAge - 0.3 * outer)
            var angle = simd_mix(Self.pose(motion.previousLook, lamp, motion.phase, motion.sway), Self.pose(motion.look, lamp, motion.phase, motion.sway), SIMD2(repeating: turn))
            let lean: Float = lamp.u < 0 ? -1 : 1
            angle.x += lean * 0.17 * kick * (0.45 + 0.55 * outer)
            angle.y += 0.1 * kick
            angle = simd_mix(angle, SIMD2(0, 0.12), SIMD2(repeating: 0.75 * motion.tension))
            if fan > 0 {
                angle = simd_mix(angle, Self.fan(lamp, age: drop.age, phase: motion.phase), SIMD2(repeating: fan))
            }

            let group: Int = switch lamp.group { case .truss: 0; case .crown: 1; case .tower: 2; case .floor: 3 }
            let weight = last.weight[group] + (program.weight[group] - last.weight[group]) * turn
            let position = 0.5 + 0.5 * lamp.u, level = motion.band(position)
            // 張力：由外往內一排排關掉。
            let order: Float = lamp.group == .tower ? 0.98 : 0.12 + 0.72 * outer + (lamp.group == .floor ? 0.1 : 0)
            let gate = 1 - ConcertMotion.smooth(0, 0.16, motion.tension - (0.8 - 0.8 * order))
            // 每一下大鼓輪流讓一半的燈特別亮，密集的鼓點才有層次。
            let odd = (lamp.index + beat.kickCount) % 2 == 0
            var power = motion.show * gate * weight * (0.13 + 0.72 * pow(level, 1.5) + kick * (odd ? 1.35 : 0.5))
            // 往上的燈撐起整個扇形，桁架上的退一步，不蓋住大螢幕。
            power += (fan * drop.strength * 0.5 + blast * 2.2) * (lamp.group == .truss ? 0.62 : 1.35)
            var tone = colors.lamps[lamp.index % 2 == group % 2 ? last.a : last.b]
            tone += (colors.lamps[lamp.index % 2 == group % 2 ? program.a : program.b] - tone) * turn
            if fan > 0 {
                let big = colors.lamps[lamp.group == .floor || lamp.group == .crown ? 2 : 0]
                tone += (big - tone) * fan * 0.85
                tone = lifted(tone, min(0.5, 0.45 * blast))
            }
            // 散場：三盞工作燈。
            let work = lamp.group == .truss && (lamp.index == 3 || lamp.index == 10) ? Float(0.34) : 0
            if motion.show < 1, work > 0 {
                let still = 1 - motion.show
                angle = simd_mix(SIMD2(lean * -0.2, 0.05), angle, SIMD2(repeating: motion.show))
                power += work * still
                tone += (colors.work - tone) * still
            }
            beams[i] = Self.beam(lamp, angle: angle, color: tone, power: power, radius: 0.115, spread: 0.029)
            i += 1
        }
        fillSolo(motion, colors: colors)
        fillLasers(motion, colors: colors, amount: amount)
    }

    /// 張力最後只剩這一道白光；散場時是中間那盞工作燈。
    private mutating func fillSolo(_ motion: ConcertMotion, colors: ConcertColors) {
        let alone = ConcertMotion.smooth(0.35, 0.8, motion.tension), work = 0.42 * (1 - motion.show)
        let lamp = ConcertStage.Fixture(group: .truss, position: SIMD3(0, 8.55, 1.6), u: 0, index: 0)
        beams[Self.soloIndex] = Self.beam(lamp, angle: SIMD2(0, 0), color: simd_mix(colors.work, colors.lamps[3], SIMD3(repeating: alone)),
                                          power: 1.35 * alone + work * (1 - alone), radius: 0.13, spread: 0.034)
    }

    private mutating func fillLasers(_ motion: ConcertMotion, colors: ConcertColors, amount: Float) {
        var side = 0
        while side < 2 {
            let laser = motion.lasers[side], sign: Float = side == 0 ? -1 : 1
            let life = laser.age / ConcertMotion.laserLife
            let power = laser.strength * amount * (1 - life) * 2.6
            // 每一次的扇面高低不同；開的同時往上掃。
            let base = -0.12 + 0.3 * laser.seed + 0.22 * life, open = 0.055 + 0.03 * (1 - pow(1 - life, 3))
            var i = 0
            while i < Self.laserLines {
                let angle = base + (Float(i) - 3) * open
                let direction = simd_normalize(SIMD3(-sign * cos(angle), sin(angle), 0.12))
                beams[Self.soloIndex + 1 + side * Self.laserLines + i] = Beam(
                    from: SIMD4(sign * 12.6, 5.75, 1, 0.026), direction: SIMD4(direction, 27),
                    color: SIMD4(colors.laser * (laser.strength > 0 ? power : 0), 0.0006), extra: SIMD4(0, i == 0 ? 1 : 0, 1, 0))
                i += 1
            }
            side += 1
        }
    }

    private static func beam(_ lamp: ConcertStage.Fixture, angle: SIMD2<Float>, color: SIMD3<Float>, power: Float, radius: Float, spread: Float) -> Beam {
        let direction = SIMD3(sin(angle.x) * cos(angle.y), lamp.up * cos(angle.x) * cos(angle.y), sin(angle.y))
        var length: Float = 24, pool: Float = 0
        // 打在舞台地板上就停在那裡，留下一塊光斑；鏡頭前 6 公尺以內的不畫。
        if direction.y < -0.05 {
            let floor = lamp.position.y / -direction.y, hit = lamp.position + direction * floor
            if hit.z < 4, hit.z > -3, abs(hit.x) < 11 { length = floor; pool = 1 } else { length = min(length, (lamp.position.y + 0.8) / -direction.y) }
        }
        if direction.z > 0.02 { length = min(length, (ConcertStage.distance - 6 - lamp.position.z) / direction.z) }
        return Beam(from: SIMD4(lamp.position, radius), direction: SIMD4(direction, length), color: SIMD4(color * max(0, power), spread), extra: SIMD4(pool, 1, 0, 0))
    }

    /// 造型的角度：x 是左右傾斜（0 為垂直）、y 是往觀眾傾的角度（弧度）。前三種跟著大鼓換邊，和手燈同一個擺動。
    private static func pose(_ look: Int, _ lamp: ConcertStage.Fixture, _ phase: Float, _ sway: Float) -> SIMD2<Float> {
        let u = lamp.u, lean: Float = u < 0 ? -1 : 1, odd: Float = lamp.index % 2 == 0 ? 1 : -1
        if lamp.group == .tower { return tower(look, lamp, phase, lean, sway) }
        switch look {
        case 0: // 大扇形，跟著拍子開合。
            return SIMD2(u * (0.92 + 0.2 * sway) + 0.1 * sin(phase * 0.9), 0.2 + 0.1 * (1 - abs(u)))
        case 1: // 平行的光簾，每一拍整排倒向另一邊。
            return SIMD2(0.56 * sway, 0.1)
        case 2: // 交叉。
            return SIMD2(odd * (0.46 + 0.2 * sway) + 0.08 * sin(phase), 0.16)
        case 3: // 沿著一排傳過去的圓。
            return SIMD2(0.62 * sin(phase * 1.5 + u * 2.2), 0.28 + 0.26 * cos(phase * 1.5 + u * 2.2))
        case 4: // 各走各的。
            return SIMD2(0.85 * sin(phase * 1.3 + Float(lamp.index) * 2.4), 0.24 + 0.24 * cos(phase * 1.1 + Float(lamp.index) * 1.7))
        default: // 往中間收成一座尖塔，再慢慢打開。
            return SIMD2(-u * (0.62 + 0.2 * sin(phase * 0.8)), 0.12)
        }
    }

    private static func tower(_ look: Int, _ lamp: ConcertStage.Fixture, _ phase: Float, _ lean: Float, _ sway: Float) -> SIMD2<Float> {
        let k = Float(lamp.index)
        switch look {
        case 1: return SIMD2(lean * -1.1 + 0.25 * sway, 0.08)
        case 2, 5: return SIMD2(lean * (-0.95 + 0.16 * k), 0.12)
        case 3, 4: return SIMD2(lean * (-0.9 + 0.45 * sin(phase * 1.2 + k * 0.7)), 0.2)
        default: return SIMD2(lean * (0.35 + 0.22 * k), 0.1)
        }
    }

    /// 爆點的大扇形：由垂直的一束猛然張開，占滿整個視窗，再一起左右掃。
    private static func fan(_ lamp: ConcertStage.Fixture, age: Float, phase: Float) -> SIMD2<Float> {
        let open = 1 - exp(-(age + 0.03) / 0.13)
        let sweep = 0.2 * sin(max(0, age - 0.3) * 3.1) * min(1, age * 2)
        switch lamp.group {
        case .truss: return SIMD2(lamp.u * 1.72 * open + sweep * 0.6, 0.12 + 0.2 * (1 - abs(lamp.u)))
        case .crown: return SIMD2(lamp.u * 1.5 * open - sweep, 0.1)
        case .tower: return SIMD2((lamp.u < 0 ? -1 : 1) * (-0.75 + 0.42 * Float(lamp.index)) * open - sweep, 0.1)
        case .floor: return SIMD2(lamp.u * 1.3 * open + sweep, 0.14)
        }
    }
}

/// 配色整理成燈色：低、中、高、接近白；雷射、工作燈與場館空氣的顏色。
struct ConcertColors {
    let lamps: [SIMD3<Float>]
    let laser: SIMD3<Float>
    let work: SIMD3<Float>
    /// 場館的暗處。
    let air: SIMD3<Float>
    let neutral: Bool

    init(_ palette: PaletteID) {
        neutral = palette == .mono || palette == .graphite || palette == .lab
        let tones = luminous(palette, saturation: 0.62, boost: 0.5, light: 0.86)
        let all = [tones.0, tones.1, tones.2]
        lamps = all + [lifted(tones.1, 0.72)]
        laser = neutral ? lifted(tones.0, 0.3) : lifted(brightened(tones.2, floor: 1), 0.18)
        work = lifted((tones.0 + tones.1) / 2, 0.35)
        let mean = (tones.0 + tones.1 + tones.2) / 3
        air = simd_mix(SIMD3(0.030, 0.034, 0.052), mean * 0.07, SIMD3(repeating: neutral ? 0.25 : 0.5))
    }
}
