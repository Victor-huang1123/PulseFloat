import Accelerate
import Foundation

/// 一段練習曲：前級算出來的每一格，以及每一格的答案。
struct Song {
    static let frames = 1_300
    static let seconds = Double(frames) / 100
    /// 每格 `NoteSpectrum.frameCount` 個，0...255。
    var features = [UInt8]()
    /// 每格三列各 88 個：剛按下（0 沒有、1 有、2 不計分）、正在響（同上）、多大聲（0...255）。
    var answers = [UInt8]()
    /// 驗證用：聲音、真的按過的鍵，以及太小聲或起音太慢、有沒有聽到都不計分的鍵。
    var audio = [Float](), strikes = [(time: Double, key: Int)](), optional = [(time: Double, key: Int)]()
}

/// 把曲子、樂器、鼓、房間混成一段聲音，同時記下每個鍵的音量當答案。每個執行緒一個。
final class Studio {
    private struct Oscillators {
        var re = SIMD8<Float>(), im = SIMD8<Float>(), cr = SIMD8<Float>(), ci = SIMD8<Float>()
        var frozenR = SIMD8<Float>(), frozenI = SIMD8<Float>(), dampR = SIMD8<Float>(), dampI = SIMD8<Float>(), step = SIMD8<Float>()
    }
    private struct Hit { var sample: Int, off: Int, key: Int, soft: Bool, voice: Bool }

    private static let count = Song.frames * NoteSpectrum.hop
    private static let log2n = 18
    private let setup = vDSP_create_fftsetup(18, FFTRadix(kFFTRadix2))
    private var mix = [Float](repeating: 0, count: count)
    private var energy = [Float](repeating: 0, count: Song.frames * 88)
    private var hits: [Hit] = []
    private var spectrum = NoteSpectrum(sampleRate: NoteSpectrum.rate)

    deinit { if let setup { vDSP_destroy_fftsetup(setup) } }

    /// only：指定的樂器獨奏；crowd：一定有鼓的樂團；talk：說話。
    enum Scene { case solo(Composer.Style?), other, band, empty, only(Instrument.Kind), crowd, talk }

    func record(seed: UInt64, scene fixed: Scene? = nil, keepsAudio: Bool = false) -> Song {
        var dice = Dice(seed), chance = dice.unit()
        let scene = fixed ?? { chance < 0.60 ? .solo(nil) : chance < 0.71 ? .other : chance < 0.94 ? .band : .empty }()
        chance = dice.unit()
        vDSP_vclr(&mix, 1, vDSP_Length(mix.count))
        vDSP_vclr(&energy, 1, vDSP_Length(energy.count))
        hits = []
        let start = dice.range(0.05, 0.7)
        switch scene {
        case .solo(let style): play(Instrument(.piano, &dice), style, start, 1, &dice)
        case .other: play(Instrument(dice.pick([.electric, .plucked, .plucked, .mallet, .mallet, .harpsichord, .synth, .sustained]), &dice), nil, start, 1, &dice)
        case .only(let kind): play(Instrument(kind, &dice), nil, start, 1, &dice)
        case .band, .crowd:
            play(Instrument(dice.chance(0.7) ? .piano : dice.pick([.electric, .plucked, .mallet, .synth]), &dice), nil, start, 1, &dice)
            if dice.chance(0.45) { play(Instrument(.bass, &dice), dice.chance(0.5) ? .melody : .repeats, start, dice.ratio(0.3, 1.5), &dice) }
            if dice.chance(0.25) { play(Instrument(.sustained, &dice), .hymn, start, dice.ratio(0.1, 0.6), &dice) }
            if dice.chance(0.3) { play(Instrument(.voice, &dice), .melody, start, dice.ratio(0.3, 1.5), &dice) }
        case .empty: break
        case .talk: Backing().talk(into: &mix, &dice)
        }
        let isEmpty: Bool, isCrowd: Bool
        if case .empty = scene { isEmpty = true } else { isEmpty = false }
        if case .crowd = scene { isCrowd = true } else { isCrowd = false }
        normalize(to: 0.25)
        if dice.chance(0.75) { color(&dice) }
        if dice.chance(0.7) { room(&dice) }
        let backing = Backing()
        if case .band = scene, dice.chance(0.85) { backing.drums(into: &mix, level: dice.ratio(0.06, 0.9), &dice) }
        if isCrowd { backing.drums(into: &mix, level: dice.ratio(0.12, 0.9), &dice) }
        if isEmpty, dice.chance(0.6) { backing.drums(into: &mix, level: 0.5, &dice) }
        if dice.chance(isEmpty ? 0.8 : 0.6) { backing.noise(into: &mix, level: isEmpty ? dice.ratio(0.0005, 0.3) : dice.ratio(0.00005, 0.012), &dice) }
        if dice.chance(0.25) { compress(&dice) }
        if dice.chance(0.3) { lowpass(dice.ratio(2_800, 7_500)) }
        if dice.chance(0.12) { let drive = Float(dice.ratio(1, 6)); for i in mix.indices { mix[i] = tanh(mix[i] * drive) } }
        normalize(to: amplitude(dice.chance(0.15) ? dice.range(-45, -20) : dice.range(-18, -0.5)))
        return finish(keepsAudio)
    }

