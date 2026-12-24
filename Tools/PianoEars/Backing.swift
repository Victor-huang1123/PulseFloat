import Foundation

/// 不算音符的聲音：鼓組、噪音、交流哼聲。
struct Backing {
    private let rate = NoteSpectrum.rate

    private func add(_ mix: inout [Float], _ at: Double, _ seconds: Double, _ body: (Int, Double) -> Double) {
        let first = Int(at * rate)
        for i in 0..<Int(seconds * rate) where first + i < mix.count && first + i >= 0 { mix[first + i] += Float(body(i, Double(i) / rate)) }
    }

    /// 一整套隨機的鼓打滿全曲；level 是大鼓的振幅。
    func drums(into mix: inout [Float], level: Double, _ dice: inout Dice) {
        let kick = (dice.ratio(38, 70), dice.ratio(90, 400), dice.ratio(0.008, 0.05), dice.ratio(0.05, 0.4))
        let snare = (dice.ratio(150, 330), dice.ratio(0.03, 0.14), dice.ratio(0.05, 0.22), dice.range(0.1, 0.8))
        let hat = (dice.ratio(0.01, 0.06), dice.range(0.03, 0.5), dice.range(0.2, 0.98)), beat = dice.ratio(0.3, 0.7)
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
            if dice.chance(0.3 + busy) {
                let v = level * hat.1 * dice.range(0.4, 1), tau = dice.chance(0.1) ? 0.2 : hat.0
                var last = 0.0
                add(&mix, time, tau * 6) { _, t in
                    let n = dice.gauss(), high = n - hat.2 * last
                    last = n
                    return v * 0.5 * high * exp(-t / tau)
                }
            }
            if dice.chance(0.012) {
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
}
