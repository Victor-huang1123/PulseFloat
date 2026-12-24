import Metal
import PulseFloatCore
import simd

/// 機械錶芯：真的互相咬合的鏤空機芯，大鼓是擒縱的一格，最前面的音梳是頻譜（Metal、真正的 3D 網格）。
@MainActor
final class WatchTheme: GPUTheme {
    /// 與 MSL 的 `WatchScene` 逐位元相同；欄位說明見 `WatchShaders`。
    private struct Uniforms: BitwiseCopyable {
        var right, up, back, eye, lightRight, lightUp, lightDir, look, fine, glintX, glintS, tint0, tint1, tint2, balance: SIMD4<Float>
    }

    private let context: GPUContext
    private let pipelines: WatchPipelines?
    private let bloom: GlowPass
    private let lens: WatchLens
    private let partRing, streakRing: GPURing
    private var settings = SceneSettings()
    private var tones = (SIMD3<Float>(repeating: 1), SIMD3<Float>(repeating: 1), SIMD3<Float>(repeating: 1))
    private var tints = (SIMD3<Float>(repeating: 1), SIMD3<Float>(repeating: 1), SIMD3<Float>(repeating: 1))
    private var beat = BeatField()
    private var motion = WatchMotion()
    private var instances = [WatchInstance](repeating: WatchInstance(), count: WatchParts.shared.parts.count)
    private var streaks: [WatchStreak] = []
    private var rows = [SIMD4<Float>](repeating: .zero, count: WatchParts.toothCount / 4)
    private var targetSize = SIMD2(0, 0)
    private var colorMSAA, depthMSAA, glowMSAA, glow, shadowMap, heightMap, heightDepth: (any MTLTexture)?

    init(context: GPUContext) {
        self.context = context
        pipelines = WatchPipelines.shared(context)
        bloom = GlowPass(context: context)
        lens = WatchLens(context: context)
        partRing = GPURing(device: context.device, label: "watch parts")
        streakRing = GPURing(device: context.device, label: "watch streaks")
    }

