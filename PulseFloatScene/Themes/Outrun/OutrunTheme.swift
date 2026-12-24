import Metal
import PulseFloatCore
import simd

/// 合成波公路：跑車開向巨大的夕陽，遠山的稜線是頻譜（Metal）。
///
/// 每幀先把天空與山脈畫成低解析度的倒影貼圖，再用 4× MSAA 把天空、濕路面、山脈、路邊、迴圈與車畫進 HDR 貼圖，最後疊上光暈。
/// 爆點的鏡頭、車的路徑與捲起來的路都是爆點秒數的函數（`OutrunScene`、`OutrunLoopShaders`），一定剛好接回平常的畫面。
@MainActor
final class OutrunTheme: GPUTheme {
    private static let hdr = MTLPixelFormat.rgba16Float
    private static let depth = MTLPixelFormat.depth32Float
    private static let trailVertices = 171 * 2
    private static let roadVertices = 221 * 2

    private let context: GPUContext
    private let glow: GlowPass
    private let bands: GPURing
    private var settings = SceneSettings()
    private var tones = OutrunTones(.glacier)
    private var beat = BeatField()
    private(set) var motion = OutrunMotion()
    private var baked = false
    private var mesh: (vertices: any MTLBuffer, indices: any MTLBuffer, count: Int)?
    private var palm: (any MTLTexture)?, asphalt: (any MTLTexture)?
    private var scene: (any MTLTexture)?, colorMSAA: (any MTLTexture)?, depthMSAA: (any MTLTexture)?, mirror: (any MTLTexture)?
    private let solid: (any MTLDepthStencilState)?, veil: (any MTLDepthStencilState)?, ignore: (any MTLDepthStencilState)?

    init(context: GPUContext) {
        self.context = context
        glow = GlowPass(context: context)
        bands = GPURing(device: context.device, label: "outrun bands")
        func state(_ compare: MTLCompareFunction, write: Bool) -> (any MTLDepthStencilState)? {
            let descriptor = MTLDepthStencilDescriptor()
            descriptor.depthCompareFunction = compare
            descriptor.isDepthWriteEnabled = write
            return context.device.makeDepthStencilState(descriptor: descriptor)
        }
        solid = state(.lessEqual, write: true)
        veil = state(.lessEqual, write: false)
        ignore = state(.always, write: false)
    }

