import Foundation
import simd

/// 花窗的狀態：每片玻璃的亮度，以及爆點時的飛行。全部由 `BeatField` 推導，靜音後精確落回月光。
struct RoseMotion {
    /// 依玻璃編號：x 背光、y 是否已離開鉛條（0 或 1）、z 飛行量 0...1、w 翻轉角度。
    private(set) var lights = [SIMD4<Float>](repeating: .zero, count: RoseLayout.idCount)
    /// 音樂在播放的程度 0...1；雲影、塵埃與光柱的漂移都乘上它，靜止時才有固定的樣子。
    private(set) var live: Float = 0
    /// 光柱張開的程度。
    private(set) var shaft: Float = 0
    /// 空窗櫺後面湧進來的白光。
    private(set) var white: Float = 0
    private(set) var isFlying = false

    private var bands = [Float](repeating: 0, count: bandCount)
    private var loudness: Float = 0
    private static let bandCount = 40
    /// 最後一片在這時扣上，之後一道光掃過整扇窗。
    static let lastLanding: Float = 1.90

    var isSettled: Bool {
        guard live == 0, shaft == 0, white == 0, loudness == 0, !isFlying else { return false }
        var index = 0
        while index < bands.count {
            if bands[index] != 0 { return false }
            index += 1
        }
        return true
    }

    init() { light(BeatField(), amount: 1) }

    mutating func update(beat: BeatField, values: [Float], amount: Float) {
        live = approach(live, beat.activity > 0.02 ? 1 : 0, dt: beat.dt, attack: 0.25, release: 0.28, snap: 4e-3)
        loudness = approach(loudness, beat.level * beat.activity, dt: beat.dt, attack: 0.10, release: 0.25, snap: 4e-3)
        var mean: Float = 0, index = 0
        while index < Self.bandCount {
            mean += BeatField.resample(values, index, of: Self.bandCount) / Float(Self.bandCount)
            index += 1
        }
        index = 0
        while index < Self.bandCount {
            // 拉開頻段之間的差距，很滿的音樂裡仍看得出一柱一柱的高低。
            let value = BeatField.resample(values, index, of: Self.bandCount)
            let target = BeatField.unit(value * 0.85 + (value - mean) * 0.9) * beat.activity
            bands[index] = approach(bands[index], target, dt: beat.dt, attack: 0.022, release: 0.15, snap: 4e-3)
            index += 1
        }
        let open = min(1.4, 0.34 * loudness + 0.85 * beat.kick * min(1.3, amount)) * (1 - 0.6 * beat.tension)
        shaft = approach(shaft, open, dt: beat.dt, attack: 0, release: 0.10, snap: 4e-3)
        let drop = beat.drop
        white = drop.strength > 0 ? drop.strength * (0.72 + 0.55 * exp(-drop.age / 0.16)) * (1 - Self.smooth(1.15, 1.85, drop.age)) : 0
        light(beat, amount: amount)
    }

    // MARK: - 每片玻璃

