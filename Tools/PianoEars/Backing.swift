import Foundation

/// 不算音符的聲音：鼓組、噪音、交流哼聲。
struct Backing {
    private let rate = NoteSpectrum.rate

    private func add(_ mix: inout [Float], _ at: Double, _ seconds: Double, _ body: (Int, Double) -> Double) {
        let first = Int(at * rate)
        for i in 0..<Int(seconds * rate) where first + i < mix.count && first + i >= 0 { mix[first + i] += Float(body(i, Double(i) / rate)) }
    }

    /// 敲一片鈸：幾十個不成倍數的頻率各自衰減，再混一點噪音。仔細聽有音高，但不算音符。
    private func cymbal(ring: Double, _ dice: inout Dice) -> [Float] {
        let count = Int(min(2.5, ring * 5) * rate), tilt = dice.range(0, 12), hiss = dice.ratio(0.1, 3)
        var out = [Double](repeating: 0, count: count), last = 0.0
        for _ in 0..<dice.int(6, 36) {
            let hz = dice.ratio(240, 7_400), turn = 2 * .pi * hz / rate, fade = exp(-1 / (ring * exp(dice.gauss() * 0.5) * rate))
            let c = cos(turn) * fade, s = sin(turn) * fade, level = amplitude(tilt * log2(hz / 2_000) + dice.gauss() * 6), phase = dice.unit() * 2 * .pi
            var x = level * cos(phase), y = level * sin(phase)
            for i in 0..<count { (x, y) = (x * c - y * s, x * s + y * c); out[i] += y }
        }
        for i in 0..<count {
            let n = dice.gauss()
            out[i] += hiss * (n - 0.8 * last) * exp(-Double(i) / (ring * rate))
            last = n
        }
        let start = out.prefix(480), power = sqrt(start.reduce(0) { $0 + $1 * $1 } / Double(max(1, start.count)))
        return out.map { Float($0 / max(1e-9, power)) }
    }

    /// 一整套隨機的鼓打滿全曲；level 是大鼓的振幅。
    func drums(into mix: inout [Float], level: Double, _ dice: inout Dice) {
        let kick = (dice.ratio(38, 70), dice.ratio(90, 400), dice.ratio(0.008, 0.05), dice.ratio(0.05, 0.4))
        let snare = (dice.ratio(150, 330), dice.ratio(0.03, 0.14), dice.ratio(0.05, 0.22), dice.range(0.1, 0.8))
        let hat = (dice.ratio(0.01, 0.06), dice.range(0.03, 0.5), dice.range(0.2, 0.98)), beat = dice.ratio(0.3, 0.7)
        // 一片合起來的、一片打開的、一片碎音鈸；其餘的鼓組用純噪音代替。
        let plates = dice.chance(0.7) ? [hat.0, dice.ratio(0.08, 0.8), dice.ratio(0.4, 1.8)].map { cymbal(ring: $0, &dice) } : [], open = dice.range(0.02, 0.6)
        func strike(_ plate: [Float], _ at: Double, _ gain: Double) {
            let first = Int(at * rate)
            for i in plate.indices where first + i < mix.count { mix[first + i] += plate[i] * Float(gain) }
        }
        let steps = dice.pick([2, 4, 4, 3]), busy = dice.range(0.05, 0.5), crash = dice.ratio(0.4, 1.8), tom = dice.ratio(70, 200)
        let seconds = Double(mix.count) / rate
        var time = dice.range(0, 0.4), step = 0
        while time < seconds {
            let onBeat = step % steps == 0, count = step / steps
            if (onBeat && count % 2 == 0) || dice.chance(busy * 0.4) {
                var phase = 0.0
                let v = level * dice.range(0.7, 1)
                add(&mix, time, kick.3 * 4) { i, t in
                    phase += 2 * .pi * (kick.0 + kick.1 * exp(-t / kick.2)) / rate
                    return v * sin(phase) * exp(-t / kick.3) * min(1, Double(i) / 8)
                }
            }
            if (onBeat && count % 2 == 1) || dice.chance(busy * 0.15) {
                let v = level * dice.range(0.4, 0.9)
                var low = 0.0
                add(&mix, time, 0.6) { _, t in
                    let n = dice.gauss()
                    low += 0.55 * (n - low)
                    return v * (snare.3 * sin(2 * .pi * snare.0 * t) * exp(-t / snare.1) + (1 - snare.3) * 0.6 * (n - 0.5 * low) * exp(-t / snare.2))
                }
            }
            if dice.chance(0.3 + busy), !plates.isEmpty {
                strike(plates[dice.chance(open) ? 1 : 0], time, level * hat.1 * dice.range(0.2, 0.6))
            } else if dice.chance(0.3 + busy) {
                let v = level * hat.1 * dice.range(0.4, 1), tau = dice.chance(0.1) ? 0.2 : hat.0
                var last = 0.0
                add(&mix, time, tau * 6) { _, t in
                    let n = dice.gauss(), high = n - hat.2 * last
                    last = n
                    return v * 0.5 * high * exp(-t / tau)
                }
            }
            if dice.chance(0.012), !plates.isEmpty {
                strike(plates[2], time, level * dice.range(0.08, 0.35))
            } else if dice.chance(0.012) {
                let v = level * dice.range(0.2, 0.6)
                var last = 0.0
                add(&mix, time, crash * 4) { _, t in let n = dice.gauss(), high = n - 0.7 * last; last = n; return v * 0.5 * high * exp(-t / crash) }
            }
            if dice.chance(busy * 0.12) {
                let v = level * dice.range(0.4, 0.9), hz = tom * dice.pick([1, 1.3, 1.6, 2]), tau = dice.ratio(0.05, 0.25)
                var phase = 0.0
                add(&mix, time, tau * 5) { _, t in phase += 2 * .pi * hz * (1 + 0.4 * exp(-t / 0.03)) / rate; return v * sin(phase) * exp(-t / tau) }
            }
            step += 1
            time += beat / Double(steps) + dice.gauss() * 0.003
        }
    }

