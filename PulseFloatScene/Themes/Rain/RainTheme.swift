import Metal
import PulseFloatCore

/// 雨窗：起霧的玻璃後面是失焦的街燈，水滴隨節拍滑落（Metal）。
///
/// 每幀的順序：清楚的街道（水滴裡看到的、爆點時露出來的）→ 失焦的街道 → 水滴與痕跡 → 玻璃合成。
/// 所有狀態都在 CPU，貼圖每幀重畫：改變尺寸或久未繪製都不會留下舊內容。
@MainActor
final class RainTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var motion = RainMotion()
    private var street = RainStreet()
    private var streetKey: (aspect: Float, palette: PaletteID)?
    private var lampBuffer: (any MTLBuffer)?

    private var textures: Textures?
    private var needsBake = true
    private let dropRing: GPURing
    private let trackRing: GPURing
    private let sparkRing: GPURing
    private let strokeRing: GPURing
    private var dropList: [RainDropInstance] = []
    private var trackList: [RainTrackInstance] = []
    private var sparkList: [RainSparkInstance] = []
    private var strokeList: [RainTrackInstance] = []
    /// 手指擦過的地方；第一次有人碰才配置。
    private var stroke: (any MTLTexture)?
    private var pointer = PointerField()

    init(context: GPUContext) {
        self.context = context
        dropRing = GPURing(device: context.device, label: "rain drops")
        trackRing = GPURing(device: context.device, label: "rain tracks")
        sparkRing = GPURing(device: context.device, label: "rain sparks")
        strokeRing = GPURing(device: context.device, label: "rain strokes")
        dropList.reserveCapacity(RainDrops.capacity)
        trackList.reserveCapacity(RainDrops.trackCapacity)
        sparkList.reserveCapacity(RainDrops.sparkCapacity)
    }

    var isAtRest: Bool { motion.isAtRest }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func setPointer(_ pointer: PointerField) { self.pointer = pointer }

    func update(frame: SpectrumFrame, dt: Double) {
        motion.update(frame: frame, dt: dt, amount: settings.effects.amount)
        motion.touch(pointer, amount: settings.effects.amount)
    }

    private struct Textures {
        let width: Int, height: Int, quality: RenderQuality
        /// 建築與窗格的底圖、玻璃上數千顆細小水珠的底圖。
        let blocks: any MTLTexture, mist: any MTLTexture
        /// 對焦與失焦的街道（含 mip）。
        let city: any MTLTexture, view: any MTLTexture
        let water: any MTLTexture, wipe: any MTLTexture
    }

    private func prepare(_ pass: GPUPass) -> Textures? {
        if let textures, textures.width == pass.width, textures.height == pass.height, textures.quality == settings.quality { return textures }
        let detail: Double = switch settings.quality {
        case .low: 0.5
        case .medium: 0.75
        case .high: 1
        }
        func scaled(_ value: Int, _ k: Double) -> Int { max(4, Int((Double(value) * k).rounded())) }
        let w = scaled(pass.width, detail), h = scaled(pass.height, detail)
        guard let blocks = context.texture(width: w, height: h, format: .rgba8Unorm, label: "rain blocks"),
              let mist = context.texture(width: pass.width, height: pass.height, format: .rgba8Unorm, label: "rain mist"),
              let city = context.texture(width: w, height: h, format: .rg11b10Float, mipmapped: true, label: "rain city"),
              let view = context.texture(width: w, height: h, format: .rg11b10Float, mipmapped: true, label: "rain view"),
              let water = context.texture(width: pass.width, height: pass.height, format: .rgba16Float, label: "rain water"),
              let wipe = context.texture(width: scaled(pass.width, 0.5), height: scaled(pass.height, 0.5), format: .r8Unorm, label: "rain wipe")
        else { return nil }
        let made = Textures(width: pass.width, height: pass.height, quality: settings.quality,
                            blocks: blocks, mist: mist, city: city, view: view, water: water, wipe: wipe)
        textures = made
        needsBake = true
        return made
    }

    /// 寬高比或配色改變時重新排燈。
    private func arrange(aspect: Float) {
        motion.resize(aspect: aspect)
        if let key = streetKey, key.aspect == aspect, key.palette == settings.palette { return }
        streetKey = (aspect, settings.palette)
        street.recolor(settings.palette)
        street.layout(aspect: aspect)
        lampBuffer = street.lamps.withUnsafeBytes { raw in
            raw.baseAddress.flatMap { context.device.makeBuffer(bytes: $0, length: raw.count, options: .storageModeShared) }
        }
    }

    func encode(_ pass: GPUPass) {
        arrange(aspect: Float(pass.width) / Float(max(1, pass.height)))
        guard let textures = prepare(pass), let lampBuffer else {
            pass.encoder(label: "rain clear")?.endEncoding()
            return
        }
        let uniforms = motion.uniforms(street: street)
        let audio = motion.beat.uniforms(pass, colors: street.colors, effects: settings.effects)
        if needsBake {
            needsBake = false
            bake(pass, textures, uniforms, audio)
        }
        drawStreet(pass, textures, uniforms, audio, lampBuffer, focused: true)
        drawStreet(pass, textures, uniforms, audio, lampBuffer, focused: false)
        drawWater(pass, textures, uniforms, audio)
        drawGlass(pass, textures, uniforms, audio)
    }

    private func bake(_ pass: GPUPass, _ t: Textures, _ uniforms: RainUniforms, _ audio: GPUAudio) {
        for (name, texture) in [("rain_blocks", t.blocks), ("rain_mist", t.mist)] {
            pass.fullscreen(context.renderPipeline(RainShaders.source, fragment: name, format: .rgba8Unorm), to: texture, label: name) {
                $0.setUniforms(audio, index: 0)
                $0.setUniforms(uniforms, index: 1)
            }
        }
    }

    private func drawStreet(_ pass: GPUPass, _ t: Textures, _ uniforms: RainUniforms, _ audio: GPUAudio,
                            _ lamps: any MTLBuffer, focused: Bool) {
        let target = focused ? t.city : t.view
        guard let encoder = pass.encoder(to: target, label: focused ? "rain city" : "rain bokeh") else { return }
        encoder.setUniforms(audio, index: 0)
        encoder.setUniforms(uniforms, index: 1)
        if let pipeline = context.renderPipeline(RainShaders.source, fragment: focused ? "rain_city" : "rain_backdrop", format: .rg11b10Float) {
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentTexture(focused ? t.blocks : t.city, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        if let pipeline = context.renderPipeline(RainShaders.source, vertex: "rain_lamp_vertex", fragment: "rain_lamp",
                                                 format: .rg11b10Float, blend: .additive) {
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBuffer(lamps, offset: 0, index: 2)
            let count = street.lamps.count
            encoder.setUniforms(SIMD4<Float>(focused ? 1 : uniforms.stage.y, Float(count), Float(target.height), focused ? 0 : 1), index: 3)
            // 後半的實例是積水路面上的倒影。
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count * 2)
        }
        encoder.endEncoding()
        guard target.mipmapLevelCount > 1, let blit = pass.commandBuffer.makeBlitCommandEncoder() else { return }
        blit.generateMipmaps(for: target)
        blit.endEncoding()
    }

    private func drawWater(_ pass: GPUPass, _ t: Textures, _ uniforms: RainUniforms, _ audio: GPUAudio) {
        dropList.removeAll(keepingCapacity: true)
        motion.drops.append(to: &dropList, aspect: motion.aspect, touch: motion.touch)
        motion.touch?.spill.append(to: &dropList, aspect: motion.aspect, touch: motion.touch, isSpill: true)
        motion.drops.fill(&trackList, aspect: motion.aspect)
        draw(pass, to: t.wipe, format: .r8Unorm, vertex: "rain_track_vertex", fragment: "rain_track", blend: .premultiplied,
             buffer: trackRing.upload(trackList), count: trackList.count, uniforms, audio)
        draw(pass, to: t.water, format: .rgba16Float, vertex: "rain_drop_vertex", fragment: "rain_drop", blend: .premultiplied,
             buffer: dropRing.upload(dropList), count: dropList.count, uniforms, audio)
    }

    /// 手指擦過的地方畫成一張距離場；沒有人碰過時回傳 nil。
    private func drawStroke(_ pass: GPUPass, _ uniforms: RainUniforms, _ audio: GPUAudio) -> (any MTLTexture)? {
        guard let touch = motion.touch else { return nil }
        // 距離場很平滑，兩百行就夠；霧的邊緣在玻璃的 shader 裡才加上細節。
        let k = max(2, pass.height / 200), w = max(4, pass.width / k), h = max(4, pass.height / k)
        if stroke?.width != w || stroke?.height != h { stroke = context.texture(width: w, height: h, format: .rgba16Float, label: "rain stroke") }
        guard let stroke else { return nil }
        touch.fill(&strokeList)
        draw(pass, to: stroke, format: .rgba16Float, vertex: "rain_stroke_vertex", fragment: "rain_stroke", blend: .maximum,
             buffer: strokeRing.upload(strokeList), count: strokeList.count, uniforms, audio)
        return stroke
    }

    private func drawGlass(_ pass: GPUPass, _ t: Textures, _ uniforms: RainUniforms, _ audio: GPUAudio) {
        let stroke = drawStroke(pass, uniforms, audio), name = settings.quality == .low ? "rain_glass_low" : "rain_glass"
        pass.fullscreen(context.renderPipeline(RainShaders.source, fragment: stroke == nil ? name : name + "_touch"), label: "rain glass") {
            if let stroke, let touch = motion.touch {
                $0.setUniforms(touch.uniforms(height: pointer.size.y, calm: pointer.calm), index: 2)
                $0.setFragmentTexture(stroke, index: 5)
            }
            $0.setUniforms(audio, index: 0)
            $0.setUniforms(uniforms, index: 1)
            $0.setFragmentTexture(t.view, index: 0)
            $0.setFragmentTexture(t.city, index: 1)
            $0.setFragmentTexture(t.water, index: 2)
            $0.setFragmentTexture(t.wipe, index: 3)
            $0.setFragmentTexture(t.mist, index: 4)
        }
        sparkList.removeAll(keepingCapacity: true)
        motion.drops.append(to: &sparkList, aspect: motion.aspect)
        motion.touch?.spill.append(to: &sparkList, aspect: motion.aspect)
        guard !sparkList.isEmpty else { return }
        draw(pass, to: nil, format: .bgra8Unorm, vertex: "rain_spark_vertex", fragment: "rain_spark", blend: .premultiplied,
             buffer: sparkRing.upload(sparkList), count: sparkList.count, uniforms, audio)
    }

    /// 把一批四邊形實例畫進 texture（nil 是輸出目標，保留原內容）。
    private func draw(_ pass: GPUPass, to texture: (any MTLTexture)?, format: MTLPixelFormat, vertex: String, fragment: String,
                      blend: GPUContext.Blend, buffer: (any MTLBuffer)?, count: Int, _ uniforms: RainUniforms, _ audio: GPUAudio) {
        guard let encoder = pass.encoder(to: texture, clear: texture != nil, label: fragment) else { return }
        defer { encoder.endEncoding() }
        guard count > 0, let buffer,
              let pipeline = context.renderPipeline(RainShaders.source, vertex: vertex, fragment: fragment, format: format, blend: blend)
        else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setUniforms(audio, index: 0)
        encoder.setUniforms(uniforms, index: 1)
        encoder.setVertexBuffer(buffer, offset: 0, index: 2)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
    }
}