    // MARK: - 彈奏

    private func play(_ instrument: Instrument, _ style: Composer.Style?, _ start: Double, _ gain: Double, _ dice: inout Dice) {
        var composer = Composer(seed: dice.next(), keys: instrument.keys)
        composer.write(from: start, to: Song.seconds - (dice.chance(0.3) ? dice.range(0.5, 3) : 0), style: style)
        let presses = composer.presses, chokes = dice.chance(0.6), rate = NoteSpectrum.rate
        for (index, press) in presses.enumerated() {
            var off = press.off
            if let pedal = composer.pedals.first(where: { $0.0 <= off && off < $0.1 }) { off = pedal.1 }
            let again = presses[(index + 1)...].first { $0.key == press.key }?.on ?? 1e9
            if chokes || instrument.kind == .voice { off = min(off, again) }
            let tone = instrument.tone(press.key, press.velocity, &dice)
            let first = Int(press.on * rate), last = Int(off * rate), level = gain * 0.1 * instrument.loudness(press.key, press.velocity)
            guard first < Self.count - 160, !tone.partials.isEmpty else { continue }
            hits.append(Hit(sample: first, off: Int(min(off, again) * rate), key: press.key, soft: tone.isSoft, voice: instrument.kind == .voice))
            sound(tone, press.key, Float(level), first, last)
            let struck = instrument.noise(&dice, released: false)
            burst(struck.0, first, Float(struck.1 * level))
            if dice.chance(0.7) { let released = instrument.noise(&dice, released: true); burst(released.0, last, Float(released.1 * level)) }
        }
    }

    private func burst(_ noise: [Float], _ at: Int, _ gain: Float) {
        for i in noise.indices where at + i < mix.count { mix[at + i] += noise[i] * gain }
    }

