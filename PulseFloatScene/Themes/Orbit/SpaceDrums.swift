import Foundation
import PulseFloatCore
import simd

/// 「軌道」與「星圖」的頻段彈簧一幀要積分幾步：平常兩步，掉到 28 fps 以下時加到三步。
/// 彈簧很硬，一步超過約 0.02 秒就會發散、被壓成 0。
func springSteps(_ dt: Float) -> Int { max(2, Int((dt / 0.018).rounded(.up))) }

/// 「軌道」與「星圖」共用的拍點動作：大鼓變成有重量的位移，並從重拍的間隔推測下一拍，讓畫面在拍點前先收一口氣（預備動作）。
/// 值型別；沒有聲音後所有包絡在 1 秒內歸零。
struct SpaceDrums: Sendable {
    /// 大鼓的位移包絡 0...1：約 40 ms 升到頂、0.3 秒回落，比瞬間跳起更像有重量的東西被推動。
    private(set) var thump: Float = 0
    /// 下一拍大鼓前的預備 0...1；拍子不穩時維持 0。
    private(set) var anticipation: Float = 0

    private var drive: Float = 0
    private var sinceKick: Float = 9
    private var period: Float = 0
    private var confidence: Float = 0

    var isAtRest: Bool { thump == 0 && drive == 0 && anticipation == 0 }

    mutating func update(_ beat: BeatField) {
        let dt = beat.dt
        sinceKick = min(9, sinceKick + dt)
        if let hit = beat.kickHit {
            drive = max(drive, hit.strength)
            // 拍子只從重拍學；貝斯的輕拍不算。
            if hit.strength > 0.5 {
                learn(interval: sinceKick)
                sinceKick = 0
            }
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
