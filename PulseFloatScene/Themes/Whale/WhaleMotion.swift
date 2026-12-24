import Foundation
import PulseFloatCore
import simd

/// 一次打擊留下的星塵；出生的位置在打下時記住，鯨游走之後星塵留在原地。與 MSL 的 `WhaleSpray` 逐位元相同。
struct WhaleSpray: BitwiseCopyable {
    /// x 經過秒數、y 強度（0 是空格）、z 亂數種子。
    var info = SIMD4<Float>(0, 0, 0, 0)
    var a = SIMD4<Float>(0, 0, 0, 0)
    var b = SIMD4<Float>(0, 0, 0, 0)
    var c = SIMD4<Float>(0, 0, 0, 0)
}

/// 星鯨的 CPU 狀態：頻譜、游動的相位、潛水的深度、兩頭鯨的骨架與星塵。
struct WhaleMotion {
    static let bandCount = 48

    private(set) var levels = [Float](repeating: 0, count: WhaleMotion.bandCount)
    /// 0 靜止…1 有音樂。
    private(set) var live: Float = 0
    /// 平滑後的張力，決定下潛多深。
    private(set) var dive: Float = 0
    /// 爆點那一刻潛得多深；沒潛到底時很快接到躍出的姿勢。
    private var depthAtHit: Float = 1
    private(set) var mother = WhaleSkeleton(length: WhaleScript.motherLength)
    private(set) var calf = WhaleSkeleton(length: WhaleScript.calfLength)
    private(set) var kickSprays = [WhaleSpray](repeating: WhaleSpray(), count: 6)
    private(set) var snapSprays = [WhaleSpray](repeating: WhaleSpray(), count: 6)
    /// 游動的相位 0..<2π，只用在 sin 裡。
    private var phase: Float = 0
    private var calfPhase: Float = 1.3

    static let sprayLife = SIMD2<Float>(1.5, 1.1)

    var isSettled: Bool {
        guard live == 0, dive == 0 else { return false }
        var i = 0
        while i < levels.count {
            if levels[i] > 0 { return false }
            i += 1
        }
        i = 0
        while i < kickSprays.count {
            if kickSprays[i].info.y > 0 || snapSprays[i].info.y > 0 { return false }
            i += 1
        }
        return true
    }

    mutating func update(beat: BeatField, values: [Float], amount: Float) {
        let dt = beat.dt, playing = beat.activity > 0.01
        live = approach(live, playing ? 1 : 0, dt: dt, attack: 0.5, release: 0.42, snap: 2e-3)
        var i = 0
        while i < levels.count {
            let target = playing ? BeatField.resample(values, i, of: levels.count) : 0
            levels[i] = approach(levels[i], target < 0.004 ? 0 : target, dt: dt, attack: 0.02, release: 0.13)
            i += 1
        }
        if beat.dropHit != nil { depthAtHit = dive }
        if beat.drop.strength > 0 { dive = 0 } else {
            let target = beat.tension < 0.004 ? 0 : beat.tension
            dive = approach(dive, target, dt: dt, attack: 0.07, release: 0.35)
        }
        phase = (phase + dt * 1.9 * live).truncatingRemainder(dividingBy: 2 * .pi)
        calfPhase = (calfPhase + dt * 3.1 * live).truncatingRemainder(dividingBy: 2 * .pi)
        pose(beat, amount: amount)
        advance(&kickSprays, life: Self.sprayLife.x, dt: dt)
        advance(&snapSprays, life: Self.sprayLife.y, dt: dt)
        if let hit = beat.kickHit, hit.strength > 0.12 {
            let reach: Float = 0.165
            insert(WhaleSpray(info: SIMD4(0, hit.strength, hit.seed, 0),
                              a: SIMD4(mother.tip(of: mother.tail, reach: reach, back: 0.08), 0),
                              b: SIMD4(mother.tip(of: mother.tail, reach: -reach, back: 0.08), 0),
                              c: SIMD4(mother.tip(of: mother.near, reach: 0.30, back: 0.05), 0)), into: &kickSprays)
        }
        if let hit = beat.snapHit, hit.strength > 0.10, dive < 0.5, !(beat.drop.strength > 0 && beat.drop.age > 1.25 && beat.drop.age < 1.95) {
            let hole = mother.point(0.215, SIMD2(0.055, 0.012)), up = mother.nodes[10]
            insert(WhaleSpray(info: SIMD4(0, hit.strength, hit.seed, 0), a: SIMD4(hole, 0),
                              b: SIMD4(simd_normalize(up.up.xyz - up.forward.xyz * 0.32), 0), c: .zero), into: &snapSprays)
        }
    }