    private func sound(_ tone: Tone, _ key: Int, _ gain: Float, _ first: Int, _ last: Int) {
        var groups = [Oscillators](repeating: Oscillators(), count: (tone.partials.count + 7) / 8)
        for (i, p) in tone.partials.enumerated() {
            let g = i / 8, k = i % 8, c = cos(p.step), s = sin(p.step)
            groups[g].re[k] = Float(p.level) * gain
            groups[g].step[k] = Float(p.step)
            groups[g].cr[k] = Float(c * exp(-p.decay)); groups[g].ci[k] = Float(s * exp(-p.decay))
            groups[g].frozenR[k] = Float(c * exp(-tone.frozen)); groups[g].frozenI[k] = Float(s * exp(-tone.frozen))
            groups[g].dampR[k] = Float(c * exp(-p.damp)); groups[g].dampI[k] = Float(s * exp(-p.damp))
        }
        var active = groups.count, at = first, isFrozen = false, isDamped = false
        let total = Self.count, hop = NoteSpectrum.hop, freeze = tone.freeze == .max ? Int.max : first + tone.freeze, quiet = gain * gain * 1e-8
        mix.withUnsafeMutableBufferPointer { mix in
            groups.withUnsafeMutableBufferPointer { groups in
                while at < total && active > 0 {
                    var stop = min(total, (at / hop + 1) * hop)
                    if at < last { stop = min(stop, last) }
                    if at < freeze { stop = min(stop, freeze) }
                    if tone.vibrato > 0 { stop = min(stop, at + 40) }
                    var g = 0
                    if at >= last, !isDamped {
                        isDamped = true
                        while g < active { groups[g].cr = groups[g].dampR; groups[g].ci = groups[g].dampI; g += 1 }
                    } else if at >= freeze, !isFrozen, !isDamped {
                        isFrozen = true
                        while g < active { groups[g].cr = groups[g].frozenR; groups[g].ci = groups[g].frozenI; g += 1 }
                    }
                    if tone.vibrato > 0 {
                        // 每一小段把相位多轉或少轉一點。
                        let bend = Float(tone.vibrato * sin(tone.vibratoStep * Double(at - first)) * Double(stop - at))
                        g = 0
                        while g < active {
                            let angle = groups[g].step * bend, r = groups[g].re, m = groups[g].im
                            groups[g].re = r - m * angle
                            groups[g].im = m + r * angle
                            g += 1
                        }
                    }
                    var sum: Float = 0, i = at
                    while i < stop {
                        var wave = SIMD8<Float>.zero
                        g = 0
                        while g < active {
                            let o = groups[g], r = o.re * o.cr - o.im * o.ci, m = o.re * o.ci + o.im * o.cr
                            groups[g].re = r
                            groups[g].im = m
                            wave += m
                            g += 1
                        }
                        var y = wave.sum()
                        if i - first < tone.attack { let x = Float(i - first) / Float(tone.attack); y *= x * x * (3 - 2 * x) }
                        mix[i] += y
                        sum += y * y
                        i += 1
                    }
                    energy[at / hop * 88 + key] += sum / Float(hop)
                    at = stop
                    g = 0
                    while g < active {
                        if (groups[g].re * groups[g].re + groups[g].im * groups[g].im).max() < quiet {
                            active -= 1
                            groups[g] = groups[active]
                        } else { g += 1 }
                    }
                }
            }
        }
    }

    // MARK: - 混音

    private func normalize(to peak: Double) {
        var most: Float = 0
        vDSP_maxmgv(mix, 1, &most, vDSP_Length(mix.count))
        guard most > 1e-9 else { return }
        let scale = Float(peak) / most
        for i in mix.indices { mix[i] *= scale }
    }

    /// 幾個隨機的峰值等化。
    private func color(_ dice: inout Dice) {
        for _ in 0..<dice.int(1, 4) {
            let w = 2 * .pi * dice.ratio(50, 7_000) / NoteSpectrum.rate, gain = amplitude(dice.gauss() * 4.5 / 2), alpha = sin(w) / (2 * dice.ratio(0.4, 3))
            let a0 = 1 + alpha / gain, b0 = Float((1 + alpha * gain) / a0), b1 = Float(-2 * cos(w) / a0), b2 = Float((1 - alpha * gain) / a0), a2 = Float((1 - alpha / gain) / a0)
            var z1: Float = 0, z2: Float = 0
            for i in mix.indices {
                let x = mix[i], y = b0 * x + z1
                z1 = b1 * x - b1 * y + z2
                z2 = b2 * x - a2 * y
                mix[i] = y
            }
        }
    }

