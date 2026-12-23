import Foundation
import PulseFloatCore
import simd

/// 「軌道」與「星圖」共用的鼓點分辨：直接看低頻段與高頻段各自的上升量，把大鼓與 hi-hat／小鼓分開，
/// 並從大鼓的間隔推測下一拍，讓畫面在拍點前先收一口氣（預備動作）。
/// 值型別；沒有聲音後所有包絡在 1 秒內歸零。
struct SpaceDrums: Sendable {
    /// 這一幀的大鼓強度 0...1（沒有時為 nil）。
    private(set) var kickHit: Float?
    /// 這一幀的高頻起音強度 0...1（沒有時為 nil）。
    private(set) var trebleHit: Float?
    /// 大鼓的位移包絡 0...1：約 40 ms 升到頂、0.3 秒回落，比瞬間跳起更像有重量的東西被推動。
    private(set) var thump: Float = 0
    /// 下一拍大鼓前的預備 0...1；拍子不穩時維持 0。
    private(set) var anticipation: Float = 0
    /// 大鼓累計次數（決定每一拍的變化）。
    private(set) var kickCount = 0

    private var previous: [Float] = []
    private var lowPeak: Float = 0.05
    private var highPeak: Float = 0.05
    private var drive: Float = 0
    private var sinceKick: Float = 9
    private var sinceTreble: Float = 9
    private var period: Float = 0
    private var confidence: Float = 0

    var isAtRest: Bool { thump == 0 && drive == 0 && anticipation == 0 && kickHit == nil && trebleHit == nil }

    mutating func update(values: [Float], beat: BeatField) {
        let dt = beat.dt, count = values.count
        kickHit = nil
        trebleHit = nil
        sinceKick = min(9, sinceKick + dt)
        sinceTreble = min(9, sinceTreble + dt)
        if previous.count != count { previous = [Float](repeating: 0, count: count) }

        var low: Float = 0, high: Float = 0
        let lowEnd = max(1, count / 3), highStart = count - lowEnd
        var index = 0
        while index < count {
            let value = BeatField.sample(values, index)
            let rise = max(0, value - previous[index])
            if index < lowEnd { low += rise } else if index >= highStart { high += rise }
            previous[index] = value
            index += 1
        }
        low /= Float(lowEnd)
        high /= Float(lowEnd)
        // 門檻跟著最近幾秒的最大上升量走，安靜的歌也抓得到鼓點。
        let forget = exp(-dt / 3.5)
        lowPeak = max(0.03, low, lowPeak * forget)
        highPeak = max(0.03, high, highPeak * forget)

        if beat.activity > 0.05, beat.bass > 0.12, low > max(0.012, lowPeak * 0.42), sinceKick > 0.17 {
            let strength = min(1, (0.55 + 0.45 * low / lowPeak) * (0.55 + 0.55 * beat.bass))
            kickHit = strength
            kickCount &+= 1
            learn(interval: sinceKick)
            sinceKick = 0
            drive = max(drive, strength)
        }
        if beat.activity > 0.05, high > max(0.012, highPeak * 0.4), sinceTreble > 0.12 {
            trebleHit = min(1, 0.35 + 0.65 * high / highPeak)
            sinceTreble = 0
        }

        drive *= exp(-dt / 0.16)
        if drive < 0.002 { drive = 0 }
        thump = approach(thump, drive, dt: dt, attack: 0.02, release: 0.05)

        var gather: Float = 0
        if confidence > 0, period > 0.2, beat.activity > 0.4 {
            let phase = sinceKick / period
            if phase < 1.12 { gather = confidence * simd_smoothstep(0.7, 1, phase) }
        }
        anticipation = approach(anticipation, gather, dt: dt, attack: 0.03, release: 0.05)
    }

    private mutating func learn(interval: Float) {
        guard interval < 1.6 else {
            period = 0
            confidence = 0
            return
        }
        if period > 0, abs(interval - period) < period * 0.12 {
            period += (interval - period) * 0.3
            confidence = min(1, confidence + 0.34)
        } else {
            period = interval
            confidence = 0
        }
    }
}
