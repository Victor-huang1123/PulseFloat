import Foundation
import PulseFloatCore
import simd

/// 脈動晶片的動態狀態：頻段、響度、張力、電流的相位與鏡頭的飄移。心跳由 `BeatField` 的脈衝直接算出來，不另外留狀態。
struct BoardMotion {
    private(set) var levels = [Float](repeating: 0, count: BoardLayout.bandCount)
    /// 演奏中 0...1，與鏡頭飄移的幅度 0...1。
    private(set) var playing: Float = 0
    private(set) var sway: Float = 0
    /// 核心照亮板子的程度 0...1。
    private(set) var loudness: Float = 0
    /// 爆點之前屏息的程度 0...1（低通過）。真正的歌張力多半只到 0.6...0.8，那時就要幾乎收到底。
    private(set) var charge: Float = 0
    /// 電流走到哪裡（單位）；張力升高時倒退。
    private(set) var flow: Float = 0

    /// 電流亮段的間隔；`flow` 繞一圈的長度是它的整數倍，歸零時看不出來。
    static let spacing: Float = 44

    var isSettled: Bool {
        guard playing == 0, sway == 0, loudness == 0, charge == 0 else { return false }
        var i = 0
        while i < levels.count {
            if levels[i] != 0 { return false }
            i += 1
        }
        return true
    }

    mutating func update(frame: SpectrumFrame, beat: BeatField) {
        let dt = beat.dt
        var i = 0
        while i < levels.count {
            let value = BeatField.resample(frame.values, i, of: levels.count)
            levels[i] = approach(levels[i], value < 1e-3 ? 0 : value, dt: dt, attack: 0.022, release: 0.17)
            i += 1
        }
        // 靜音後 activity 會停在極小的非零值，當成 0 才會收斂。
        let presence = beat.activity < 0.01 ? 0 : min(1, beat.activity * 2)
        playing = approach(playing, presence, dt: dt, attack: 0.4, release: 0.35, snap: 0.003)
        sway = approach(sway, presence, dt: dt, attack: 2.5, release: 0.38, snap: 0.004)
        loudness = approach(loudness, presence * min(1, 0.12 + 1.0 * beat.energy), dt: dt, attack: 0.10, release: 0.30, snap: 0.003)
        charge = approach(charge, beat.drop.strength > 0 ? 0 : Self.smooth(beat.tension / 0.85), dt: dt, attack: 0.20, release: 0.16, snap: 0.004)
        let back = Self.smooth(charge / 0.35), turns = Self.spacing * 64
        // 爆點前那一小段安靜裡，電流也要繼續往晶片流。
        flow += dt * (presence * (1 - back) * (24 + 40 * beat.energy) - back * (60 + 190 * charge))
        flow = (flow + turns).truncatingRemainder(dividingBy: turns)
        // 全部熄滅之後才歸零：播放中歸零會整批跳動。
        if playing == 0, charge == 0 { flow = 0 }
    }

    static func smooth(_ x: Float) -> Float { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }

    /// 一下大鼓讓核心脹大多少 0...1：打下的那一幀就到頂，0.4 秒內收回。
    static func swell(_ beat: BeatField) -> Float {
        var rest: Float = 1, i = 0
        while i < beat.kicks.slots.count {
            let kick = beat.kicks.slots[i]
            if kick.strength > 0 { rest *= 1 - min(1, kick.strength * kick.strength) * exp(-kick.age / 0.15) * (1 - smooth((kick.age - 0.3) / 0.4)) }
            i += 1
        }
        return 1 - rest
    }

    /// 一下大鼓把晶片抬高多少 0...1：70 毫秒升起、輕輕落回，兩端都是平的。
    static func hop(_ beat: BeatField) -> Float {
        var rest: Float = 1, i = 0
        while i < beat.kicks.slots.count {
            let kick = beat.kicks.slots[i], t = kick.age
            if kick.strength > 0 { rest *= 1 - min(1, kick.strength * kick.strength) * (t < 0.07 ? smooth(t / 0.07) : 1 - smooth((t - 0.07) / 0.30)) }
            i += 1
        }
        return 1 - rest
    }
}