    private func lowpass(_ hz: Double) {
        let k = Float(1 - exp(-2 * .pi * hz / NoteSpectrum.rate))
        var a: Float = 0, b: Float = 0
        for i in mix.indices { a += k * (mix[i] - a); b += k * (a - b); mix[i] = b }
    }

    private func compress(_ dice: inout Dice) {
        var most: Float = 0
        vDSP_maxmgv(mix, 1, &most, vDSP_Length(mix.count))
        let threshold = most * Float(amplitude(-dice.range(8, 26))), power = Float(1 / dice.ratio(1.5, 8) - 1)
        let rise = Float(exp(-1 / (dice.ratio(0.0005, 0.02) * NoteSpectrum.rate))), fall = Float(exp(-1 / (dice.ratio(0.04, 0.4) * NoteSpectrum.rate)))
        var level: Float = 0, gain: Float = 1
        for i in mix.indices {
            let x = abs(mix[i]), k = x > level ? rise : fall
            level = k * level + (1 - k) * x
            if i % 16 == 0 { gain = level > threshold ? powf(level / threshold, power) : 1 }
            mix[i] *= gain
        }
    }

    /// 殘響：幾個早期反射加上越來越暗的尾巴。
    private func room(_ dice: inout Dice) {
        guard let setup else { return }
        let size = 1 << Self.log2n, half = size / 2, long = dice.ratio(0.15, 2.8), wet = dice.ratio(0.03, 0.9)
        let length = min(size - Self.count, Int(long * 1.1 * NoteSpectrum.rate)), build = dice.ratio(0.002, 0.04), dark = dice.range(0.2, 2.5)
        var impulse = [Float](repeating: 0, count: size), low = 0.0, square = 0.0
        for i in 0..<length {
            let t = Double(i) / NoteSpectrum.rate
            low += min(1, 0.9 * exp(-dark * t / long)) * (dice.gauss() - low)
            impulse[i] = Float(low * exp(-6.9 * t / long) * min(1, t / build))
        }
        for _ in 0..<dice.int(0, 10) { impulse[min(length - 1, Int(dice.ratio(0.0004, 0.06) * NoteSpectrum.rate))] += Float(dice.gauss() * 1.5) }
        for i in 0..<length { square += Double(impulse[i] * impulse[i]) }
        let scale = Float(wet / sqrt(max(1e-12, square)))
        for i in 0..<length { impulse[i] *= scale }
        impulse[0] += 1
        var dry = mix + [Float](repeating: 0, count: size - mix.count)
        var ar = [Float](repeating: 0, count: half), ai = ar, br = ar, bi = ar
        func split(_ x: inout [Float], _ r: inout [Float], _ m: inout [Float], _ body: (inout DSPSplitComplex, UnsafeMutablePointer<DSPComplex>) -> Void) {
            x.withUnsafeMutableBytes { raw in r.withUnsafeMutableBufferPointer { r in m.withUnsafeMutableBufferPointer { m in
                guard let x = raw.bindMemory(to: DSPComplex.self).baseAddress, let r = r.baseAddress, let m = m.baseAddress else { return }
                var z = DSPSplitComplex(realp: r, imagp: m)
                body(&z, x)
            } } }
        }
        let forward: (inout DSPSplitComplex, UnsafeMutablePointer<DSPComplex>) -> Void = { z, x in
            vDSP_ctoz(x, 2, &z, 1, vDSP_Length(half))
            vDSP_fft_zrip(setup, &z, 1, vDSP_Length(Self.log2n), FFTDirection(FFT_FORWARD))
        }
        split(&dry, &ar, &ai, forward)
        split(&impulse, &br, &bi, forward)
        let dc = ar[0] * br[0], top = ai[0] * bi[0]
        for i in 1..<half { let r = ar[i] * br[i] - ai[i] * bi[i]; ai[i] = ar[i] * bi[i] + ai[i] * br[i]; ar[i] = r }
        ar[0] = dc
        ai[0] = top
        split(&dry, &ar, &ai) { z, x in
            vDSP_fft_zrip(setup, &z, 1, vDSP_Length(Self.log2n), FFTDirection(FFT_INVERSE))
            vDSP_ztoc(&z, 1, x, 2, vDSP_Length(half))
        }
        let undo = 1 / Float(4 * size)
        for i in mix.indices { mix[i] = dry[i] * undo }
    }

