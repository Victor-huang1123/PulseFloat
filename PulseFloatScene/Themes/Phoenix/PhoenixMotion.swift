import Foundation
import simd

/// 鳳凰的狀態：頻段、展翅程度、振翅。羽毛的位置是狀態的純函數，在 `encode` 時由 `PhoenixPlumage` 算出。
struct PhoenixMotion {
    /// 由左翼尖到右翼尖的頻段 0...1。
    private(set) var bands = [Float](repeating: 0, count: PhoenixLayout.flights)
    /// 展翅的程度：0 棲息、1 滑翔。
    private(set) var open: Float = 0
    /// 音樂在播放的程度；火焰、擺動、火星都乘上它。
    private(set) var live: Float = 0
    private(set) var loudness: Float = 0
    /// 雙翼收攏、燒成卵的程度。
    private(set) var gather: Float = 0
    /// 爆點那一幀的 `gather`；卵由這個狀態裂開。
    private(set) var shell: Float = 0
    /// 火焰往外流的相位（秒）；靜止時歸零，之後每次開始都一樣。連續播放時每 `flowPeriod` 秒繞回 0，用到它的圖樣都以此為週期。
    private(set) var flow: Double = 0
    private(set) var amount: Float = 1
    /// 每下大鼓的拍翅在不同延遲下的位移：第 n 格是延遲 n × `lagStep` 秒。往下拍為正，回彈為負。
    private(set) var strokes = [Float](repeating: 0, count: lagCount)
    private(set) var pulses = [Float](repeating: 0, count: lagCount)

    static let flowPeriod = 2560.0
    static let lagCount = 24
    static let lagStep: Float = 0.014

    var isSettled: Bool {
        guard live == 0, open == 0, loudness == 0, gather == 0, shell == 0 else { return false }
        var index = 0
        while index < bands.count {
            if bands[index] != 0 { return false }
            index += 1
        }
        return true
    }

    mutating func update(beat: BeatField, values: [Float], amount: Float) {
        self.amount = amount
        let on = beat.activity > 0.02
        live = approach(live, on ? 1 : 0, dt: beat.dt, attack: 0.25, release: 0.30, snap: 4e-3)
        open = approach(open, on ? 1 : 0, dt: beat.dt, attack: 0.40, release: 0.40, snap: 4e-3)
        loudness = approach(loudness, beat.level * beat.activity, dt: beat.dt, attack: 0.10, release: 0.25, snap: 4e-3)
        flow = live > 0 ? (flow + Double(beat.dt)).truncatingRemainder(dividingBy: Self.flowPeriod) : 0
        if beat.dropHit != nil {
            shell = gather
            gather = 0
        }
        // 卵的碎片在 0.4 秒內飛散，之後不再需要裂開前的姿勢。
        if beat.drop.strength == 0 || beat.drop.age > 0.45 { shell = 0 }
        // 收攏的路很長：張力停在半路時，最後的 0.002 就有將近一個像素，不能一次補滿。
        gather = approach(gather, beat.tension, dt: beat.dt, attack: 0.09, release: 0.30, snap: beat.tension > 0 ? 1e-4 : 2e-3)

        var mean: Float = 0, index = 0
        while index < bands.count {
            mean += BeatField.resample(values, index, of: bands.count) / Float(bands.count)
            index += 1
        }
        index = 0
        while index < bands.count {
            let value = BeatField.resample(values, index, of: bands.count)
            let target = BeatField.unit(value * 0.62 + (value - mean) * 1.5) * beat.activity
            bands[index] = approach(bands[index], target, dt: beat.dt, attack: 0.020, release: 0.17, snap: 4e-3)
            index += 1
        }
        stroke(beat)
    }

    private mutating func stroke(_ beat: BeatField) {
        let kicks = beat.kicks.slots, punch = 0.45 + 0.55 * min(1.5, amount)
        var lag = 0
        while lag < Self.lagCount {
            let delay = Float(lag) * Self.lagStep
            var swing: Float = 0, heat: Float = 0, slot = 0
            while slot < kicks.count {
                let kick = kicks[slot]
                // 多給一幀的時間：打下的那一幀翅膀已經在動。
                let since = kick.age - delay + 0.022
                if kick.strength > 0, since > 0 {
                    let power = kick.strength * (0.25 + 0.75 * kick.strength) * punch
                    swing += power * Self.beatCurve(since)
                    heat += power * min(1, since / 0.02) * exp(-since / 0.10)
                }
                slot += 1
            }
            strokes[lag] = swing / (1 + 0.28 * abs(swing))
            pulses[lag] = min(1.6, heat)
            lag += 1
        }
    }

    /// 往下一拍：約 80 ms 到底，回彈時略微超過原位，0.8 秒內停住。
    static func beatCurve(_ t: Float) -> Float {
        let down = t / 0.080
        let recoil = max(0, t - 0.16) / 0.13
        return down * exp(1 - down) - 0.26 * recoil * exp(1 - recoil)
    }

    private static func lookup(_ table: [Float], _ delay: Float) -> Float {
        let x = min(Float(lagCount) - 1.001, max(0, delay / lagStep)), i = Int(x)
        return table[i] + (table[i + 1] - table[i]) * (x - Float(i))
    }

    /// 延遲 delay 秒的拍翅位移與熱度：越靠翼尖越晚。
    func swing(_ delay: Float) -> Float { Self.lookup(strokes, delay) }
    func pulse(_ delay: Float) -> Float { Self.lookup(pulses, delay) }

    static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }
}
