import Foundation
import Metal
import PulseFloatCore
import simd

/// 「無限」：240 片鰭片組成的 ∞ 雕塑，真正的 3D 著色（深度緩衝、4× MSAA、投影陰影、鰭片間的遮蔽）。
/// 鰭片隨所在頻率伸長；每個大鼓讓一道脈衝沿迴圈奔跑，鰭片依序被掀起，整座雕塑輕輕後座。
@MainActor
final class MobiusTheme: GPUTheme {
    /// 與 MSL 的 `Scene` 逐位元相同；欄位說明見 `MobiusShaders`。
    private struct Uniforms: BitwiseCopyable {
        var right, up, forward, offset, viewport, shape: SIMD4<Float>
        var base0, base1, base2, base3, base4: SIMD4<Float>
        var pulse, accent, lightRight, lightUp, lightDir: SIMD4<Float>
        var lamps: Lamps
    }

    /// 奔跑中的脈衝同時是點光源，最多 8 顆。
    private struct Lamps: BitwiseCopyable {
        var near = simd_float4x4(), far = simd_float4x4()
        var nearTone = SIMD4<Float>(repeating: 0), farTone = SIMD4<Float>(repeating: 0)
        static let capacity = 8

        subscript(i: Int) -> (light: SIMD4<Float>, tone: Float) {
            get { i < 4 ? (near[i], nearTone[i]) : (far[i - 4], farTone[i - 4]) }
            set {
                if i < 4 { near[i] = newValue.light; nearTone[i] = newValue.tone } else { far[i - 4] = newValue.light; farTone[i - 4] = newValue.tone }
            }
        }
    }

    private let context: GPUContext
    private let pipelines: MobiusPipelines?
    private let labels: Canvas2D
    private let bloom: GlowPass
    private let groundBlur: GlowPass
    private let stateRing: GPURing
    private var settings = SceneSettings()
    private var look = SceneMaterials.look(style: .porcelain, palette: .aurora)
    private var colors = SculptureStyleColors.of(.porcelain)
    private var beat = BeatField()
    private var motion: MobiusMotion
    private var cut = MobiusCut()
    private var cutPipelines: MobiusCutPipelines?
    private var fit = MobiusGeometry.Fit(scale: 1, center: .zero)
    private var fitSize = SIMD2<Float>(0, 0)
    private var readoutAge: Float = 1
    private var readout = MobiusTheme.silentReadout

    private var colorMSAA, depthMSAA, glowSource, glowDepth, shadowMap, groundMap: (any MTLTexture)?

    private static let silentReadout = "LVL  −∞  dB"

    init(context: GPUContext) {
        self.context = context
        pipelines = MobiusPipelines.shared(context)
        labels = Canvas2D(context: context)
        bloom = GlowPass(context: context)
        groundBlur = GlowPass(context: context)
        stateRing = GPURing(device: context.device, label: "mobius fins")
        motion = MobiusMotion(frames: pipelines?.geometry ?? [])
    }

    var ownsDrop: Bool { true }