    // MARK: - 答案

    private func finish(_ keepsAudio: Bool) -> Song {
        var song = Song(), frame = 0, index = 0
        song.features = [UInt8](repeating: 0, count: Song.frames * NoteSpectrum.frameCount)
        spectrum.reset()
        mix.withUnsafeBufferPointer { samples in
            while spectrum.advance(samples, &index), frame < Song.frames {
                let values = spectrum.frame
                for i in 0..<NoteSpectrum.frameCount { song.features[frame * NoteSpectrum.frameCount + i] = UInt8(values[i] * 255 + 0.5) }
                frame += 1
            }
        }
        // 低音一格裝不下一個週期，取前後三格最大的。
        var level = [Float](repeating: -160, count: Song.frames * 88), loud = [Float](repeating: -160, count: Song.frames), top: Float = -160
        for f in 0..<Song.frames {
            top -= 0.06
            for key in 0..<88 {
                let e = max(energy[f * 88 + key], f > 0 ? energy[(f - 1) * 88 + key] : 0, f + 1 < Song.frames ? energy[(f + 1) * 88 + key] : 0)
                guard e > 1e-14 else { continue }
                level[f * 88 + key] = 10 * log10(e)
                top = max(top, level[f * 88 + key])
            }
            loud[f] = top
        }
        song.answers = [UInt8](repeating: 0, count: Song.frames * 88 * 3)
        func set(_ f: Int, _ row: Int, _ key: Int, _ value: UInt8) {
            guard f >= 0, f < Song.frames, key >= 0, key < 88 else { return }
            let i = (f * 3 + row) * 88 + key
            // 「有」蓋過「不計分」，「不計分」蓋過「沒有」。
            if row < 2, song.answers[i] == 1 || (song.answers[i] == 2 && value == 0) { return }
            song.answers[i] = value
        }
        for hit in hits {
            let first = hit.sample / NoteSpectrum.hop, off = min(Song.frames, hit.off / NoteSpectrum.hop), key = hit.key
            let peak = (first..<min(Song.frames, first + 8)).map { level[$0 * 88 + key] }.max() ?? -160
            let isFaint = peak < loud[min(Song.frames - 1, first + 4)] - 30, time = Double(hit.sample) / NoteSpectrum.rate
            if hit.voice {
                for f in first - 2...max(first, off + 20) { for near in -1...1 { set(f, 0, key + near, 2); set(f, 1, key + near, 2) } }
            } else if hit.soft || isFaint {
                for f in first...first + 20 { set(f, 0, key, 2) }
            } else {
                // 按下後 50...90 毫秒內要認出來；更早一點認出來也不算錯。
                for f in [3, 4, 9] { set(first + f, 0, key, 2) }
                for f in 5...8 { set(first + f, 0, key, 1) }
            }
            if hit.voice || hit.soft || isFaint { song.optional.append((time, key)) } else { song.strikes.append((time, key)) }
            if hit.voice { continue }
            for f in first..<Song.frames {
                let here = level[f * 88 + key], floor = max(peak - 32, loud[f] - 36)
                if f >= off && (here < peak - 28 || f > off + 30) { break }
                if here < floor - 10 && f > first + 6 { break }
                let sure = f >= first + 5 && f < off && here > floor
                set(f, 1, key, sure ? 1 : 2)
                if sure { set(f, 2, key, UInt8(max(12, min(255, 255 * (1 - (loud[f] - here) / 40))))) }
            }
        }
        if keepsAudio { song.audio = mix }
        return song
    }
}
