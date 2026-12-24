import Metal
import PulseFloatCore
import simd

/// 直條的繪製：排版、每柱的外觀、光暈與主畫面兩個 pass。
extension BarsTheme {
    /// 間距與柱寬對齊整數像素，每一柱的邊緣和管壁才會一樣銳利；視窗很小、對齊會讓整排縮窄一成以上時就不對齊。
    private func makeGrid(_ pass: GPUPass) -> Grid {
        // 縮圖放不下所有柱子時，相鄰的合併成一柱（取最大值）。
        let room = max(1, Int(Float(pass.width) * 0.9 / (pass.isThumbnail ? 6 : 3.2)))
        let group = max(1, (values.count + room - 1) / room), count = (values.count + group - 1) / group
        let slots = Float(max(1, count)), wanted = Float(pass.width) * 0.9 / slots, whole = wanted.rounded(.down)
        let isAligned = whole >= 3 && whole >= wanted * 0.9
        let pitch = isAligned ? whole : wanted
        var bar = max(1, pitch * (1 - Float(settings.barGap))), left = (Float(pass.width) - pitch * slots) / 2
        if isAligned {
            bar = min(whole - 1, bar.rounded())
            left = left.rounded(.down) + ((whole - bar).truncatingRemainder(dividingBy: 2) == 0 ? 0 : 0.5)
        }
        return Grid(left: left / pass.scale, pitch: pitch / pass.scale, barWidth: bar / pass.scale, count: count, group: group)
    }

