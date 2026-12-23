import Foundation
import Metal
import PulseFloatCore
import simd

/// 「儀表」：太空船儀表板。前景頻譜是白熱的燈絲，後面是退向遠方的頻譜歷史；
/// 大鼓從低頻端送出光包，沿外框電路跑到節點與右上的儀表，準星同時喀地轉一格再回彈。
@MainActor
final class HUDTheme: GPUTheme {
    /// 與 MSL 的 `Plot` 逐位元相同；欄位說明見 `HUDShaders`。
    private struct PlotUniforms: BitwiseCopyable {
        var view, area, depth, ring, tone: SIMD4<Float>
        var color0, color1, color2, deep, marks0, marks1: SIMD4<Float>
    }

    private struct Inks {
        /// 中間明度的線色：深淺桌布都看得到，不需要外框。
        var line = SIMD3<Float>(repeating: 0.5)
        var text = SIMD3<Float>(repeating: 1)
        var glass = SIMD3<Float>(repeating: 0)
    }

    private static let frequencies: [(hertz: Float, label: String)] = [(60, "60"), (250, "250"), (1000, "1k"), (4000, "4k"), (16000, "16k")]
    private static let gaugeStart: Float = 0.75 * .pi, gaugeSweep: Float = 1.5 * .pi

    private let context: GPUContext
    private let canvas: Canvas2D
    private let bloom: GlowPass
    private let dataRing: GPURing
    private var settings = SceneSettings()
    private var palette = Palette(.aurora)
    private var inks = Inks()
    private var beat = BeatField()
    private var spectrum = HUDSpectrum()
    private var circuit = HUDCircuit()
    /// 視窗大小決定的版面；`layout` 是這一幀的版面，張力時往中央收。
    private var home = HUDLayout()
    private var layout = HUDLayout()
    private let stage: HUDStage
    private var lock = HUDLock()
    /// 外框與讀數畫在哪裡：平常是 0，爆點時三片玻璃各佔貼圖的一段。
    private var frameRise: Float = 0, headerRise: Float = 0
    private var glowSource: (any MTLTexture)?
    private var bandCount = 1

    /// x 指針 0...1、y 準星角度（以四分之一圈為單位，每個大鼓轉一格）。
    private var needle = SIMD2<Float>(0, 0), needleVelocity = SIMD2<Float>(0, 0)
    private var reticleTarget: Float = 0
    private var flare: Float = 0
    private var level: Float = 0
    private var groups = SIMD4<Float>(repeating: 0)
    private var readoutAge: Float = 1
    private var peakBand = -1
    private var decibels = "−∞", peakHertz = "---"
    private var isSettled = true

    init(context: GPUContext) {
        self.context = context
        canvas = Canvas2D(context: context)
        bloom = GlowPass(context: context)
        stage = HUDStage(context: context)
        dataRing = GPURing(device: context.device, label: "hud spectrum")
    }

