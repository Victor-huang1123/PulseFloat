import Foundation
import PulseFloatCore
import simd

/// 脈動晶片的光點：遠處失焦的燈、小鼓的星芒、核心的橫向光條、扣上時的火花。每一幀由節拍直接算出來，不留狀態。
struct BoardFlares {
    /// 與 MSL 的 Flare 相同。at：世界座標與種類；shape：半寬、半高（單位）與角度；color：線性的光與遮蓋力。
    struct Flare: BitwiseCopyable { var at, shape, color: SIMD4<Float> }
    enum Kind: Float { case bokeh = 0, star = 1, streak = 2, beam = 3 }

    private(set) var list: [Flare] = []
    /// 前面這幾個在晶片後面。
    private(set) var behind = 0

    static let sparkCount = 96
    private static let lamps: [(at: SIMD3<Float>, size: Float, isWarm: Bool, light: Float)] = {
        var random = BoardRandom(seed: 0x0B0_4E44)
        return (0..<22).map { index in
            let x = -235 + 470 * (Float(index) + random.next(0.1, 0.9)) / 22
            return (SIMD3(x, random.next(104, 176), random.next(0, 22)), random.next(2.4, 6.8), random.next() < 0.62, random.next(0.08, 0.36))
        }
    }()

    init() { list.reserveCapacity(160) }

    mutating func collect(layout: BoardLayout, motion: BoardMotion, beat: BeatField, drop: BoardDrop, camera: BoardCamera, colors: BoardColors,
                          amount: Float, isSimple: Bool) {
        list.removeAll(keepingCapacity: true)
        var i = 0
        while i < Self.lamps.count, !isSimple {
            let lamp = Self.lamps[i], light = lamp.light * (0.45 + 0.75 * motion.loudness) * (1 - 0.6 * motion.charge)
            let tint = lamp.isWarm ? colors.warm * 0.8 + colors.hot * 0.2 : colors.glow
            list.append(Flare(at: SIMD4(lamp.at, Kind.bokeh.rawValue), shape: SIMD4(lamp.size, lamp.size, 0, 0), color: SIMD4(tint * light, light * 0.8)))
            i += 1
        }
        behind = list.count
        guard !isSimple else { return }
        // 小鼓：三個導通孔或接腳尖端閃出細長的星芒。
        i = 0
        while i < beat.snaps.slots.count, !layout.spots.isEmpty {
            let hit = beat.snaps.slots[i]
            if hit.strength > 0.4, hit.age < 0.5 {
                let light = hit.strength * exp(-hit.age / 0.10) * (1 - BoardMotion.smooth(hit.age / 0.5)) * min(1.4, amount)
                var j = 0
                while j < 3 {
                    let pick = (hit.seed * 7.31 + Float(j) * 0.381).truncatingRemainder(dividingBy: 1), size = (10 + 13.6 * hit.strength) * (1 - 0.22 * Float(j))
                    list.append(Flare(at: SIMD4(layout.spots[min(layout.spots.count - 1, Int(pick * Float(layout.spots.count)))], Kind.star.rawValue),
                                      shape: SIMD4(size, size, 0, 0), color: SIMD4((colors.hot * 0.5 + SIMD3(repeating: 0.5)) * light * 1.7, light * 0.5)))
                    j += 1
                }
            }
            i += 1
        }
        // 大鼓：核心拉出一道橫向的細光。
        let swell = BoardMotion.swell(beat)
        if swell > 0.01 {
            list.append(Flare(at: SIMD4(0, 0, 12 + 40 * drop.open, Kind.streak.rawValue), shape: SIMD4(82 + 82 * swell, 1.3, 0, 0),
                              color: SIMD4(colors.glow * 1.1 * swell, 0.3 * swell)))
        }
        // 爆點：晶粒炸出一道往上衝的光柱，穿過浮起的蓋板。
        if drop.burst > 0.01, drop.open > 0 {
            // 光柱立在晶粒上：中心比晶粒高半根柱子。
            let reach = 37 + 69 * drop.open
            list.append(Flare(at: SIMD4(0, 0, 8 + 14 * drop.open + reach / camera.up.z, Kind.beam.rawValue), shape: SIMD4(reach, 14 + 8 * drop.burst, .pi / 2, 0),
                              color: SIMD4((colors.core * 0.5 + colors.glow * 0.5) * drop.burst * 1.3, 0.25 * drop.burst)))
        }
        spray(drop, camera: camera, colors: colors, amount: amount)
    }

    /// 三層扣上時由縫裡往外噴的一圈火花：照著重力飛，0.45 秒內熄滅。
    private mutating func spray(_ drop: BoardDrop, camera: BoardCamera, colors: BoardColors, amount: Float) {
        let t = drop.age - BoardDrop.landing
        guard drop.isPlaying, t >= 0, t < 0.46 else { return }
        var random = BoardRandom(seed: 0x5BA2_2C11), i = 0
        while i < Self.sparkCount {
            let around = (Float(i) + random.next()) / Float(Self.sparkCount) * 4, side = min(3, Int(around)), along = (around - Float(side)) * 2 - 1
            let (n, tangent) = BoardLayout.side(side), speed = random.next(70, 210) * (0.8 + 0.2 * amount), life = random.next(0.24, 0.46)
            let lift = random.next(30, 120), slow = (1 - exp(-3.2 * t)) / 3.2
            let start = n * BoardLayout.half + tangent * along * BoardLayout.half
            let run = n * speed + tangent * random.next(-40, 40), place = start + run * slow
            let velocity = SIMD3(run.x, run.y, lift - 260 * t), at = SIMD3(place.x, place.y, max(0.6, 6 + lift * t - 130 * t * t))
            if t < life {
                let fade = 1 - t / life, d = (camera.ndc(at + velocity * 0.032) - camera.ndc(at)) / camera.scale
                list.append(Flare(at: SIMD4(at, Kind.streak.rawValue), shape: SIMD4(1.5 + simd_length(d), 0.68, atan2(d.y, d.x), 0),
                                  color: SIMD4((colors.hot * 0.75 + SIMD3(repeating: 0.25)) * (3 + 14 * life) * fade * drop.strength, 0.8 * fade)))
            }
            i += 1
        }
    }
}