    var isAtRest: Bool { beat.isAtRest && motion.isSettled }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        tones = luminous(settings.palette, saturation: 0.55, boost: 0.3, light: 0.85)
        // 配色只染燈光：主燈幾乎是白的，補光與跑動的反光帶顏色。
        func tint(_ color: SIMD3<Float>, _ amount: Float) -> SIMD3<Float> {
            let linear = color * color, top = max(1e-3, linear.max())
            return simd_mix(SIMD3(repeating: 1), linear / top, SIMD3(repeating: amount))
        }
        tints = (tint(tones.1, 0.10), tint(tones.0, 0.28), tint(tones.1, 0.8))
    }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        motion.update(frame: frame, beat: beat, amount: settings.effects.amount)
    }

    // MARK: - 繪製

    func encode(_ pass: GPUPass) {
        guard let pipelines, prepareTargets(pass) else {
            pass.encoder(label: "watch clear")?.endEncoding()
            return
        }
        let amount = settings.effects.amount, small = pass.isThumbnail
        motion.pose(WatchParts.shared, beat: beat, amount: amount, into: &instances)
        guard let parts = partRing.upload(instances) else { return }
        let scene = uniforms(pass), audio = beat.uniforms(pass, colors: tones, effects: settings.effects)
        encodeHeights(pass, pipelines, scene, parts)
        if scene.look.z > 0 { encodeShadows(pass, pipelines, scene, parts) }

        let focus = lensFocus(scene, isThumbnail: small).flatMap { lens.prepare(pass) ? $0 : nil }
        guard let encoder = sceneEncoder(pass, isLensOpen: focus != nil) else { return }
        encoder.label = "watch"
        encoder.setUniforms(scene, index: 1)
        encoder.setUniforms(SIMD4(Float(pass.width), Float(pass.height), pass.scale, 0), index: 4)
        encoder.setFragmentTexture(shadowMap, index: 0)
        encoder.setFragmentTexture(heightMap, index: 1)
        encoder.setDepthStencilState(pipelines.ignore)
        encoder.setRenderPipelineState(pipelines.ground)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        encoder.setDepthStencilState(pipelines.nearest)
        encoder.setRenderPipelineState(pipelines.parts)
        encoder.setVertexBuffer(pipelines.vertices, offset: 0, index: 0)
        encoder.setVertexBuffer(parts, offset: 0, index: 2)
        encoder.setUniforms(audio, index: 0, vertex: false)
        fillLevels()
        rows.withUnsafeBytes { raw in
            if let base = raw.baseAddress { encoder.setFragmentBytes(base, length: raw.count, index: 3) }
        }
        draw(encoder, pipelines)

        if !small {
            WatchStreaks.collect(motion, beat: beat, amount: amount, low: settings.quality == .low, tones: tones, into: &streaks)
            if let lines = streakRing.upload(streaks) {
                encoder.setDepthStencilState(pipelines.readOnly)
                encoder.setRenderPipelineState(pipelines.streaks)
                encoder.setVertexBuffer(lines, offset: 0, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: streaks.count)
            }
        }
        encoder.endEncoding()
        if let focus { lens.encode(pass, pipelines, focus) }
        if settings.quality != .low, let glow, let light = bloom.blur(glow, commandBuffer: pass.commandBuffer, levels: small ? 3 : 5, spread: 0.55) {
            bloom.composite(light, over: pass.target, commandBuffer: pass.commandBuffer, intensity: 0.50, haze: 0.85, edge: 8, scale: pass.scale)
        }
    }

    /// 同一段網格的零件相鄰，一次畫完；螺絲、寶石、音梳各只有一次繪圖指令。
    private func draw(_ encoder: any MTLRenderCommandEncoder, _ pipelines: WatchPipelines) {
        let library = WatchParts.shared, list = library.parts
        var i = 0
        while i < list.count {
            var end = i + 1
            while end < list.count, list[end].mesh == list[i].mesh { end += 1 }
            let range = library.ranges[list[i].mesh]
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: range.count, indexType: .uint32, indexBuffer: pipelines.indices,
                                          indexBufferOffset: range.first * 4, instanceCount: end - i, baseVertex: 0, baseInstance: i)
            i = end
        }
    }

    private func fillLevels() {
        var i = 0
        while i < WatchParts.toothCount {
            rows[i / 4][i % 4] = motion.levels[i]
            i += 1
        }
    }

    private func encodeHeights(_ pass: GPUPass, _ pipelines: WatchPipelines, _ scene: Uniforms, _ parts: any MTLBuffer) {
        guard let heightMap else { return }
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = heightMap
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].storeAction = .store
        descriptor.depthAttachment.texture = heightDepth
        descriptor.depthAttachment.loadAction = .clear
        descriptor.depthAttachment.storeAction = .dontCare
        descriptor.depthAttachment.clearDepth = 1
        guard let encoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = "watch heights"
        encoder.setDepthStencilState(pipelines.nearest)
        encoder.setRenderPipelineState(pipelines.height)
        encoder.setVertexBuffer(pipelines.vertices, offset: 0, index: 0)
        encoder.setVertexBuffer(parts, offset: 0, index: 2)
        draw(encoder, pipelines)
        encoder.endEncoding()
        guard let blit = pass.commandBuffer.makeBlitCommandEncoder() else { return }
        blit.generateMipmaps(for: heightMap)
        blit.endEncoding()
    }

    private func encodeShadows(_ pass: GPUPass, _ pipelines: WatchPipelines, _ scene: Uniforms, _ parts: any MTLBuffer) {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.depthAttachment.texture = shadowMap
        descriptor.depthAttachment.loadAction = .clear
        descriptor.depthAttachment.storeAction = .store
        descriptor.depthAttachment.clearDepth = 1
        guard let encoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = "watch shadows"
        encoder.setDepthStencilState(pipelines.nearest)
        encoder.setRenderPipelineState(pipelines.shadow)
        encoder.setVertexBuffer(pipelines.vertices, offset: 0, index: 0)
        encoder.setVertexBuffer(parts, offset: 0, index: 2)
        encoder.setUniforms(scene, index: 1, fragment: false)
        draw(encoder, pipelines)
        encoder.endEncoding()
    }

    /// 爆點中的景深；平常、縮圖與低畫質為 nil。
    private func lensFocus(_ scene: Uniforms, isThumbnail: Bool) -> WatchLens.Focus? {
        guard beat.drop.strength > 0, settings.quality != .low, !isThumbnail else { return nil }
        let library = WatchParts.shared
        func away(_ part: Int) -> Float {
            let p = instances[part].place, back = scene.back
            return back.w - simd_dot(SIMD3(p.x, p.y, p.z), SIMD3(back.x, back.y, back.z))
        }
        return WatchLens.focus(age: beat.drop.age, close: WatchDrop.camera(beat.drop.age).close, unit: scene.fine.y,
                               balance: away(library.balance), barrel: away(library.barrel), quality: settings.quality)
    }

    private func sceneEncoder(_ pass: GPUPass, isLensOpen: Bool) -> (any MTLRenderCommandEncoder)? {
        let descriptor = MTLRenderPassDescriptor()
        for (index, (texture, resolve)) in [(colorMSAA, isLensOpen ? lens.sharp : pass.target), (glowMSAA, glow)].enumerated() {
            descriptor.colorAttachments[index].texture = texture
            descriptor.colorAttachments[index].resolveTexture = resolve
            descriptor.colorAttachments[index].loadAction = .clear
            descriptor.colorAttachments[index].storeAction = .multisampleResolve
            descriptor.colorAttachments[index].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        }
        descriptor.depthAttachment.texture = depthMSAA
        descriptor.depthAttachment.loadAction = .clear
        descriptor.depthAttachment.storeAction = isLensOpen ? .multisampleResolve : .dontCare
        if isLensOpen {
            descriptor.depthAttachment.resolveTexture = lens.depth
            // 輪廓上的像素算前面那個零件的，焦外的輪廓才不會留下一圈銳利的碎邊。
            descriptor.depthAttachment.depthResolveFilter = .min
        }
        descriptor.depthAttachment.clearDepth = 1
        return pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor)
    }

    // MARK: - 鏡頭與燈光

    private func uniforms(_ pass: GPUPass) -> Uniforms {
        let amount = settings.effects.amount, width = Float(pass.width), height = Float(pass.height), small = pass.isThumbnail
        let drop = beat.drop.strength > 0, age = beat.drop.age
        let shot = drop ? WatchDrop.camera(age) : (yaw: Float(0), pitch: Float(0), zoom: Float(1), close: Float(0))
        // 音樂進行中鏡頭極慢地漂，反光才會在金屬上流動。
        let yaw = shot.yaw + motion.swing * 0.030 * beat.wave(0.31), pitch = 0.245 + shot.pitch + motion.swing * 0.020 * beat.wave(0.23, 1.1)
        let right = SIMD3(cos(yaw), 0, sin(yaw)), up = SIMD3(-sin(yaw) * sin(pitch), cos(pitch), cos(yaw) * sin(pitch))
        let back = SIMD3(-sin(yaw) * cos(pitch), -sin(pitch), cos(yaw) * cos(pitch))
        let distance = 58 - 21 * shot.close, middle = 0.02 + 1.0 * shot.close
        var unit = min(width / 25.2, height / (small ? 9.4 : 9.75)) * shot.zoom
        unit *= 1 + 0.016 * amount * beat.kick
        let eye = back * distance + up * middle

        let burst = drop ? WatchDrop.gap(age, seat: 1.95) : 0
        let light = simd_normalize(SIMD3<Float>(-0.46, 0.62, 0.92)), lightRight = simd_normalize(simd_cross(SIMD3(0, 1, 0), light))
        let lightUp = simd_cross(light, lightRight), spread = 1 + 0.55 * burst

        var glintX = SIMD4<Float>(repeating: 0), glintS = SIMD4<Float>(repeating: 0), slot = 0, i = 0
        while i < beat.kicks.slots.count && slot < 3 {
            let hit = beat.kicks.slots[i], u = hit.age / WatchMotion.glintTime
            if hit.strength > 0, u < 1 {
                glintX[slot] = -10.6 + 25 * u
                glintS[slot] = hit.strength * hit.strength * min(1.5, amount) * (1 - u * u * 0.6)
                slot += 1
            }
            i += 1
        }
        if drop {
            let last = WatchDrop.finale(age)
            glintX[3] = last.x
            glintS[3] = last.strength
        }
        var flash: Float = 0
        i = 0
        while i < beat.snaps.slots.count {
            let hit = beat.snaps.slots[i]
            if hit.strength > 0 { flash = max(flash, hit.strength * exp(-hit.age / 0.09)) }
            i += 1
        }
        let high = settings.quality == .high, low = settings.quality == .low
        let taps: Float = small || low ? 0 : (high ? 12 : 6)
        let opening = drop ? 0.55 * exp(-age / 0.30) * min(1.3, amount) : 0
        return Uniforms(
            right: SIMD4(right, 2 * unit / width), up: SIMD4(up, 2 * unit / height), back: SIMD4(back, distance), eye: SIMD4(eye, middle),
            lightRight: SIMD4(lightRight, 1 / (13.5 * spread)), lightUp: SIMD4(lightUp, 1 / (7.2 * spread)), lightDir: SIMD4(light, 1 / 22),
            look: SIMD4(burst, motion.focus, taps, 1 - min(1, burst * 1.4)),
            fine: SIMD4(small || low ? 3 : (high ? 7 : 5), unit, small ? 0 : 1, opening),
            glintX: glintX, glintS: glintS, tint0: SIMD4(tints.0, 1), tint1: SIMD4(tints.1, 1), tint2: SIMD4(tints.2, 1),
            balance: SIMD4(WatchOutline.at(.balance).x, WatchOutline.at(.balance).y, beat.isAtRest ? 0 : 1, flash * min(1.4, amount)))
    }

    /// 尺寸改變時重建貼圖；平常只比對大小。
    private func prepareTargets(_ pass: GPUPass) -> Bool {
        let size = SIMD2(pass.width, pass.height)
        if size != targetSize {
            targetSize = size
            let samples = WatchPipelines.samples
            colorMSAA = context.texture(width: size.x, height: size.y, format: .bgra8Unorm, samples: samples, label: "watch msaa")
            glowMSAA = context.texture(width: size.x, height: size.y, format: WatchPipelines.glowFormat, samples: samples, label: "watch glow msaa")
            depthMSAA = context.texture(width: size.x, height: size.y, format: WatchPipelines.depthFormat, samples: samples, label: "watch depth")
            glow = context.texture(width: size.x, height: size.y, format: WatchPipelines.glowFormat, label: "watch glow")
        }
        if shadowMap == nil {
            shadowMap = context.texture(width: 1536, height: 820, format: WatchPipelines.depthFormat, label: "watch shadow map")
            heightMap = context.texture(width: 512, height: 212, format: WatchPipelines.heightFormat, mipmapped: true, label: "watch heights")
            heightDepth = context.texture(width: 512, height: 212, format: WatchPipelines.depthFormat, usage: .renderTarget, label: "watch height depth")
        }
        return colorMSAA != nil && glowMSAA != nil && depthMSAA != nil && glow != nil && shadowMap != nil && heightMap != nil
    }
}