    private func advance(_ sprays: inout [WhaleSpray], life: Float, dt: Float) {
        var i = 0
        while i < sprays.count {
            if sprays[i].info.y > 0 {
                sprays[i].info.x += dt
                if sprays[i].info.x >= life { sprays[i] = WhaleSpray() }
            }
            i += 1
        }
    }

    /// 放進空格或最不顯眼的一格。
    private func insert(_ spray: WhaleSpray, into sprays: inout [WhaleSpray]) {
        var best = 0, least = Float.infinity, i = 0
        while i < sprays.count {
            let weight = sprays[i].info.y * (1.5 - sprays[i].info.x)
            if weight < least { least = weight; best = i }
            i += 1
        }
        sprays[best] = spray
    }

    private mutating func pose(_ beat: BeatField, amount: Float) {
        let drop = beat.drop, age = drop.age
        var big = WhaleScript.motherDive(dive), small = WhaleScript.calfDive(dive)
        // 漂浮：慢慢上下、左右一點點。
        big.center += SIMD3(beat.wave(0.23) * 0.035, beat.wave(0.41, 0.6) * 0.030, 0) * live
        big.roll += beat.wave(0.31, 2) * 0.05 * live
        small.center += SIMD3(beat.wave(0.37, 1) * 0.055, beat.wave(0.63, 2.2) * 0.045, 0) * live
        small.roll += beat.wave(0.47, 0.5) * 0.10 * live
        if drop.strength > 0 {
            let home = WhaleScript.smooth(1.85, 2.35, age), start = max(0, 1 - age / 0.06) * (1 - depthAtHit)
            let away = WhaleScript.motherDive(depthAtHit), calfAway = WhaleScript.calfDive(depthAtHit)
            big = WhalePose.mix(WhalePose.mix(WhaleScript.motherLeap(age), away, start), big, home)
            small = WhalePose.mix(WhalePose.mix(WhaleScript.calfLeap(age), calfAway, max(0, 1 - age / 0.25) * (1 - depthAtHit)), small, home)
        }
        let swim = live * (1 - 0.5 * dive), kicks = beat.kicks.slots, force = 0.55 + 0.45 * amount
        let (phase, calfPhase) = (phase, calfPhase)
        // 拍尾：尾鰭在打下的當下往下拍，波沿著身體往頭傳、越來越小。
        func stroke(_ s: Float, _ speed: Float) -> Float {
            var sum: Float = 0, k = 0
            while k < kicks.count {
                let p = kicks[k]
                if p.strength > 0 {
                    let t = p.age + 0.022 - (1 - s) * 0.30
                    if t > 0 { sum -= p.strength * p.strength * sin(t * speed) * exp(-t / 0.17) }
                }
                k += 1
            }
            return sum * force
        }
        func swimming(_ s: Float, _ phase: Float, _ size: Float, _ kick: Float, _ speed: Float) -> Float {
            let reach = 0.10 + 0.90 * s * s, away = (s - 0.4) * (s - 0.4)
            return size * swim * reach * sin(phase + s * 3.4) + kick * (0.04 + 1.6 * away * max(0, s - 0.25)) * stroke(s, speed)
        }
        func lag(_ phase: Float) -> Float { swim * 0.075 * sin(phase - 0.6) - 0.16 * stroke(0.72, 11) }
        big.fluke += swim * 0.24 * sin(phase + 4.3) + 0.55 * stroke(1, 13)
        small.fluke += swim * 0.32 * sin(calfPhase + 4.3) + 0.45 * stroke(0.9, 15)
        mother.build(big, flap: lag(phase), droop: swim * 0.22 * sin(phase + 3.6) - 0.9 * stroke(0.94, 12)) { swimming($0, phase, 0.042, 0.27, 12) }
        calf.build(small, flap: lag(calfPhase) * 1.4, droop: swim * 0.25 * sin(calfPhase + 3.6)) { swimming($0, calfPhase, 0.055, 0.18, 14) }
    }
}
