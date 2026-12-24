import Foundation
import PulseFloatCore
import simd

/// 演唱會的狀態：頻段、燈光程式的進度、手燈的擺動與雷射。停下來時全部回到同一個起點。
struct ConcertMotion {
    static let bandCount = 64, waveCount = 128, lookCount = 6
    /// 雷射一次掃出的時間（秒）。
    static let laserLife: Float = 0.34

    struct Laser {
        var age: Float = 0
        var strength: Float = 0
        var seed: Float = 0
    }

    /// 0 散場...1 演出中。
    private(set) var show: Float = 0
    private(set) var tension: Float = 0
    /// 中央 LED 牆暗下來的程度：跟著張力變暗，爆點時比燈光晚三、四幀才亮，全場不會在同一幀一起跳亮。
    private(set) var blackout: Float = 0
    /// 大鼓讓燈頭彈開的量。
    private(set) var punch: Float = 0
    /// 燈光掃動的相位（弧度）；大鼓會推它一把。
    private(set) var phase: Float = 0
    /// 手燈左右擺動的位置與速度；大鼓換邊。
    private(set) var sway: Float = 0
    private(set) var swaySpeed: Float = 0
    private var side: Float = 1
    private var sinceSwing: Float = 10
    /// 目前與上一個燈光造型，以及換過來多久（秒）。
    private(set) var look = 0
    private(set) var previousLook = 0
    private(set) var lookAge: Float = 10
    private var beatsInLook = 0
    private var dropPending = false
    /// 左、右兩側的雷射。
    private(set) var lasers = [Laser(), Laser()]
    private var laserSide = 0
    private var sinceLaser: Float = 10
    /// 頻段與波形，依序放在同一個陣列直接上傳。
    private(set) var signal = [Float](repeating: 0, count: bandCount + waveCount)
    private var settled = true

    var isAtRest: Bool { settled }

    /// 位置 0...1（左低右高）的頻段音量。
    func band(_ position: Float) -> Float {
        let x = min(1, max(0, position)) * Float(Self.bandCount - 1), i = Int(x), j = min(Self.bandCount - 1, i + 1)
        return signal[i] + (signal[j] - signal[i]) * (x - Float(i))
    }

    mutating func update(frame: SpectrumFrame, beat: BeatField) {
        let dt = beat.dt, playing = beat.activity > 0
        settled = false
        show = approach(show, playing ? 1 : 0, dt: dt, attack: 0.3, release: 0.42, snap: 4e-3)
        tension = beat.dropHit != nil ? 0 : approach(tension, beat.tension, dt: dt, attack: 0.06, release: 0.3, snap: 3e-3)
        blackout = max(tension, approach(blackout, tension, dt: dt, attack: 0.045, release: 0.045, snap: 3e-3))
        punch *= exp(-dt / 0.15)
        if punch < 0.003 { punch = 0 }
        punch = max(punch, pow(beat.kickNow, 1.5))
        phase = (phase + dt * (0.42 + 0.5 * beat.energy + 2.2 * punch)).truncatingRemainder(dividingBy: 40 * .pi)
        updateSway(beat, playing: playing)
        updateLook(beat)
        updateLasers(beat)
        updateSignal(frame, dt: dt, playing: playing)
        if beat.isAtRest && show == 0 && blackout == 0 && quiet { self = ConcertMotion() }
    }

    private var quiet: Bool {
        guard punch == 0, lasers[0].strength == 0, lasers[1].strength == 0, sway == 0, swaySpeed == 0 else { return false }
        var i = 0
        while i < signal.count {
            if signal[i] != 0 { return false }
            i += 1
        }
        return true
    }

    private mutating func updateSway(_ beat: BeatField, playing: Bool) {
        sinceSwing = min(10, sinceSwing + beat.dt)
        if beat.kickNow > 0.45, sinceSwing > 0.3 {
            side = -side
            sinceSwing = 0
        }
        // 沒有鼓的段落慢慢搖，不停在一邊。
        let slow = beat.wave(1.7), blend = min(1, max(0, (sinceSwing - 0.9) / 0.8))
        let target = playing ? (side + (slow - side) * blend) * (1 - 0.92 * tension) : 0
        // 半隱式積分，dt 0.05 也穩定。
        let omega: Float = playing ? 7.5 : 5, damping: Float = playing ? 0.8 : 1
        swaySpeed = (swaySpeed + beat.dt * omega * omega * (target - sway)) / (1 + 2 * damping * omega * beat.dt)
        sway += swaySpeed * beat.dt
        if !playing, abs(sway) < 0.004, abs(swaySpeed) < 0.03 {
            sway = 0
            swaySpeed = 0
        }
    }

    private mutating func updateLook(_ beat: BeatField) {
        lookAge = min(60, lookAge + beat.dt)
        if beat.dropHit != nil { dropPending = true }
        if beat.kickNow >= 0.5 { beatsInLook += 1 }
        // 爆點的大扇形收回來時接到新的造型。
        if dropPending, beat.drop.age > 1.2 || beat.drop.strength == 0 {
            dropPending = false
            change(to: 0)
        } else if beat.kickHit != nil, beat.drop.strength == 0, tension < 0.2, beatsInLook >= (look % 2 == 0 ? 16 : 12) || (lookAge > 11 && beatsInLook > 3) {
            change(to: (look + 1) % Self.lookCount)
        }
    }

    private mutating func change(to next: Int) {
        previousLook = look
        look = next
        lookAge = 0
        beatsInLook = 0
    }

    private mutating func updateLasers(_ beat: BeatField) {
        var i = 0
        while i < 2 {
            if lasers[i].strength > 0 {
                lasers[i].age += beat.dt
                if lasers[i].age >= Self.laserLife { lasers[i] = Laser() }
            }
            i += 1
        }
        sinceLaser = min(10, sinceLaser + beat.dt)
        guard let hit = beat.snapHit, hit.strength > 0.5, sinceLaser > 0.3, tension < 0.3 else { return }
        laserSide = 1 - laserSide
        lasers[laserSide] = Laser(age: 0, strength: hit.strength, seed: hit.seed)
        sinceLaser = 0
    }

    private mutating func updateSignal(_ frame: SpectrumFrame, dt: Float, playing: Bool) {
        var i = 0
        while i < Self.bandCount {
            let target = playing ? BeatField.resample(frame.values, i, of: Self.bandCount) : 0
            signal[i] = approach(signal[i], target, dt: dt, attack: 0.014, release: 0.13, snap: 3e-3)
            i += 1
        }
        // 波形每格取平均（低通），再乘上固定增益；大螢幕上的線才不會是一團雜訊。
        let stride = frame.wave.count / Self.waveCount
        i = 0
        while i < Self.waveCount {
            var sum: Float = 0
            var k = 0
            while playing, k < stride {
                let s = frame.wave[i * stride + k]
                if s.x.isFinite, s.y.isFinite { sum += s.x + s.y }
                k += 1
            }
            let target = stride > 0 ? min(1, max(-1, sum / Float(2 * stride) * 1.6)) : 0
            let slot = Self.bandCount + i
            signal[slot] = playing && stride > 0 ? signal[slot] + (target - signal[slot]) * 0.3 : approach(signal[slot], 0, dt: dt, attack: 0.1, release: 0.1, snap: 3e-3)
            i += 1
        }
        // 沿著時間軸再磨平一次。
        i = Self.bandCount + 1
        while playing, i < signal.count - 1 {
            signal[i] = signal[i] * 0.5 + (signal[i - 1] + signal[i + 1]) * 0.25
            i += 1
        }
    }

    static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }
}