    func encode(_ pass: GPUPass) {
        // 縮圖的帽子相對較厚，上方多留一點。
        let size = pass.size, grid = makeGrid(pass)
        layout = grid
        let maxHeight = size.y * heightFraction * (pass.isThumbnail ? 0.9 : 1)
        // 線條與帽子以 402×155 pt 為準，視窗放大時跟著變粗一點（不是等比）。
        let unit = pass.isThumbnail ? 1 : min(1.8, max(0.9, (size.y / 155).squareRoot()))
        let rail = (size.y * railFraction * pass.scale).rounded() / pass.scale
        // 帽子要維持扁平：柱子很細時跟著變薄，不然會變成一顆圓點。
        let cap = pass.isThumbnail ? 1.5 : min(2.5 * unit, max(1.2, 0.62 * grid.barWidth))

        var uniforms = Uniforms()
        let light = lightQuality(pass)
        uniforms.view = SIMD4(size.x, size.y, pass.scale, (0.5 + 0.4 * settings.effects.amount) * light.gain)
        uniforms.grid = SIMD4(grid.left, grid.pitch, grid.barWidth, Float(grid.count))
        uniforms.rail = SIMD4(rail, maxHeight, settings.mirror ? 2 : (settings.reflection ? 1 : 0), pass.isThumbnail ? 0 : 1)
        uniforms.gas = SIMD4(Float(beat.time), beat.activity, unit, Float(waves.count))
        let burst = drop.wave
        uniforms.cap = SIMD4(cap, burst.x, burst.y, 0)
        if drop.isActive, !pass.isThumbnail {
            let shock = drop.shock, half = 0.5 * grid.width
            uniforms.shock = SIMD4(grid.left + half, half * shock.x, shock.y, BarsWave.smooth(0.15, 1, drop.squeeze))
            uniforms.foot = SIMD4(half * drop.position(1), half * shock.x * min(0.6, 1.25 * size.y / size.x), 0, 0)
        }
        var index = 0
        while index < waves.count {
            let wave = waves[index]
            uniforms[keyPath: Self.waveSlots[index]] = SIMD4(wave.front, wave.light, wave.climb, 0)
            uniforms[keyPath: Self.tailSlots[index]] = SIMD4(1 / wave.lead, 1 / wave.trail, BarsWave.slant, 0)
            index += 1
        }

        fillBands(grid, maxHeight: maxHeight, ceiling: ceiling(rail: rail, cap: cap), thumbnail: pass.isThumbnail)
        fillMotes(pass, grid, rail: rail, cap: cap)
        // 沒有柱子時 shader 只畫基線，但仍要綁一個 buffer。
        let bandBuffer = bandRing.upload(bands.isEmpty ? [toned(Band(), at: 0.5)] : bands), moteBuffer = moteRing.upload(motes)

        let bloom = encodeLight(pass, light, uniforms: uniforms, bands: bandBuffer, motes: moteBuffer)
        guard let pipeline = context.renderPipeline(BarsShaders.source, fragment: "bars_main_\(settings.quality.rawValue)\(variant)", format: pass.target.pixelFormat),
              let encoder = pass.encoder(label: "bars") else { return }
        encoder.setUniforms(uniforms, index: 0)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBuffer(bandBuffer, offset: 0, index: 1)
        encoder.setFragmentTexture(bloom, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        drawMotes(encoder, moteBuffer, fragment: "mote_main", format: pass.target.pixelFormat, blend: .premultiplied)
        encoder.endEncoding()
    }

    /// 光暈來源的精細程度。低畫質用八分之一解析度、一個 pass 的光暈（render pass 的數量才是 GPU 成本的大宗）；
    /// 高畫質用完整解析度，亮邊旁多一圈細而乾淨的光。gain 讓三種畫質的光暈總量相近。
    private struct LightQuality {
        var divisor: Int, levels: Int, spread: Float, gain: Float
    }

    private func lightQuality(_ pass: GPUPass) -> LightQuality {
        if pass.isThumbnail { return LightQuality(divisor: 2, levels: 3, spread: 0.55, gain: 1) }
        return switch settings.quality {
        case .low: LightQuality(divisor: 8, levels: 0, spread: 0, gain: 1)
        case .medium: LightQuality(divisor: 2, levels: 5, spread: 0.55, gain: 1)
        case .high: LightQuality(divisor: 1, levels: 7, spread: 0.72, gain: 0.8)
        }
    }

    /// 柱子離開等距的位置、或被滑鼠推彎時用另一組 shader；平常的那一組完全不受影響。
    private var variant: String { (drop.isActive ? "_drop" : "") + (touch.isActive ? "_touch" : "") }

    private func encodeLight(_ pass: GPUPass, _ quality: LightQuality, uniforms: Uniforms, bands: (any MTLBuffer)?,
                             motes: (any MTLBuffer)?) -> (any MTLTexture)? {
        let width = max(1, pass.width / quality.divisor), height = max(1, pass.height / quality.divisor)
        if lightTexture?.width != width || lightTexture?.height != height {
            lightTexture = context.texture(width: width, height: height, label: "bars light")
            haloTexture = nil
        }
        guard let lightTexture, let pipeline = context.renderPipeline(BarsShaders.source, fragment: "bars_light\(variant)", format: .rgba16Float),
              let encoder = pass.encoder(to: lightTexture, label: "bars light") else { return nil }
        var small = uniforms
        small.view.z = pass.scale / Float(quality.divisor)
        encoder.setUniforms(small, index: 0)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBuffer(bands, offset: 0, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        drawMotes(encoder, motes, fragment: "mote_light", format: .rgba16Float, blend: .additive)
        encoder.endEncoding()
        guard quality.levels == 0 else {
            return glow.blur(lightTexture, commandBuffer: pass.commandBuffer, levels: quality.levels, spread: quality.spread)
        }
        if haloTexture == nil { haloTexture = context.texture(width: width, height: height, label: "bars halo") }
        guard let haloTexture else { return nil }
        pass.fullscreen(context.renderPipeline(BarsShaders.source, fragment: "bars_halo", format: .rgba16Float), to: haloTexture, label: "bars halo") {
            $0.setFragmentTexture(lightTexture, index: 0)
        }
        return haloTexture
    }

    private func drawMotes(_ encoder: any MTLRenderCommandEncoder, _ buffer: (any MTLBuffer)?, fragment: String, format: MTLPixelFormat,
                           blend: GPUContext.Blend) {
        guard let buffer, !motes.isEmpty,
              let pipeline = context.renderPipeline(BarsShaders.source, vertex: "mote_vertex", fragment: fragment, format: format, blend: blend)
        else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(buffer, offset: 0, index: 1)
        encoder.setFragmentBuffer(buffer, offset: 0, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 18, instanceCount: motes.count)
    }

    private func toned(_ band: Band, at position: Float) -> Band {
        let tones = colors.tones(at: position)
        var band = band
        band.body = SIMD4(tones.body, 1)
        band.hot = SIMD4(tones.hot, 1)
        band.wall = SIMD4(tones.wall, colors.isNeutral ? 1 : 0)
        band.deep = SIMD4(tones.deep, 1)
        band.glow = SIMD4(tones.glow, 1)
        return band
    }

    private func fillBands(_ grid: Grid, maxHeight: Float, ceiling: Float, thumbnail: Bool) {
        let count = grid.count
        if toneCount != count {
            toneCount = count
            bands = [Band](repeating: Band(), count: count)
            var index = 0
            while index < count {
                bands[index] = toned(bands[index], at: count > 1 ? Float(index) / Float(count - 1) : 0)
                index += 1
            }
        }
        // 靜音時每柱縮成一顆小圓珠。
        let dot = min(grid.barWidth, thumbnail ? 2 : 4.5)
        // 抬升與小跳可以用到上方留白的一半，越接近越壓縮，不會撞到視窗邊緣。
        let headroom = maxHeight / heightFraction * (thumbnail ? 0.03 : 0.055)
        let limited = { (height: Float) in height <= maxHeight ? height : maxHeight + headroom * (1 - exp((maxHeight - height) / headroom)) }
        var index = 0
        while index < count {
            var value: Float = 0, peak: Float = 0, hop: Float = 0, flare: Float = 0
            var source = index * grid.group
            while source < min(values.count, (index + 1) * grid.group) {
                value = max(value, values[source])
                peak = max(peak, peaks[source])
                hop = max(hop, caps[source].hop)
                flare = max(flare, caps[source].flare)
                source += 1
            }
            let x = (Float(index) + 0.5) / Float(count)
            var lift: Float = 0, bend: Float = 0, glint: Float = 0
            // 幾個頻段合成一柱時，用中間那一條弦。
            let wire = touch.isActive ? touch.wires[min(touch.wires.count - 1, index * grid.group + grid.group / 2)] : BarsTouch.Wire()
            var item = 0
            while item < waves.count {
                bend += waves[item].lift(at: x)
                lift += waves[item].lift(at: x, delay: BarsWave.slant * value)
                item += 1
            }
            item = 0
            while item < glints.count {
                glint += glints[item].light(at: x, index: index)
                item += 1
            }
            lift += wire.lift
            bend += wire.lift
            lift = min(1.6, max(-0.6, lift))
            bend = min(1.6, max(-0.6, bend))
            let side = grid.side(index), d = abs(side), home = grid.left + (Float(index) + 0.5) * grid.pitch
            bands[index].place = SIMD4(home, grid.barWidth, 0, 0)
            if drop.isActive {
                let scale = drop.height(d)
                (value, peak) = (value * scale, peak * scale)
                bend += drop.bend(d)
            }
            var height = max(dot * 0.75, limited(dot + value * (maxHeight - dot) + lift * 0.08 * maxHeight))
            var cap = max(height, limited(dot + peak * (maxHeight - dot) + (max(0, lift) * 0.05 + hop + touch.float) * maxHeight)) + (thumbnail ? 1 : 2)
            var isFlying = false
            if drop.isActive {
                let surge = drop.surge(d), crest = ceiling * drop.crown(index, d), rest = height
                height = surge > 0 ? height + max(0, crest - height) * surge : height * (1 + 0.55 * surge)
                cap += (height - rest) * (surge > 0 ? 1 : 0)
                if drop.isBursting, !thumbnail {
                    let comet = BarsComet(index, side: side, drop: drop)
                    isFlying = comet.isAirborne(drop.age)
                    if let since = comet.landed(drop.age) {
                        let bounce = BarsComet.bounce(since) * maxHeight * drop.strength
                        height = max(dot * 0.75, height - bounce.y * min(1, 2 * value))
                        cap += bounce.x
                        flare = max(flare, exp(-since / 0.1) * drop.strength)
                    }
                }
                cap += (height + (thumbnail ? 1 : 2) - cap) * drop.sink
                place(index, side: side, home: home, grid)
            }
            bands[index].touch = SIMD4(wire.shown, wire.light, wire.height, wire.flash)
            bands[index].place.w += wire.trail
            let solid = BarsWave.smooth(0.01, 0.045, peak)
            bands[index].shape = SIMD4(height, cap, isFlying ? 0 : solid, value * value)
            bands[index].state = SIMD4(bend * min(5, maxHeight * 0.024), min(1, flare), min(1, glint * settings.effects.amount.squareRoot()), solid)
            index += 1
        }
    }

    /// 爆點時柱子最高能衝到哪裡（pt）：接近視窗頂端，留一點天空給彗星。
    func ceiling(rail: Float, cap: Float) -> Float { 0.81 * rail - cap }

    /// 張力與爆點期間每柱自己的位置、寬度、拖在後面的光與熱度。
    private func place(_ index: Int, side: Float, home: Float, _ grid: Grid) {
        let d = abs(side), half = 0.5 * grid.width, sign: Float = side < 0 ? -1 : 1
        // side 以格子中央計算，最外側柱的 d 略小於 1，原位因此完全對齊。
        var x = grid.left + half + sign * half * drop.position(d) + drop.tremble(index, beat: beat)
        if !drop.isBursting, drop.squeeze == 0 { x = home }
        if index > 0 { x = max(x, bands[index - 1].place.x + 0.2 * grid.pitch) }
        bands[index].place = SIMD4(x, max(0.6, grid.barWidth * min(1, drop.density(d))), sign * drop.trail(d, reach: half), drop.heat(d))
    }
}
