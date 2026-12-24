import Metal
import PulseFloatCore
import simd

/// 脈動晶片：斜俯視的電路板中央一顆封裝好的晶片，大鼓是它的心跳（Metal）。
/// 光由核心出發，沿著蓋板的蝕刻線、接腳、走線一路傳到板子邊緣；64 條走線由左到右是低到高，越響光走得越遠。
@MainActor
final class BoardTheme: GPUTheme {
    /// 與 MSL 的 Board 逐位元相同。
    private struct Uniforms: BitwiseCopyable {
        var right, up, back, target, view, lid, die, state, heart, shock: SIMD4<Float>
        var core, glow, rim, deep, warm, hot, metal: SIMD4<Float>
    }

    private static let format = MTLPixelFormat.rgba16Float, depthFormat = MTLPixelFormat.depth32Float

    private let context: GPUContext
    private let geometry: BoardGeometry?
    private let bandRing, flareRing: GPURing
    private let bloom: GlowPass
    private var settings = SceneSettings()
    private var colors = BoardColors(.glacier)
    private var beat = BeatField()
    private var motion = BoardMotion()
    private var flares = BoardFlares()
    private var bands = [SIMD4<Float>](repeating: .zero, count: BoardLayout.bandCount)
    private var targetKey = SIMD3(0, 0, 0)
    private var colorMSAA, depth, board, scene, bright: (any MTLTexture)?

    init(context: GPUContext) {
        self.context = context
        geometry = BoardGeometry.shared(context)
        bandRing = GPURing(device: context.device, label: "board bands")
        flareRing = GPURing(device: context.device, label: "board flares")
        bloom = GlowPass(context: context)
    }