    var isAtRest: Bool { beat.isAtRest && motion.isSettled && !cut.isActive }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        look = SceneMaterials.look(style: settings.style, palette: settings.palette)
        colors = SculptureStyleColors.of(settings.style)
    }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        cut.update(beat)
        motion.update(beat: beat, frame: frame, amount: settings.effects.amount)
        readoutAge += beat.dt
        if beat.level <= 0.001 {
            readout = Self.silentReadout
        } else if readoutAge >= 0.125 {
            readoutAge = 0
            let db = 60 - beat.level * 60
            let digits = String(format: "%.1f", db)
            readout = "LVL " + (digits.count < 4 ? " " : "") + "−" + digits + " dB"
        }
    }

    // MARK: - 繪製

    func encode(_ pass: GPUPass) {
        guard let pipelines, let states = stateRing.upload(motion.fins), prepareTargets(pass) else {
            clear(pass)
            return
        }
        let small = pass.isThumbnail
        // 相鄰鰭片不到 3 px 時抽掉幾片，縮圖才不會變成一團灰。
        let spacing = fit.scale * 5.6 / Float(MobiusGeometry.finCount)
        let skip = spacing < 1.8 ? 3 : (spacing < 3 ? 2 : 1)
        let shadows = settings.quality != .low && !small
        let uniforms = makeUniforms(pass, skip: skip, shadowTaps: shadows ? (settings.quality == .high ? 14 : 8) : 0)
        if cut.isActive && !small && cutPipelines == nil { cutPipelines = MobiusCutPipelines(context) }
        var scene = SceneBuffers(uniforms: uniforms, states: states, pipelines: pipelines, instances: MobiusGeometry.finCount / skip)
        if cut.isActive && !small, let cutPipelines { scene.cut = (cutPipelines, cut.uniforms(amount: settings.effects.amount, small: small)) }
        if shadows { encodeShadowMap(pass, scene) }
        let ground = small ? nil : encodeGround(pass, scene)
        encodeSculpture(pass, scene, ground: ground)
        encodeGlow(pass, scene)
        if pass.size.y >= 110, pass.size.x >= 260 { drawLabels(pass) }
    }

    /// 主體本身會發光的風格。
    private var lampAmount: Float {
        switch settings.style {
        case .neon: 1
        case .aurora: 0.35
        default: 0
        }
    }

    private struct SceneBuffers {
        var uniforms: Uniforms
        var states: any MTLBuffer
        var pipelines: MobiusPipelines
        var instances: Int
        /// 爆點剪開的環帶：每片分成兩半，用另一組 pipeline 畫。
        var cut: (pipelines: MobiusCutPipelines, uniforms: MobiusCut.Uniforms)?

        @MainActor
        func bind(_ encoder: any MTLRenderCommandEncoder) {
            encoder.setVertexBuffer(pipelines.vertices, offset: 0, index: 0)
            encoder.setUniforms(uniforms, index: 1)
            encoder.setVertexBuffer(pipelines.frames, offset: 0, index: 2)
            encoder.setVertexBuffer(states, offset: 0, index: 3)
            if let cut { encoder.setUniforms(cut.uniforms, index: 4) }
        }

        @MainActor
        func drawFins(_ encoder: any MTLRenderCommandEncoder, _ pipeline: any MTLRenderPipelineState) {
            encoder.setRenderPipelineState(pipeline)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: pipelines.indexCount, indexType: .uint16,
                                          indexBuffer: pipelines.indices, indexBufferOffset: 0, instanceCount: cut == nil ? instances : 2 * MobiusGeometry.finCount)
        }

        @MainActor
        func drawRail(_ encoder: any MTLRenderCommandEncoder, _ pipeline: any MTLRenderPipelineState) {
            encoder.setRenderPipelineState(pipeline)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 48, instanceCount: (cut == nil ? 1 : 2) * MobiusGeometry.finCount)
        }
    }

    private func makeUniforms(_ pass: GPUPass, skip: Int, shadowTaps: Float) -> Uniforms {
        let size = SIMD2(Float(pass.width), Float(pass.height))
        let sway = cut.isActive ? motion.sway * cut.sway : motion.sway
        let yaw = sway * MobiusGeometry.yawRange * beat.wave(0.378)
        let tilt = MobiusGeometry.pitch + sway * MobiusGeometry.pitchRange * beat.wave(0.241) - motion.recoil.y
        let view = MobiusGeometry.basis(yaw: yaw, pitch: tilt)
        let key = simd_normalize(view.right * -0.50 + view.up * 0.70 + view.forward * 0.51)
        let lightRight = simd_normalize(simd_cross(SIMD3(0, 1, 0), key)), lightUp = simd_cross(key, lightRight)
        func base(_ i: Int, _ extra: Float) -> SIMD4<Float> { SIMD4(SceneMaterials.linear(look.base[min(i, look.base.count - 1)]), extra) }
        let amount = settings.effects.amount
        // 縮圖裡鰭片只剩一兩個像素：導軌加粗並換成主體色，∞ 的輪廓才連得起來。
        let small = pass.isThumbnail, thickness: Float = small ? 0.0064 : 0.0052
        return Uniforms(
            right: SIMD4(view.right, 2 * fit.scale / size.x), up: SIMD4(view.up, 2 * fit.scale / size.y),
            forward: SIMD4(view.forward, 1 / MobiusGeometry.cameraDistance),
            offset: SIMD4(fit.center.x / size.x * 2 - 1, 1 - fit.center.y / size.y * 2, motion.recoil.x, Float(skip)),
            viewport: SIMD4(size.x, size.y, pass.scale, Float(MobiusGeometry.finCount)),
            shape: SIMD4(0.034, 0.021, thickness, small ? 0.040 : 0.0125),
            base0: base(0, Float(look.roughness)), base1: base(1, Float(look.metalness)), base2: base(2, lampAmount),
            base3: base(3, shadowTaps), base4: base(4, amount),
            pulse: SIMD4(SceneMaterials.linear(look.pulse), 0.35 + 0.65 * amount),
            accent: SIMD4(SceneMaterials.linear(look.accent), MobiusGeometry.groundY),
            lightRight: SIMD4(lightRight, 1.36), lightUp: SIMD4(lightUp, small ? 0.85 : 0.16),
            lightDir: SIMD4(key, Float(lampCount)), lamps: makeLamps())
    }

    private var lampCount: Int { min(Lamps.capacity, motion.runners.count + (cut.sparks().light > 0 ? 2 : 0)) }

    private func makeLamps() -> Lamps {
        var lamps = Lamps()
        guard let frames = pipelines?.geometry, !frames.isEmpty else { return lamps }
        var i = 0
        func place(_ u: Float) -> SIMD4<Float> {
            let x = (u - u.rounded(.down)) * Float(frames.count), n = Int(x) % frames.count
            return simd_mix(frames[n].position, frames[(n + 1) % frames.count].position, SIMD4(repeating: x - x.rounded(.down)))
        }
        while i < min(Lamps.capacity, motion.runners.count) {
            let runner = motion.runners[i]
            // 最亮的是波前後面那一小段，光源中心稍微落後。
            let u = runner.head + (runner.isKick ? -0.012 : 0.006), p = place(u)
            lamps[i] = (SIMD4(p.x, p.y, p.z, runner.envelope * (runner.isKick ? 1 : 0.35)), MobiusGeometry.frequencyPosition(u))
            i += 1
        }
        // 剪開環帶的兩個光點也照亮四周。
        let sparks = cut.sparks()
        var k = 0
        while k < 2 && i < lampCount {
            let p = place(sparks.u[k])
            lamps[i] = (SIMD4(p.x, p.y, p.z, sparks.light), MobiusGeometry.frequencyPosition(sparks.u[k]))
            i += 1
            k += 1
        }
        return lamps
    }

    private func encodeShadowMap(_ pass: GPUPass, _ scene: SceneBuffers) {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.depthAttachment.texture = shadowMap
        descriptor.depthAttachment.loadAction = .clear
        descriptor.depthAttachment.storeAction = .store
        descriptor.depthAttachment.clearDepth = 1
        guard let encoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = "mobius shadow map"
        encoder.setDepthStencilState(scene.pipelines.nearest)
        scene.bind(encoder)
        scene.drawFins(encoder, scene.cut?.pipelines.shadow ?? scene.pipelines.shadow)
        encoder.endEncoding()
    }

    private func encodeGround(_ pass: GPUPass, _ scene: SceneBuffers) -> (any MTLTexture)? {
        guard let groundMap, let pipeline = context.renderPipeline(MobiusShaders.source, vertex: "fin_ground_vertex", fragment: "fin_ground_fragment",
                                                                   format: .rgba16Float, blend: .additive),
              let encoder = pass.encoder(to: groundMap, label: "mobius ground") else { return nil }
        scene.bind(encoder)
        scene.drawFins(encoder, scene.cut?.pipelines.ground ?? pipeline)
        encoder.endEncoding()
        return groundBlur.blur(groundMap, commandBuffer: pass.commandBuffer, levels: 5, spread: 0.8)
    }

    private func encodeSculpture(_ pass: GPUPass, _ scene: SceneBuffers, ground: (any MTLTexture)?) {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = colorMSAA
        descriptor.colorAttachments[0].resolveTexture = pass.target
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].storeAction = .multisampleResolve
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        descriptor.depthAttachment.texture = depthMSAA
        descriptor.depthAttachment.loadAction = .clear
        descriptor.depthAttachment.storeAction = .dontCare
        descriptor.depthAttachment.clearDepth = 1
        guard let encoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = "mobius"
        scene.bind(encoder)
        if let ground {
            encoder.setDepthStencilState(scene.pipelines.ignore)
            encoder.setRenderPipelineState(scene.pipelines.ground)
            encoder.setFragmentTexture(ground, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        encoder.setDepthStencilState(scene.pipelines.nearest)
        encoder.setFragmentTexture(shadowMap, index: 0)
        scene.drawRail(encoder, scene.cut?.pipelines.rail ?? scene.pipelines.rail)
        scene.drawFins(encoder, scene.cut?.pipelines.fins ?? scene.pipelines.fins)
        encoder.endEncoding()
    }

    /// 發光來源要有自己的深度緩衝，被前面緞帶擋住的脈衝才不會透過來。
    private func encodeGlow(_ pass: GPUPass, _ scene: SceneBuffers) {
        guard !beat.isAtRest || !motion.isSettled, let glowSource else { return }
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = glowSource
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].storeAction = .store
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        descriptor.depthAttachment.texture = glowDepth
        descriptor.depthAttachment.loadAction = .clear
        descriptor.depthAttachment.storeAction = .dontCare
        descriptor.depthAttachment.clearDepth = 1
        guard let encoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = "mobius glow source"
        encoder.setDepthStencilState(scene.pipelines.nearest)
        scene.bind(encoder)
        scene.drawRail(encoder, scene.cut?.pipelines.railGlow ?? scene.pipelines.railGlow)
        scene.drawFins(encoder, scene.cut?.pipelines.finGlow ?? scene.pipelines.finGlow)
        encoder.endEncoding()
        guard let light = bloom.blur(glowSource, commandBuffer: pass.commandBuffer, levels: pass.isThumbnail ? 3 : 5, spread: 0.55) else { return }
        bloom.composite(light, over: pass.target, commandBuffer: pass.commandBuffer, intensity: 0.55, haze: 0.75)
    }

    /// 標本標籤：實心小色塊配反白字，不依賴桌布深淺（顏色來自風格的標籤色）。
    private func drawLabels(_ original: GPUPass) {
        // 視窗很大時標籤等比放大（以 1/4 為一級，文字圖集才不會一直重畫）。
        let room = min(original.size.x / 540, original.size.y / 208), unit = min(2, max(1, (room * 4).rounded(.down) / 4))
        let pass = GPUPass(context: original.context, commandBuffer: original.commandBuffer, target: original.target, scale: original.scale * unit)
        labels.begin(pass)
        let size = pass.size, top: Float = 11, bottom = size.y - 22
        tag(size.x >= 480 ? "SPECIMEN ∞ — ANALYSIS" : "SPECIMEN ∞", x: 12, y: top, alignRight: false)
        tag(readout, x: size.x - 12, y: top, alignRight: true)
        tag("LOW ◂", x: 12, y: bottom, alignRight: false)
        tag("▸ HIGH", x: size.x - 12, y: bottom, alignRight: true)
        labels.end(pass, clear: false, bloom: 0)
    }

    private func tag(_ text: String, x: Float, y: Float, alignRight: Bool) {
        // 標籤一律深底淺字；標籤色偏亮的風格（極光、霓虹、石墨）改用文字色與外框色這一組，四個角落才不會搶走主角。
        let isDark = simd_dot(colors.tagBackground.0.simd, SIMD3(0.2126, 0.7152, 0.0722)) < 0.35
        let background = isDark ? colors.tagBackground.0 : colors.halo.0, foreground = isDark ? colors.tagForeground : colors.ink.0
        let fontSize: Float = 7.5, width = Float(text.count) * fontSize * 0.602 + 9
        let left = alignRight ? x - width : x
        labels.rect(x: left, y: y, width: width, height: 11.5, radius: 2, color: SIMD4(background.simd, 0.72))
        labels.text(text, x: left + 4.5, y: y + 8.5, size: fontSize, color: SIMD4(foreground.simd, 0.92))
    }

    private func clear(_ pass: GPUPass) { pass.encoder(label: "mobius clear")?.endEncoding() }

    /// 尺寸改變時重建貼圖與取景；平常只比對大小。
    private func prepareTargets(_ pass: GPUPass) -> Bool {
        let size = SIMD2(Float(pass.width), Float(pass.height))
        if size != fitSize {
            fitSize = size
            let small = pass.isThumbnail, unit = pass.scale
            let insets: (x: Float, top: Float, bottom: Float) = small ? (size.x * 0.03, size.y * 0.04, size.y * 0.04) : (10 * unit, 5 * unit, 8 * unit)
            fit = MobiusGeometry.fit(pipelines?.geometry ?? [], size: size, insets: insets)
            let halfWidth = max(1, pass.width / 2), halfHeight = max(1, pass.height / 2)
            colorMSAA = context.texture(width: pass.width, height: pass.height, format: .bgra8Unorm, samples: MobiusPipelines.samples, label: "mobius msaa")
            depthMSAA = context.texture(width: pass.width, height: pass.height, format: MobiusPipelines.depthFormat, samples: MobiusPipelines.samples, label: "mobius depth")
            glowSource = context.texture(width: halfWidth, height: halfHeight, label: "mobius glow")
            glowDepth = context.texture(width: halfWidth, height: halfHeight, format: MobiusPipelines.depthFormat, usage: .renderTarget, label: "mobius glow depth")
        }
        if shadowMap == nil {
            shadowMap = context.texture(width: 768, height: 768, format: MobiusPipelines.depthFormat, label: "mobius shadow map")
            groundMap = context.texture(width: 176, height: 96, label: "mobius ground map")
        }
        return colorMSAA != nil && depthMSAA != nil && shadowMap != nil
    }
}
