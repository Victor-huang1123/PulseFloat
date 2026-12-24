import Foundation
import PulseFloatCore
import simd

/// 平常播放時的狀態：頻譜、盤面的流動、光子環的火花。流動只隨音訊前進，靜音就停在原地。
struct BlackHoleMotion: Equatable {
    static let bandCount = 64
    /// 差速流動一輪的長度（秒，正常速度）。
    static let cycle: Float = 7

    private(set) var levels = [Float](repeating: 0, count: bandCount)
    private(set) var loudness: Float = 0
    /// 兩個錯開半輪的相位各自的亂數；相位歸零（完全看不見）的那一刻才換。
    private(set) var phase: Float = 0.25
    private(set) var seeds = SIMD2<Float>(0.13, 0.61)
    private(set) var turn: Double = 0
    private(set) var scroll: Double = 0
    /// 光子環的火花：強度與批次。
    private(set) var sparks: Float = 0
    private(set) var batch: Float = 0
    private var laps = 0

    var phases: SIMD2<Float> { SIMD2(phase, phase < 0.5 ? phase + 0.5 : phase - 0.5) }

    var isSettled: Bool { loudness == 0 && sparks == 0 && levels.allSatisfy { $0 == 0 } }

    mutating func update(beat: BeatField, values: [Float], amount: Float, slow: Float) {
        let dt = beat.dt, isLive = beat.activity > 0
        var i = 0
        while i < Self.bandCount {
            let target = isLive ? min(1.15, BeatField.resample(values, i, of: Self.bandCount) * (1 + 0.22 * beat.kick)) : 0
            levels[i] = approach(levels[i], target, dt: dt, attack: 0.014, release: isLive ? 0.13 : 0.28)
            i += 1
        }
        loudness = approach(loudness, isLive ? beat.energy : 0, dt: dt, attack: 0.08, release: 0.35)
        sparks = approach(sparks, 0, dt: dt, attack: 0.09, release: 0.09, snap: 4e-3)
        if let hit = beat.snapHit {
            batch = Float((Int(batch) + 1) % 61)
            sparks = max(sparks, min(1.4, (0.35 + 0.65 * hit.strength) * (0.5 + 0.5 * amount)))
        }
        let rate = Double(dt * beat.activity * (0.45 + 0.75 * beat.energy + 0.9 * beat.kick * amount) * slow)
        turn = (turn + rate * 0.34).truncatingRemainder(dividingBy: 2 * .pi)
        // 火舌取樣兩次，第二次快 1.7 倍：繞滿 10 格時兩次都剛好是整數。
        scroll = (scroll + rate * 0.16).truncatingRemainder(dividingBy: 10)
        let before = phase
        phase += Float(rate) / Self.cycle
        if before < 0.5, phase >= 0.5 { renew(1) }
        if phase >= 1 { phase -= 1; renew(0) }
    }

    private mutating func renew(_ layer: Int) {
        laps = (laps + 1) % 512
        seeds[layer] = (Float(laps) * 0.618_034 + 0.13).truncatingRemainder(dividingBy: 1)
    }
}