    var isAtRest: Bool { beat.isAtRest && isSettled }
    var ownsDrop: Bool { true }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        palette = Palette(settings.palette)
        let hue = palette.simd(at: 0.55)
        inks.line = Self.toned(hue, luma: 0.47)
        inks.text = lifted(palette.simd(at: 0.3), 0.72)
        inks.glass = hue * 0.10 + SIMD3(0.012, 0.016, 0.030)
    }

    /// 保留色相、把明度移到 luma。
    private static func toned(_ color: SIMD3<Float>, luma target: Float) -> SIMD3<Float> {
        let weights = SIMD3<Float>(0.2126, 0.7152, 0.0722), l = max(0.02, simd_dot(color, weights))
        return l > target ? color * (target / l) : lifted(color, (target - l) / (1 - l + 1e-3))
    }

    // MARK: - 狀態

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        let dt = beat.dt, amount = settings.effects.amount
        bandCount = max(1, frame.values.count)
        lock.update(beat)
        spectrum.update(frame: frame, beat: beat, amount: amount)
        circuit.update(beat)
        level = approach(level, beat.level, dt: dt, attack: 0.05, release: 0.22, snap: 2e-3)
        let force = min(1.3, 0.4 + 0.6 * amount)
        flare = approach(max(flare, beat.kickNow * 0.9 * force, circuit.arrival * 0.7 * force), 0, dt: dt, attack: 0, release: 0.20, snap: 4e-3)
        let wanted = SIMD4(energy(frame, 0, 0.18), energy(frame, 0.18, 0.45), energy(frame, 0.45, 0.72), energy(frame, 0.72, 1))
        var g = 0
        while g < 4 { groups[g] = approach(groups[g], wanted[g], dt: dt, attack: 0.03, release: 0.22, snap: 2e-3); g += 1 }

        // 指針跟著低音，大鼓時被踢過頭再晃回來；準星每次轉四分之一圈。
        needleVelocity += SIMD2(9 * beat.kickNow * min(1.3, amount), 0)
        if beat.kickNow > 0.35 { reticleTarget += 1 }
        let bass = beat.bass < 0.004 ? 0 : beat.bass
        // 爆點：指針打到底、停住一秒。
        let pinned = beat.drop.strength > 0 && beat.drop.age < 1.15
        if beat.dropHit != nil { flare = max(flare, 1.3 * force) }
        needle = Self.spring(needle, &needleVelocity, target: SIMD2(pinned ? 1 : bass * 0.86, reticleTarget), omega: SIMD2(24, 21), damping: SIMD2(0.30, 0.42), dt: dt)
        needle.x = min(1.06, max(-0.04, needle.x))
        // 四段短弧每四分之一圈重合一次：扣掉整格，整天播放下來 Float 才不會失去精度（準星跳格、永遠停不下來）。
        let turns = needle.y.rounded(.down)
        if turns >= 1 {
            needle.y -= turns
            reticleTarget -= turns
        }
        let still = abs(needle.x) < 2e-3 && abs(needle.y - reticleTarget) < 2e-3 && simd_length(needleVelocity) < 0.02
        if beat.isAtRest && still {
            needle = .zero
            needleVelocity = .zero
            reticleTarget = 0
        }
        updateReadouts(frame, dt: dt)
        isSettled = needle == .zero && needleVelocity == .zero && flare == 0 && level == 0 && groups == .zero
            && spectrum.isSettled && circuit.isSettled && lock.amount == 0
    }

    /// 一段頻率的能量：平均與最大值各半。
    private func energy(_ frame: SpectrumFrame, _ from: Float, _ to: Float) -> Float {
        let n = frame.values.count
        guard n > 0 else { return 0 }
        let start = min(n - 1, Int(from * Float(n))), end = min(n, max(start + 1, Int(to * Float(n))))
        var sum: Float = 0, top: Float = 0
        var i = start
        while i < end { let v = BeatField.sample(frame.values, i); sum += v; top = max(top, v); i += 1 }
        let mean = 0.5 * sum / Float(end - start) + 0.5 * top
        return mean < 0.004 ? 0 : min(1, mean * 1.2)
    }

    /// 每秒最多更新 8 次，欄位寬度固定，數字不會抖。
    private func updateReadouts(_ frame: SpectrumFrame, dt: Float) {
        readoutAge += dt
        if beat.level <= 0.001 {
            decibels = "−∞"
            peakHertz = "---"
            peakBand = -1
            readoutAge = 1
            return
        }
        guard readoutAge >= 0.125 else { return }
        readoutAge = 0
        decibels = "−" + String(format: "%.1f", 60 - max(level, 0.001) * 60)
        var best: Float = 0.05, index = -1
        var i = 0
        while i < frame.values.count { let v = BeatField.sample(frame.values, i); if v > best { best = v; index = i }; i += 1 }
        guard index >= 0 else { peakHertz = "---"; peakBand = -1; return }
        // 兩個差不多高的頻段輪流領先時，讀數留在原來那一個。
        if peakBand >= 0, peakBand < frame.values.count, BeatField.sample(frame.values, peakBand) > best * 0.90 { index = peakBand }
        peakBand = index
        let hertz = 30 * pow(16000 / 30, (Float(index) + 0.5) / Float(frame.values.count))
        peakHertz = hertz < 1000 ? "\(Int(hertz.rounded()))" : String(format: "%.1fk", hertz / 1000)
    }

    private static func spring(_ value: SIMD2<Float>, _ velocity: inout SIMD2<Float>, target: SIMD2<Float>, omega: SIMD2<Float>, damping: SIMD2<Float>, dt: Float) -> SIMD2<Float> {
        var x = value, v = velocity
        let steps = dt > 0.02 ? 3 : 1, h = dt / Float(steps)
        var i = 0
        while i < steps {
            v += ((target - x) * omega * omega - v * damping * omega * 2) * h
            x += v * h
            i += 1
        }
        velocity = v.x.isFinite && v.y.isFinite ? v : .zero
        return x.x.isFinite && x.y.isFinite ? x : target
    }

    // MARK: - 繪製

    func encode(_ original: GPUPass) {
        // 視窗很大時整組儀表等比放大（以 1/4 為一級，拖曳縮放時文字圖集才不會一直重畫）。
        let room = min(original.size.x / 540, original.size.y / 208), unit = min(2, max(1, (room * 4).rounded(.down) / 4))
        let pass = GPUPass(context: original.context, commandBuffer: original.commandBuffer, target: original.target, scale: original.scale * unit)
        if home.size != pass.size { relayout(pass) }
        layout = lock.amount > 0 ? home.locked(lock.amount) : home
        if beat.drop.strength > 0, beat.drop.age < HUDMotion.end, let layers = stage.pass(for: pass) {
            frameRise = HUDStage.stride(pass.size)
            headerRise = 2 * frameRise
            draw(layers, glow: stage.glowSource)
            (frameRise, headerRise) = (0, 0)
            stage.composite(pass, layersScale: layers.scale, layout: layout, beat: beat, palette: palette, line: inks.line, amount: settings.effects.amount)
        } else {
            stage.release()
            draw(pass, glow: glowSource)
        }
    }

    /// 平常直接畫到視窗；爆點時畫進 `HUDStage` 的貼圖。
    private func draw(_ pass: GPUPass, glow: (any MTLTexture)?) {
        encodePlot(pass, glowSource: glow)
        canvas.begin(pass)
        if layout.isCompact {
            drawBrackets(inset: 0)
        } else {
            drawGlass()
            drawTraces()
            drawBrackets(inset: 1)
            drawAxis()
            drawGauge()
            drawText()
            if lock.amount > 0 { drawReticle() }
        }
        canvas.end(pass, clear: false, bloom: 0.55 + 0.25 * settings.effects.amount, haze: 0.4, spread: 0.45)
    }

    private func relayout(_ pass: GPUPass) {
        home = HUDLayout(size: pass.size)
        layout = home
        circuit.rebuild(layout, titleEnd: layout.showsTitle ? 114 : 24, readoutStart: readoutStart)
        let width = max(1, pass.width / 2), height = max(1, pass.height / 2)
        glowSource = context.texture(width: width, height: height, label: "hud glow")
    }

    private var readoutStart: Float { layout.gauge.x - layout.gaugeRadius - 12 - (layout.showsPeak ? 142 : 74) }

    private static func position(_ hertz: Float) -> Float { log(hertz / 30) / log(16000 / 30) }

    private func encodePlot(_ pass: GPUPass, glowSource: (any MTLTexture)?) {
        guard let data = dataRing.upload(spectrum.data) else { return }
        let rows: Float = layout.isCompact ? 5 : (settings.quality == .low ? 8 : Float(HUDSpectrum.rows))
        let amplitude = (layout.base - layout.top) * 0.94
        var marks = SIMD8<Float>(repeating: -1)
        if !layout.isCompact {
            var i = 0
            while i < Self.frequencies.count { marks[i] = Self.position(Self.frequencies[i].hertz); i += 1 }
        }
        let colors = palette.simd
        let uniforms = PlotUniforms(
            view: SIMD4(pass.size.x, pass.size.y, pass.scale, 0.55 + 0.45 * settings.effects.amount),
            area: SIMD4(layout.x0, layout.x1, layout.base, amplitude),
            depth: SIMD4(amplitude * 1.02, (layout.isCompact ? 0.9 : 0.78) / rows, rows, spectrum.phase),
            ring: SIMD4(Float(spectrum.head), Float(HUDSpectrum.columns), Float(bandCount), Float(HUDSpectrum.rows)),
            tone: SIMD4(min(1, max(0.42, pass.size.y / 110)), 0, layout.isCompact ? 1.2 : 1.7, layout.isCompact ? 0 : (1.5 * pass.scale).rounded()),
            color0: SIMD4(colors.0, settings.quality == .low || layout.isCompact ? 0 : 1), color1: SIMD4(colors.1, 1), color2: SIMD4(colors.2, 1), deep: SIMD4(inks.glass, 1),
            marks0: marks.lowHalf, marks1: marks.highHalf)
        pass.fullscreen(context.renderPipeline(HUDShaders.source, fragment: "plot_fragment"), label: "hud plot") { encoder in
            encoder.setScissorRect(plotRect(pass, divisor: 1))
            encoder.setUniforms(uniforms, index: 0, vertex: false)
            encoder.setFragmentBuffer(data, offset: 0, index: 1)
        }
        guard let glowSource else { return }
        pass.fullscreen(context.renderPipeline(HUDShaders.source, fragment: "plot_glow_fragment", format: .rgba16Float), to: glowSource, label: "hud glow") { encoder in
            encoder.setScissorRect(plotRect(pass, divisor: 2))
            encoder.setUniforms(uniforms, index: 0, vertex: false)
            encoder.setFragmentBuffer(data, offset: 0, index: 1)
        }
        guard let light = bloom.blur(glowSource, commandBuffer: pass.commandBuffer, levels: pass.isThumbnail ? 3 : 5, spread: 0.5) else { return }
        bloom.composite(light, over: pass.target, commandBuffer: pass.commandBuffer, intensity: 0.62, haze: 0.72)
    }

    /// 主圖以外的像素不用跑 shader。
    private func plotRect(_ pass: GPUPass, divisor: Int) -> MTLScissorRect {
        let width = max(1, pass.width / divisor), height = max(1, pass.height / divisor), unit = pass.scale / Float(divisor), margin: Float = 12
        let left = min(width - 1, max(0, Int((layout.x0 - margin) * unit))), right = min(width, max(left + 1, Int((layout.x1 + margin) * unit)))
        let top = min(height - 1, max(0, Int((layout.top - margin) * unit))), bottom = min(height, max(top + 1, Int((layout.base + margin) * unit) + 1))
        return MTLScissorRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// 讀數與刻度底下的燻黑玻璃：文字在任何桌布上都清楚，深色桌布上幾乎看不見。
    private func drawGlass() {
        let glass = SIMD4(inks.glass, 0.64), header = headerRise + layout.headerShift
        if layout.showsTitle { canvas.rect(x: 23 + layout.titleShift, y: 13 + header, width: 91, height: 13, radius: 2.5, color: glass) }
        canvas.rect(x: readoutStart, y: 13 + header, width: layout.gauge.x - layout.gaugeRadius - 12 - readoutStart, height: 13, radius: 2.5, color: glass)
        canvas.circle(center: gaugeCenter, radius: layout.gaugeRadius + 1.6, color: SIMD4(inks.glass, 0.74))
        var i = 0
        while i < Self.frequencies.count {
            let tick = Self.frequencies[i], width = Float(tick.label.count) * 4.6 + 6
            canvas.rect(x: tickX(tick.hertz) - width / 2, y: layout.base + 4, width: width, height: 10.5, radius: 2, color: glass)
            i += 1
        }
    }

    private var gaugeCenter: SIMD2<Float> { SIMD2(layout.gauge.x, layout.gauge.y + headerRise) }

    private func tickX(_ hertz: Float) -> Float { min(layout.x1, layout.x0 + Self.position(hertz) * (layout.x1 - layout.x0)) }

    /// 外框上的點這一幀在哪裡：張力時整圈往中央鎖進來。
    private func place(_ point: SIMD2<Float>) -> SIMD2<Float> {
        guard frameRise > 0 || lock.amount > 0 else { return point }
        return layout.framed(point) + SIMD2(0, frameRise)
    }

    private func drawTraces() {
        var t = 0
        while t < circuit.traces.count {
            let trace = circuit.traces[t]
            var i = 1
            while i < trace.points.count {
                let a = trace.cumulative[i - 1] / trace.length, b = trace.cumulative[i] / trace.length
                canvas.line(from: place(trace.points[i - 1]), to: place(trace.points[i]), width: 1, color: traceColor(t, a), endColor: traceColor(t, b))
                i += 1
            }
            t += 1
        }
        t = 0
        while t < circuit.packets.count { drawPacket(circuit.packets[t]); t += 1 }
        t = 0
        while t < circuit.traces.count {
            let nodes = circuit.traces[t].nodes
            var n = 0
            // 上方匯流排的終點就是儀表，不另外畫節點。
            while n < nodes.count - (t == 0 ? 1 : 0) { drawNode(nodes[n], at: Float(n) / Float(max(1, nodes.count - 1))); n += 1 }
            t += 1
        }
    }

    /// 走線沿途對應低頻到高頻，跟著那一段的能量變亮。
    private func traceColor(_ trace: Int, _ t: Float) -> SIMD4<Float> {
        let x = min(2.999, max(0, t * 3)), i = Int(x), f = x - Float(i)
        let energy = groups[i] * (1 - f) + groups[i + 1] * f
        return SIMD4(simd_mix(inks.line, palette.simd(at: t), SIMD3(repeating: 0.7 * energy)), 0.42 + 0.40 * energy)
    }

    private func drawPacket(_ packet: HUDCircuit.Packet) {
        let trace = circuit.traces[packet.trace], amount = min(1.3, 0.35 + 0.65 * settings.effects.amount)
        let tail: Float = packet.isKick ? 46 : 20, strength = packet.strength * amount
        let head = packet.position, start = max(0, head - tail * min(1, 0.3 + packet.strength)), length = max(1, trace.length)
        func along(_ d: Float) -> SIMD2<Float> { place(HUDCircuit.point(trace, packet.isReversed ? length - d : d)) }
        let tint = vivid(at: packet.isReversed ? 1 - head / length : head / length)
        // 尾巴只在轉角處分段：半透明的圓頭線段重疊會出現一顆一顆的珠子。反向的光包從最後一個轉角往回數。
        let corners = trace.cumulative.count - 2, full: Float = packet.isKick ? 2.6 : 1.7, span = max(1, head - start)
        var from = start
        var i = 1
        while i <= corners + 1 {
            let isLast = i > corners
            let to = isLast ? head : (packet.isReversed ? length - trace.cumulative[corners + 1 - i] : trace.cumulative[i])
            i += 1
            guard isLast || (to > start + 0.5 && to < head - 0.5) else { continue }
            let a = (from - start) / span, b = (to - start) / span
            // 深色的襯底：淺色桌布上光包才有輪廓，深色桌布上看不出來。
            canvas.line(from: along(from), to: along(to), width: full * (0.30 + 0.70 * a) + 1.6, endWidth: full * (0.30 + 0.70 * b) + 1.6,
                        color: SIMD4(inks.glass, 0.55 * min(1, a * strength)), endColor: SIMD4(inks.glass, 0.55 * min(1, b * strength)))
            canvas.line(from: along(from), to: along(to), width: full * (0.30 + 0.70 * a), endWidth: full * (0.30 + 0.70 * b),
                        color: SIMD4(lifted(tint, 0.45 * a), min(1, a * strength)), endColor: SIMD4(lifted(tint, 0.45 * b), min(1, b * strength)), glow: 0.8 * strength)
            from = to
        }
        canvas.circle(center: along(head), radius: packet.isKick ? 3.9 : 2.7, color: SIMD4(inks.glass, 0.50 * min(1, strength)))
        canvas.circle(center: along(head), radius: packet.isKick ? 2.9 : 1.9, color: SIMD4(tint, min(1, strength)), glow: 1.7 * strength)
        canvas.circle(center: along(head), radius: packet.isKick ? 1.8 : 1.2, color: SIMD4(lifted(tint, 0.88), min(1, strength * 1.3)))
    }

    /// 發光用的飽和色：近白的配色端改用同組配色的中間色，明度封頂，光暈才有顏色。
    private func vivid(at t: Float) -> SIMD3<Float> {
        let c = palette.simd(at: t), white = min(1, max(0, (c.min() - 0.70) / 0.25))
        return simd_mix(c, palette.simd(at: 0.65), SIMD3(repeating: 0.85 * white))
    }

    private func drawNode(_ node: HUDCircuit.Node, at t: Float) {
        let center = place(node.position), tint = vivid(at: t), light = node.light * min(1.15, 0.5 + 0.5 * settings.effects.amount)
        canvas.circle(center: center, radius: 2.5, color: SIMD4(inks.glass, 0.64))
        canvas.arc(center: center, radius: 2.1, width: 1, color: SIMD4(simd_mix(inks.line, tint, SIMD3(repeating: light)), 0.8 + 0.2 * light))
        if light > 0 {
            canvas.circle(center: center, radius: 1.6 + 1.3 * light, color: SIMD4(tint, min(1, light * 1.3)), glow: 1.5 * light)
            canvas.circle(center: center, radius: 0.9 + 0.8 * light, color: SIMD4(lifted(tint, 0.85), min(1, light * 1.5)))
        }
        if node.ripple >= 0 {
            let p = node.ripple / 0.45, out = 1 - (1 - p) * (1 - p)
            canvas.arc(center: center, radius: 2.6 + 4.2 * out * min(1.3, settings.effects.amount), width: 1.0 * (1 - p) + 0.2,
                       color: SIMD4(tint, (1 - p) * (1 - p) * 0.8), glow: 0.4 * (1 - p))
        }
    }

    /// 主圖四角的小括號，音量越大越往外張。
    private func drawBrackets(inset: Float) {
        let compact = layout.isCompact, breathe = (compact ? 1 : 3.2) * level * min(1.3, 0.4 + 0.6 * settings.effects.amount) + (compact ? 0 : 1.6 * flare)
        let arm: Float = compact ? max(3, layout.size.y * 0.12) : 6 + 2 * level
        let pad: Float = compact ? 0 : 5
        let left = layout.x0 - pad - breathe, right = layout.x1 + pad + breathe
        // 右上角要讓開儀表的準星。
        let top = compact ? layout.top * 0.5 : layout.gauge.y + layout.gaugeRadius + 12 - breathe, bottom = compact ? layout.size.y - layout.top * 0.5 : layout.base - 4
        let color = SIMD4(simd_mix(inks.line, palette.simd(at: 0.5), SIMD3(repeating: 0.5 * level)), 0.70 + 0.25 * level), width: Float = compact ? 0.8 : 1.2
        func corner(_ x: Float, _ y: Float, _ dx: Float, _ dy: Float) {
            canvas.line(from: SIMD2(x, y), to: SIMD2(x + dx, y), width: width, color: color)
            canvas.line(from: SIMD2(x, y), to: SIMD2(x, y + dy), width: width, color: color)
        }
        corner(left, top, arm, arm)
        corner(right, top, -arm, arm)
        corner(right, bottom, -arm, -arm)
        corner(left, bottom, arm, -arm)
    }

    private func drawAxis() {
        let y = layout.base, line = SIMD4(inks.line, 0.85)
        canvas.line(from: SIMD2(layout.x0 - 4, y), to: SIMD2(layout.x1 + 4, y), width: 1, color: line)
        var i = 0
        while i < Self.frequencies.count {
            let tick = Self.frequencies[i], x = tickX(tick.hertz)
            canvas.line(from: SIMD2(x, y), to: SIMD2(x, y + 3.5), width: 1, color: line)
            canvas.text(tick.label, x: x, y: y + 12, size: 7.5, color: SIMD4(inks.text, 0.88), align: .center)
            i += 1
        }
    }

    private func drawGauge() {
        let c = gaugeCenter, r = layout.gaugeRadius, line = inks.line, bass = vivid(at: 0.08)
        let value = min(1, max(0, needle.x)), start = Self.gaugeStart, sweep = Self.gaugeSweep
        canvas.arc(center: c, radius: r, width: 1.6, start: start, end: start + sweep, color: SIMD4(line, 0.55))
        if value > 0.004 {
            canvas.arc(center: c, radius: r, width: 2.2, start: start, end: start + sweep * value, color: SIMD4(bass, 0.9),
                       endColor: SIMD4(lifted(palette.simd(at: 0.5), 0.35), 1), glow: 0.5 + 1.1 * flare)
        }
        var i = 0
        while i <= 6 {
            let a = start + sweep * Float(i) / 6, d = SIMD2(cos(a), sin(a))
            canvas.line(from: c + d * (r - 2.4), to: c + d * (r - (i % 3 == 0 ? 5.2 : 4)), width: 0.9, color: SIMD4(line, 0.9))
            i += 1
        }
        let a = start + sweep * needle.x, d = SIMD2(cos(a), sin(a))
        canvas.line(from: c - d * 2.5, to: c + d * (r - 3), width: 1.8, endWidth: 0.7, color: SIMD4(lifted(bass, 0.6), 1), glow: 0.35 + 1.2 * flare)
        canvas.circle(center: c, radius: 1.7 + 0.9 * flare, color: SIMD4(lifted(bass, 0.4), 1), glow: 1.6 * flare)
        // 準星：四段短弧，每個大鼓喀地轉四分之一圈
        let spin = needle.y * .pi / 2, ring = r + 4 + 1.8 * flare
        i = 0
        while i < 4 {
            let middle = spin + .pi / 4 + Float(i) * .pi / 2
            canvas.arc(center: c, radius: ring, width: 1.2, start: middle - 0.30, end: middle + 0.30,
                       color: SIMD4(simd_mix(line, lifted(bass, 0.3), SIMD3(repeating: flare)), 0.85), glow: 0.9 * flare)
            i += 1
        }
    }

    private func drawReticle() {
        lock.draw(on: canvas, layout: layout, line: inks.line, glass: inks.glass, hot: vivid(at: 0.12), cool: vivid(at: 0.92))
    }

    private func drawText() {
        let bright = SIMD4(inks.text, 0.96), dim = SIMD4(inks.text, 0.58), y = 22.6 + headerRise + layout.headerShift
        if layout.showsTitle {
            canvas.text("PULSEFLOAT", x: 28 + layout.titleShift, y: y, size: 8, color: SIMD4(inks.text, 0.86), tracking: 2.4)
            canvas.circle(center: SIMD2(107.5 + layout.titleShift, 19.5 + headerRise + layout.headerShift), radius: 1.6, color: level > 0 ? SIMD4(palette.simd(at: 0), 1) : SIMD4(inks.line, 0.8), glow: 1.4 * level)
        }
        let right = layout.gauge.x - layout.gaugeRadius - 17
        canvas.text("dB", x: right, y: y, size: 7.5, color: dim, align: .right)
        canvas.text(decibels, x: right - 12, y: y, size: 8.5, color: bright, align: .right)
        canvas.text("LVL", x: right - 64, y: y, size: 7.5, color: dim)
        guard layout.showsPeak else { return }
        canvas.text("Hz", x: right - 73, y: y, size: 7.5, color: dim, align: .right)
        canvas.text(peakHertz, x: right - 85, y: y, size: 8.5, color: bright, align: .right)
        canvas.text("PK", x: right - 132, y: y, size: 7.5, color: dim)
    }
}