    var isAtRest: Bool { beat.isAtRest && motion.isSettled }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        colors = BoardColors(settings.palette)
    }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        motion.update(frame: frame, beat: beat)
    }

    // MARK: - 繪製

    func encode(_ pass: GPUPass) {
        let samples = settings.quality == .low ? 1 : 4, small = pass.isThumbnail
        let drop = BoardDrop(beat.drop)
        func pipeline(_ vertex: String, _ fragment: String, blend: GPUContext.Blend = .premultiplied) -> (any MTLRenderPipelineState)? {
            context.renderPipeline(BoardShaders.source, vertex: vertex, fragment: fragment, format: Self.format, blend: blend, samples: samples, depth: Self.depthFormat)
        }
        // 一定要用到的 pipeline 先拿到手：encoder 開了就得結束，不能半途離開。
        guard let geometry, prepareTargets(pass, samples: samples), let board, let scene, let bright,
              let ground = pipeline("fullscreen_vertex", "board_ground", blend: .none), let back = pipeline("fullscreen_vertex", "board_lens", blend: .none) else {
            pass.encoder(label: "board clear")?.endEncoding()
            return
        }
        let sway = motion.sway, camera = BoardCamera(yaw: 0.092 + sway * 0.030 * beat.wave(0.23), pitch: 0.655 + sway * 0.014 * beat.wave(0.31, 1),
                                                     zoom: drop.zoom, raise: drop.raise, aspect: pass.size.x / max(1, pass.size.y))
        fillBands(geometry.layout)
        flares.collect(layout: geometry.layout, motion: motion, beat: beat, drop: drop, camera: camera, colors: colors, amount: settings.amount, isSimple: small)
        guard let bandBuffer = bandRing.upload(bands) else { return }
        let flareBuffer = flareRing.upload(flares.list)
        let uniforms = makeUniforms(pass, drop: drop, camera: camera)
        let audio = beat.uniforms(pass, colors: (colors.core, colors.glow, colors.rim), amount: settings.amount)
        let lens = SIMD4<Float>(small || settings.quality == .low ? 0 : settings.quality == .medium ? 16 : 30, 0.62, 0, 0)

        func begin(_ target: any MTLTexture, _ label: String) -> (any MTLRenderCommandEncoder)? {
            guard let encoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor(target, samples: samples)) else { return nil }
            encoder.label = label
            encoder.setUniforms(uniforms, index: 1)
            encoder.setUniforms(audio, index: 2)
            encoder.setUniforms(lens, index: 4, vertex: false)
            encoder.setVertexBuffer(bandBuffer, offset: 0, index: 3)
            encoder.setFragmentBuffer(bandBuffer, offset: 0, index: 3)
            encoder.setDepthStencilState(geometry.always)
            return encoder
        }
        func draw(_ encoder: any MTLRenderCommandEncoder, _ state: (any MTLRenderPipelineState)?, _ buffer: (any MTLBuffer)?, _ type: MTLPrimitiveType,
                  _ vertices: Int, _ range: Range<Int>) {
            guard let state, let buffer, !range.isEmpty else { return }
            encoder.setRenderPipelineState(state)
            encoder.setVertexBuffer(buffer, offset: 0, index: 0)
            encoder.drawPrimitives(type: type, vertexStart: 0, vertexCount: vertices, instanceCount: range.count, baseInstance: range.lowerBound)
        }
        let layout = geometry.layout, solid = pipeline("board_solid_vertex", "board_solid")

        // 板子與上面的走線、零件：稍後整張一起離焦。
        guard let under = begin(board, "board ground") else { return }
        under.setRenderPipelineState(ground)
        under.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        draw(under, pipeline("board_wire_vertex", "board_wire"), geometry.traces, .triangleStrip, 4, 0..<layout.traces.count)
        draw(under, pipeline("board_pad_vertex", "board_pad"), geometry.pads, .triangleStrip, 4, 0..<layout.pads.count)
        under.setDepthStencilState(geometry.nearest)
        draw(under, solid, geometry.parts, .triangle, 240, 0..<layout.parts.count)
        under.endEncoding()

        // 晶片永遠在焦點上。
        guard let over = begin(scene, "board chip") else { return }
        over.setRenderPipelineState(back)
        over.setFragmentTexture(board, index: 0)
        over.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        let flare = pipeline("board_flare_vertex", "board_flare")
        draw(over, flare, flareBuffer, .triangleStrip, 4, 0..<flares.behind)
        over.setDepthStencilState(geometry.nearest)
        draw(over, solid, geometry.solids, .triangle, 240, BoardGeometry.base)
        draw(over, pipeline("board_pin_vertex", "board_pin"), geometry.pins, .triangle, 96, 0..<layout.pins.count)
        if drop.open > 0 {
            draw(over, solid, geometry.solids, .triangle, 240, BoardGeometry.core)
            draw(over, pipeline("board_thread_vertex", "board_thread"), geometry.solids, .triangleStrip, 4, 0..<BoardLayout.bandCount)
        }
        // 打開時蓋板變成半透明的玻璃，看得到底下的晶粒，所以最後才畫。
        draw(over, solid, geometry.solids, .triangle, 240, BoardGeometry.lid)
        over.setDepthStencilState(geometry.always)
        draw(over, pipeline("board_etch_vertex", "board_etch"), geometry.etching, .triangleStrip, 4, 0..<layout.etching.count)
        draw(over, pipeline("board_dot_vertex", "board_dot"), geometry.dots, .triangleStrip, 4, 0..<layout.dots.count)
        draw(over, flare, flareBuffer, .triangleStrip, 4, flares.behind..<flares.list.count)
        over.endEncoding()

        pass.fullscreen(context.renderPipeline(BoardShaders.source, fragment: "board_bright", format: Self.format), to: bright, label: "board bright") {
            $0.setFragmentTexture(scene, index: 0)
        }
        let light = bloom.blur(bright, commandBuffer: pass.commandBuffer, levels: small ? 3 : settings.quality == .low ? 4 : 6, spread: 0.35)
        pass.fullscreen(context.renderPipeline(BoardShaders.source, fragment: "board_finish"), label: "board finish") {
            $0.setUniforms(lens, index: 4, vertex: false)
            $0.setFragmentTexture(scene, index: 0)
            $0.setFragmentTexture(light ?? bright, index: 1)
        }
    }

    private func descriptor(_ target: any MTLTexture, samples: Int) -> MTLRenderPassDescriptor {
        let made = MTLRenderPassDescriptor()
        made.colorAttachments[0].texture = samples > 1 ? colorMSAA : target
        made.colorAttachments[0].resolveTexture = samples > 1 ? target : nil
        made.colorAttachments[0].loadAction = .dontCare
        made.colorAttachments[0].storeAction = samples > 1 ? .multisampleResolve : .store
        made.depthAttachment.texture = depth
        made.depthAttachment.loadAction = .clear
        made.depthAttachment.storeAction = .dontCare
        made.depthAttachment.clearDepth = 1
        return made
    }

    /// 每個頻段的光走到哪個弧長、多亮。靜止時接腳旁邊留一小段。
    private func fillBands(_ layout: BoardLayout) {
        var i = 0
        while i < bands.count {
            let span = layout.spans[i], level = motion.levels[i]
            bands[i] = SIMD4(span.x + 7 + (span.y - span.x - 7) * pow(level, 0.9), level, 0, 0)
            i += 1
        }
    }

    private func makeUniforms(_ pass: GPUPass, drop: BoardDrop, camera: BoardCamera) -> Uniforms {
        let amount = settings.amount, small = pass.isThumbnail
        let open = drop.open, turn = drop.turn, twist = 0.32 * sin(2 * turn)
        let lift = BoardMotion.hop(beat) * 1.9 * (0.5 + 0.5 * amount)
        let unit = Float(pass.height) * camera.scale.y / 2
        func color(_ c: SIMD3<Float>) -> SIMD4<Float> { SIMD4(c, 1) }
        return Uniforms(
            right: SIMD4(camera.right, camera.scale.x), up: SIMD4(camera.up, camera.scale.y), back: SIMD4(camera.back, 1 / camera.distance),
            target: SIMD4(camera.target, camera.shift), view: SIMD4(unit, pass.scale, small ? 0 : 1, small ? 0 : 0.021 * Float(pass.height)),
            lid: SIMD4(cos(turn), sin(turn), 62 * open, drop.blended), die: SIMD4(cos(twist), sin(twist), 14 * open, min(1, open)),
            state: SIMD4(motion.playing, motion.flow, motion.charge, motion.loudness),
            heart: SIMD4(BoardMotion.swell(beat) * min(1.35, 0.6 + 0.4 * amount), min(1, motion.charge * 0.9 + 0.5 * drop.burst), drop.burst, lift),
            shock: drop.rings, core: color(colors.core), glow: color(colors.glow), rim: color(colors.rim), deep: color(colors.deep),
            warm: color(colors.warm), hot: color(colors.hot), metal: color(colors.metal))
    }

    /// 尺寸或取樣數改變時重建貼圖；平常只比對大小。
    private func prepareTargets(_ pass: GPUPass, samples: Int) -> Bool {
        let key = SIMD3(pass.width, pass.height, samples)
        if key != targetKey {
            targetKey = key
            let (w, h) = (pass.width, pass.height)
            colorMSAA = samples > 1 ? context.texture(width: w, height: h, format: Self.format, samples: samples, label: "board msaa") : nil
            depth = context.texture(width: w, height: h, format: Self.depthFormat, usage: .renderTarget, samples: samples, label: "board depth")
            board = context.texture(width: w, height: h, format: Self.format, label: "board ground")
            scene = context.texture(width: w, height: h, format: Self.format, label: "board scene")
            bright = context.texture(width: max(1, w / 2), height: max(1, h / 2), format: Self.format, label: "board bright")
        }
        return depth != nil && board != nil && scene != nil && bright != nil && (samples == 1 || colorMSAA != nil)
    }
}
