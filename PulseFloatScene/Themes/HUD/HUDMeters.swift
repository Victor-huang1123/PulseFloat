import Foundation
import PulseFloatCore
import simd

/// 儀表上的數字與表頭：響度、最強的頻率、左右聲道、拍點環。全部量自這一幀的聲音，靜音後回到剛好是 0。
struct HUDMeters {
    /// 左右聲道 0...1（−48...0 dBFS）、峰值保持。
    private(set) var level = SIMD2<Float>.zero, hold = SIMD2<Float>.zero
    /// 拍點環的彗星走了多少 0...1（1 是沒有）、力道、亮度。
    private(set) var orbit: Float = 1, force: Float = 0, flare: Float = 0
    /// 小鼓把角與刻度彈開。
    private(set) var clack = TouchSpring()
    /// 大鼓把整片玻璃往外頂。
    private(set) var flex = TouchSpring()
    private(set) var decibels = "−∞", hertz = "– –", unit = "Hz"
    /// 每分鐘幾拍；聽不出規律或快要沒有聲音時是 nil。
    var beatsPerMinute: Int? { loudness > 0.05 ? tempo.beatsPerMinute : nil }
    private var tempo = HUDTempo()
    private var rests = SIMD2<Float>.zero, age: Float = 1, band = -1, loudness: Float = 0

    var isSettled: Bool { level == .zero && hold == .zero && orbit == 1 && flare == 0 && clack.isStill && flex.isStill && loudness == 0 }

    mutating func update(frame: SpectrumFrame, beat: BeatField, amount: Float) {
        let dt = beat.dt
        tempo.update(beat)
        let now = beat.activity > 0 ? Self.channels(frame, beat) : .zero
        var i = 0
        while i < 2 {
            level[i] = approach(level[i], now[i], dt: dt, attack: 0.02, release: 0.24, snap: 3e-3)
            if level[i] >= hold[i] { (hold[i], rests[i]) = (level[i], 0) } else {
                rests[i] += dt
                if rests[i] > 0.7 { hold[i] = max(level[i], hold[i] - dt * 0.9) }
            }
            i += 1
        }
        let push = min(1.35, 0.4 + 0.6 * amount)
        if let hit = beat.kickHit {
            if hit.strength > 0.35 { (orbit, force) = (0, hit.strength) }
            flare = max(flare, hit.strength * push)
            flex.velocity += 62 * hit.strength * push
        }
        if orbit < 1 { orbit = min(1, orbit + dt / 0.52) }
        flare = approach(flare, 0, dt: dt, attack: 0, release: 0.17, snap: 4e-3)
        if let hit = beat.snapHit { clack.velocity += 95 * hit.strength * push }
        clack.advance(dt: dt, frequency: 6.5, damping: 0.34, snap: 0.02)
        flex.advance(dt: dt, frequency: 3.4, damping: 0.42, snap: 0.02)
        read(frame, beat, dt: dt)
    }

    /// 兩個聲道的 RMS；來源沒有波形時用響度與平衡估計。
    private static func channels(_ frame: SpectrumFrame, _ beat: BeatField) -> SIMD2<Float> {
        guard !frame.wave.isEmpty else {
            let base = max(0, (beat.level * 60 - 12) / 48)
            return SIMD2(base * (1 - 0.3 * max(0, beat.balance)), base * (1 + 0.3 * min(0, beat.balance)))
        }
        var sum = SIMD2<Float>.zero, i = 0
        while i < frame.wave.count { let s = frame.wave[i]; sum += s * s; i += 1 }
        sum /= Float(frame.wave.count)
        func meter(_ power: Float) -> Float { power.isFinite && power > 1e-6 ? min(1, max(0, 1 + 10 * log10(power) / 48)) : 0 }
        return SIMD2(meter(sum.x), meter(sum.y))
    }

    /// 每秒最多更新 6 次，數字才讀得到。
    private mutating func read(_ frame: SpectrumFrame, _ beat: BeatField, dt: Float) {
        loudness = approach(loudness, beat.level, dt: dt, attack: 0.05, release: 0.25, snap: 2e-3)
        age += dt
        guard loudness > 0.02 else {
            (decibels, hertz, unit, band, age) = ("−∞", "– –", "Hz", -1, 1)
            return
        }
        guard age >= 1.0 / 6 else { return }
        age = 0
        decibels = Self.signed(loudness * 60 - 60)
        var best: Float = 0.05, index = -1, i = 0
        while i < frame.values.count { let v = BeatField.sample(frame.values, i); if v > best { (best, index) = (v, i) }; i += 1 }
        guard index >= 0 else { (hertz, unit, band) = ("– –", "Hz", -1); return }
        // 兩個差不多高的頻段輪流領先時，讀數留在原來那一個。
        if band >= 0, band < frame.values.count, BeatField.sample(frame.values, band) > best * 0.9 { index = band }
        band = index
        (hertz, unit) = Self.frequency(at: (Float(index) + 0.5) / Float(frame.values.count))
    }

    static func signed(_ value: Float) -> String { value < -0.05 ? "−" + String(format: "%.1f", -value) : "0.0" }

    /// 對數軸上的位置 0...1 → 顯示的頻率與單位。
    static func frequency(at x: Float) -> (String, String) {
        let hertz = 30 * pow(16000 / 30, x)
        return hertz < 1000 ? ("\(Int(hertz.rounded()))", "Hz") : (String(format: hertz < 9950 ? "%.2f" : "%.1f", hertz / 1000), "kHz")
    }

    /// 某個頻率現在有多大聲（dBFS）：直接由波形量那個頻段的能量（Goertzel），和畫面的自動增益無關。
    static func loudness(of wave: [SIMD2<Float>], at x: Float) -> Float? {
        guard wave.count >= 512 else { return nil }
        let count = Float(wave.count)
        var power: Float = 0, k = -1
        while k <= 1 {
            // 一個頻段約十分之一個倍頻程寬：量中央與兩側。
            let hertz = 30 * pow(16000 / 30, x) * (1 + 0.033 * Float(k)), omega = 2 * Float.pi * hertz / 48_000, c = 2 * cos(omega)
            var a: Float = 0, b: Float = 0, i = 0
            while i < wave.count {
                let window = 0.5 - 0.5 * cos(2 * .pi * Float(i) / count), sample = (wave[i].x + wave[i].y) * 0.5
                (a, b) = (sample * window + c * a - b, a)
                i += 1
            }
            power += max(0, a * a + b * b - c * a * b)
            k += 1
        }
        // Hann 窗的滿刻度正弦波是 0 dB。
        let level = 10 * log10(max(1e-12, power * 16 / (count * count) / 1.5))
        return level.isFinite ? min(0, max(-99, level)) : nil
    }
}