    private mutating func light(_ beat: BeatField, amount: Float) {
        let pieces = RoseLayout.pieces, drop = beat.drop, tension = beat.tension
        let kicks = beat.kicks.slots, ending = drop.strength > 0 ? 1 - Self.smooth(2.2, 2.38, drop.age) : 0
        let punch = 0.55 + 0.45 * amount
        isFlying = false
        var index = 0
        while index < pieces.count {
            let piece = pieces[index]
            let level = BeatField.sample(bands, at: piece.frequency)
            var glow: Float
            if piece.height >= 0 {
                // 尖拱窗：由底往上亮到這一柱的高度，頂端柔和。
                let reach = 0.03 + 1.02 * level
                glow = Self.smooth(-0.13, 0.13, reach - piece.height) * (0.75 + 0.85 * level) * min(1, level * 6)
            } else {
                glow = 1.75 * level * level.squareRoot()
            }
            // 大鼓的光由中心一圈圈往外跑，約 0.35 秒到玫瑰的外緣，再傳進尖拱窗。
            let delay = piece.reach < 1 ? piece.reach * 0.30 : 0.30 + (piece.reach - 1) * 0.10
            var slot = 0
            while slot < kicks.count {
                let kick = kicks[slot]
                let since = kick.age - delay
                if kick.strength > 0, since > -0.03, since < 0.9 {
                    let power = kick.strength * (0.35 + 0.65 * kick.strength) * (piece.reach < 1 ? 1 : 0.62)
                    glow += 2.1 * punch * power * (since < 0 ? 1 + since / 0.03 : exp(-since / 0.11))
                }
                slot += 1
            }
            // 張力：天色由外往內暗下來，最後只剩中心的圓章。
            var rest = 0.30 * piece.moon
            if tension > 0 {
                let dusk = tension * Self.smooth(0.95 - 0.85 * tension, 1.25 - 0.85 * tension, piece.reach + 0.05)
                glow *= 1 - 0.94 * dusk
                rest *= 1 - 0.72 * dusk
                if piece.reach < 0.16 { glow += 1.5 * tension * tension }
            }
            var flight: Float = 0, turn: Float = 0
            if drop.strength > 0 {
                flight = Self.flight(age: drop.age, reach: piece.reach)
                turn = piece.spin * flight + (flight > 0 ? piece.spin * 0.16 * sin(Float.pi * min(1, drop.age / Self.landing(piece.reach))) : 0)
                let landed = drop.age - Self.landing(piece.reach)
                if landed >= 0 {
                    glow += 0.9 * drop.strength * exp(-landed / 0.10) * ending
                    let wave = drop.age - Self.lastLanding - piece.reach * 0.085
                    if wave > 0 { glow += 3.4 * punch * drop.strength * exp(-wave / 0.12) * ending }
                }
                if flight > 0 { isFlying = true }
            }
            lights[piece.id] = SIMD4(rest + glow, flight > 0 ? 1 : 0, flight, turn)
            index += 1
        }
        flashes(beat, count: pieces.count, punch: punch)
    }

    /// 小鼓：幾片玻璃像刻面對到太陽一樣閃一下。
    private mutating func flashes(_ beat: BeatField, count: Int, punch: Float) {
        let snaps = beat.snaps.slots
        var slot = 0
        while slot < snaps.count {
            let snap = snaps[slot]
            if snap.strength > 0.25 {
                let power = snap.strength * snap.strength * 3.0 * punch * exp(-snap.age / 0.10)
                var n = 0
                while n < 4, power > 0.004 {
                    lights[RoseLayout.pieces[Self.facet(snap.seed, n)].id].x += n == 0 ? power : power * 0.55
                    n += 1
                }
            }
            slot += 1
        }
    }

    /// 第 n 片閃光的玻璃；同一下打擊永遠選到同樣幾片。
    static func facet(_ seed: Float, _ n: Int) -> Int {
        let count = RoseLayout.pieces.count
        return min(count - 1, Int(RoseLayout.hash(Int(seed * 100_003), 11 + n) * Float(count)))
    }

    // MARK: - 爆點的飛行

    /// 落定的時刻：最外側的尖拱窗先，玫瑰的中心最後。
    static func landing(_ reach: Float) -> Float { lastLanding - 0.62 * pow(min(1, reach / 2.7), 0.7) }

    /// 飛離窗框的量：猛然衝出，0.7 秒左右幾乎停在空中，再像倒帶一樣加速飛回、準時扣上。
    static func flight(age: Float, reach: Float) -> Float {
        let since = age - 0.055 * min(2.7, reach) + 0.017, land = landing(reach)
        guard since > 0, age < land else { return 0 }
        let out = (1 - exp(-since / 0.15)) * (0.93 + 0.07 * min(1, since))
        let start = max(0.82, land - 0.66)
        guard age > start else { return out }
        return out * (1 - pow((age - start) / (land - start), 2.3))
    }

    static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }
}