    var isAtRest: Bool { beat.isAtRest && motion.isAtRest }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        tones = OutrunTones(settings.palette)
    }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        motion.update(frame: frame, beat: beat, amount: settings.effects.amount)
    }

    func encode(_ pass: GPUPass) {
        let quality = pass.isThumbnail || settings.quality == .low ? 0 : settings.quality == .medium ? 1 : 2
        prepareTextures(pass, quality: quality)
        bake(pass)
        guard let scene, let mirror, let heights = bands.upload(motion.ridge) else {
            pass.encoder()?.endEncoding()
            return
        }
        let view = OutrunScene(width: Float(scene.width), height: Float(scene.height), motion: motion, beat: beat, tones: tones,
                               amount: settings.effects.amount, detail: Float(quality))
        let audio = beat.uniforms(pass, colors: (SIMD3(repeating: 1), SIMD3(repeating: 1), SIMD3(repeating: 1)), effects: settings.effects)
        encodeMirror(pass, mirror, view: view, heights: heights)
        encodeScene(pass, scene, mirror: mirror, view: view, audio: audio, heights: heights, thumbnail: pass.isThumbnail)

        let bloom = glow.blur(scene, commandBuffer: pass.commandBuffer, levels: quality == 0 ? 4 : quality == 1 ? 6 : 7, spread: 0.55, threshold: 0.75)
        pass.fullscreen(context.renderPipeline(OutrunShaders.source, fragment: "outrun_composite_fragment"), label: "outrun composite") { encoder in
            encoder.setUniforms(view, index: 0, vertex: false)
            encoder.setUniforms(SIMD4<Float>(bloom == nil ? 0 : 0.30 * (0.7 + 0.3 * settings.effects.amount), pass.scale, 0, 0), index: 1, vertex: false)
            encoder.setFragmentTexture(scene, index: 0)
            encoder.setFragmentTexture(bloom ?? scene, index: 1)
        }
    }

    // MARK: - 準備

    private func prepareTextures(_ pass: GPUPass, quality: Int) {
        // 高畫質在一般大小的視窗多畫一些像素，細線與車尾的燈格才銳利。
        let ratio = pass.isThumbnail ? 1 : quality == 0 ? 0.7 : quality == 2 ? min(1.5, max(1, 1600 / Double(pass.width))) : 1
        let width = max(1, Int(Double(pass.width) * ratio)), height = max(1, Int(Double(pass.height) * ratio))
        guard scene?.width != width || scene?.height != height else { return }
        scene = context.texture(width: width, height: height, format: Self.hdr, label: "outrun scene")
        colorMSAA = context.texture(width: width, height: height, format: Self.hdr, samples: 4, label: "outrun msaa")
        depthMSAA = context.texture(width: width, height: height, format: Self.depth, samples: 4, label: "outrun depth")
        mirror = context.texture(width: min(640, max(64, width * 3 / 4)), height: min(200, max(24, height / 2)), format: Self.hdr, label: "outrun mirror")
    }

    /// 車的網格、棕櫚樹與柏油的貼圖只做一次；爆點才用到的 pipeline 也先建立，大場面的那一幀才不會停頓。
    private func bake(_ pass: GPUPass) {
        guard !baked else { return }
        baked = true
        let car = OutrunCar()
        if let vertices = context.device.makeBuffer(bytes: car.vertices, length: car.vertices.count * MemoryLayout<OutrunCar.Vertex>.stride, options: .storageModeShared),
           let indices = context.device.makeBuffer(bytes: car.indices, length: car.indices.count * 2, options: .storageModeShared) {
            mesh = (vertices, indices, car.indices.count)
        }
        asphalt = context.texture(width: 512, height: 512, format: .rgba8Unorm, mipmapped: true, label: "outrun asphalt")
        palm = context.texture(width: 384, height: 576, format: .rgba8Unorm, mipmapped: true, label: "outrun palm")
        guard let asphalt, let palm else { return }
        pass.fullscreen(context.renderPipeline(OutrunShaders.source, fragment: "outrun_asphalt_fragment", format: .rgba8Unorm), to: asphalt) { _ in }
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = context.texture(width: 384, height: 576, format: .rgba8Unorm, samples: 4, label: "outrun palm msaa")
        descriptor.colorAttachments[0].resolveTexture = palm
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].storeAction = .multisampleResolve
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        if let encoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) {
            if let trunk = context.renderPipeline(OutrunShaders.source, vertex: "outrun_trunk_vertex", fragment: "outrun_leaf_fragment", format: .rgba8Unorm, samples: 4) {
                encoder.setRenderPipelineState(trunk)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 82)
            }
            if let leaf = context.renderPipeline(OutrunShaders.source, vertex: "outrun_leaf_vertex", fragment: "outrun_leaf_fragment", format: .rgba8Unorm, samples: 4) {
                encoder.setRenderPipelineState(leaf)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3, instanceCount: 15 * 46 * 2)
            }
            encoder.endEncoding()
        }
        if let blit = pass.commandBuffer.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: asphalt)
            blit.generateMipmaps(for: palm)
            blit.endEncoding()
        }
        _ = stage("outrun_road_vertex", "outrun_road_fragment")
        _ = stage("outrun_trail_vertex", "outrun_trail_fragment")
    }

    private func stage(_ vertex: String, _ fragment: String) -> (any MTLRenderPipelineState)? {
        context.renderPipeline(OutrunShaders.source, vertex: vertex, fragment: fragment, format: Self.hdr, blend: .premultiplied, samples: 4, depth: Self.depth)
    }

    // MARK: - 每幀

    private func encodeMirror(_ pass: GPUPass, _ mirror: any MTLTexture, view: OutrunScene, heights: any MTLBuffer) {
        guard let encoder = pass.encoder(to: mirror, label: "outrun mirror") else { return }
        defer { encoder.endEncoding() }
        guard let sky = context.renderPipeline(OutrunShaders.source, fragment: "outrun_mirror_fragment", format: Self.hdr),
              let ridge = context.renderPipeline(OutrunShaders.source, vertex: "outrun_ridge_vertex", fragment: "outrun_ridge_fragment", format: Self.hdr, blend: .premultiplied) else { return }
        encoder.setRenderPipelineState(sky)
        encoder.setUniforms(view, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.setRenderPipelineState(ridge)
        drawRidge(encoder, heights, flat: 1)
    }

    private func drawRidge(_ encoder: any MTLRenderCommandEncoder, _ heights: any MTLBuffer, flat: Float) {
        encoder.setVertexBuffer(heights, offset: 0, index: 1)
        encoder.setUniforms(SIMD4<Float>(flat, 0, 0, 0), index: 2, fragment: false)
        encoder.setUniforms(SIMD4<Float>(flat, 0, 0, 0), index: 1, vertex: false)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: (OutrunMotion.columns - 1) * 3 * 6, instanceCount: OutrunMotion.ranges)
    }

    private func encodeScene(_ pass: GPUPass, _ target: any MTLTexture, mirror: any MTLTexture, view: OutrunScene, audio: GPUAudio, heights: any MTLBuffer, thumbnail: Bool) {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = colorMSAA
        descriptor.colorAttachments[0].resolveTexture = target
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].storeAction = .multisampleResolve
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        descriptor.depthAttachment.texture = depthMSAA
        descriptor.depthAttachment.loadAction = .clear
        descriptor.depthAttachment.storeAction = .dontCare
        descriptor.depthAttachment.clearDepth = 1
        guard let encoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = "outrun"
        defer { encoder.endEncoding() }
        encoder.setUniforms(view, index: 0)
        encoder.setUniforms(audio, index: 1)
        encoder.setDepthStencilState(ignore)
        if let world = stage("outrun_world_vertex", "outrun_world_fragment") {
            encoder.setRenderPipelineState(world)
            encoder.setFragmentTexture(mirror, index: 0)
            encoder.setFragmentTexture(asphalt, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        if let ridge = stage("outrun_ridge_vertex", "outrun_ridge_fragment") {
            encoder.setRenderPipelineState(ridge)
            drawRidge(encoder, heights, flat: 0)
        }
        if !thumbnail { drawRoadside(encoder, side: -1) }
        encoder.setDepthStencilState(solid)
        if beat.drop.strength > 0, let road = stage("outrun_road_vertex", "outrun_road_fragment") {
            encoder.setRenderPipelineState(road)
            encoder.setUniforms(audio, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: Self.roadVertices)
        }
        if let mesh, let car = stage("outrun_car_vertex", "outrun_car_fragment") {
            encoder.setRenderPipelineState(car)
            encoder.setVertexBuffer(mesh.vertices, offset: 0, index: 0)
            encoder.setUniforms(view, index: 1, fragment: false)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: mesh.count, indexType: .uint16, indexBuffer: mesh.indices, indexBufferOffset: 0)
        }
        encoder.setDepthStencilState(veil)
        encoder.setUniforms(view, index: 0)
        drawRoadside(encoder, side: 1)
        if beat.drop.strength > 0, let trail = stage("outrun_trail_vertex", "outrun_trail_fragment") {
            encoder.setRenderPipelineState(trail)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: Self.trailVertices, instanceCount: 2)
        }
        if let flare = stage("outrun_flare_vertex", "outrun_flare_fragment") {
            encoder.setRenderPipelineState(flare)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: beat.drop.strength > 0 ? 123 + 210 : 3)
        }
    }

    /// side 為 -1 時畫濕路面上的倒影。
    private func drawRoadside(_ encoder: any MTLRenderCommandEncoder, side: Float) {
        encoder.setUniforms(SIMD4<Float>(side, 0, 0, 0), index: 1)
        if let tube = stage("outrun_tube_vertex", "outrun_tube_fragment") {
            encoder.setRenderPipelineState(tube)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 40)
        }
        if let palms = stage("outrun_palm_vertex", "outrun_palm_fragment") {
            encoder.setRenderPipelineState(palms)
            encoder.setFragmentTexture(palm, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 24)
        }
    }
}