    /// 白、粉紅或棕噪音，有時加上 50／60 Hz 的哼聲；level 是均方根。
    func noise(into mix: inout [Float], level: Double, _ dice: inout Dice) {
        let color = dice.pick([0.0, 0.7, 0.95, 0.99]), scale = level * sqrt(1 - color * color)
        var state = 0.0
        for i in mix.indices {
            state = color * state + dice.gauss()
            mix[i] += Float(state * scale)
        }
        guard dice.chance(0.25) else { return }
        let hz = dice.pick([50.0, 60.0]), hum = level * dice.ratio(0.5, 8)
        let tones = (1...8).map { (2 * Double.pi * hz * Double($0) / rate, hum * dice.unit() / Double($0), dice.unit() * 6) }
        for i in mix.indices { for tone in tones { mix[i] += Float(tone.1 * sin(tone.0 * Double(i) + tone.2)) } }
    }

    /// 像說話的聲音：音高滑來滑去的嗓音經過會動的共振峰，夾著氣音與停頓；一到三個人。
    func talk(into mix: inout [Float], _ dice: inout Dice) {
        for _ in 0..<dice.pick([1, 1, 1, 2, 3]) {
            let base = dice.ratio(80, 280), tract = dice.range(0.85, 1.2), level = dice.ratio(0.3, 1), seconds = Double(mix.count) / rate
            var phase = 0.0, pitch = base, time = dice.range(0, 0.6), breath = 0.0
            var centers = [500.0, 1_500, 2_600], states = [(Double, Double)](repeating: (0, 0), count: 3)
            while time < seconds {
                let length = dice.ratio(0.06, 0.32), isVoiced = dice.chance(0.78), to = base * exp(dice.gauss() * 0.22), loud = level * dice.ratio(0.3, 1)
                let next = [dice.ratio(270, 850) * tract, dice.ratio(800, 2_400) * tract, dice.ratio(2_200, 3_400) * tract]
                let first = Int(time * rate), count = Int(length * rate)
                var turn = [0.0, 0, 0], fade = [0.0, 0, 0], gain = [0.0, 0, 0]
                for i in 0..<count where first + i < mix.count {
                    if i % 32 == 0 {
                        pitch += (to - pitch) * 0.04
                        for k in 0..<3 {
                            centers[k] += (next[k] - centers[k]) * 0.05
                            let r = exp(-.pi * (60 + 0.06 * centers[k]) / rate)
                            turn[k] = 2 * r * cos(2 * .pi * centers[k] / rate)
                            fade[k] = -r * r
                            gain[k] = (1 - r) / Double(k + 1)
                        }
                    }
                    let n = dice.gauss()
                    phase += pitch / rate
                    if phase >= 1 { phase -= 1 }
                    breath = 0.6 * breath + 0.4 * n
                    let pulse: Double = phase < 0.1 ? 6 : -0.6, source: Double = isVoiced ? pulse + 0.1 * n : n - breath
                    var sum = 0.0
                    for k in 0..<3 {
                        let y = turn[k] * states[k].0 + fade[k] * states[k].1 + gain[k] * source
                        states[k] = (y, states[k].0)
                        sum += y
                    }
                    let swell = sqrt(sin(.pi * (Double(i) + 0.5) / Double(count)))
                    mix[first + i] += Float(sum * loud * swell)
                }
                time += length * dice.range(0.85, 1.1) + (dice.chance(0.16) ? dice.ratio(0.1, 0.9) : 0)
            }
        }
    }
}
