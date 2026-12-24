import Metal
import PulseFloatCore

/// 火箭發射的 pipeline、網格、噪聲與每個尺寸的貼圖。
@MainActor
final class RocketTargets {
    private static let hdr = MTLPixelFormat.rgba16Float, depth = MTLPixelFormat.depth32Float, samples = 4

    let sky, vapour, layer, hull, spark, halo, finish: any MTLRenderPipelineState
    let nearest, readOnly, ignore: any MTLDepthStencilState
    let vertices, indices: any MTLBuffer
    let indexCount: Int
    private(set) var solid: (any MTLTexture)?
    private(set) var back, front, scene, glow: (any MTLTexture)?
    private var colorMSAA, depthMSAA: (any MTLTexture)?
    private let context: GPUContext

    init?(context: GPUContext) {
        func pipeline(_ vertex: String = "fullscreen_vertex", _ fragment: String, blend: GPUContext.Blend = .none, inScene: Bool = true) -> (any MTLRenderPipelineState)? {
            context.renderPipeline(RocketShaders.source, vertex: vertex, fragment: fragment, format: Self.hdr, blend: blend,
                                   samples: inScene ? Self.samples : 1, depth: inScene ? Self.depth : .invalid)
        }
        func state(_ compare: MTLCompareFunction, write: Bool) -> (any MTLDepthStencilState)? {
            let descriptor = MTLDepthStencilDescriptor()
            descriptor.depthCompareFunction = compare
            descriptor.isDepthWriteEnabled = write
            return context.device.makeDepthStencilState(descriptor: descriptor)
        }
        let mesh = RocketParts.mesh, device = context.device
        guard let sky = pipeline("fullscreen_vertex", "rocket_sky_fragment"),
              let layer = pipeline("fullscreen_vertex", "rocket_layer_fragment", blend: .premultiplied),
              let hull = pipeline("rocket_hull_vertex", "rocket_hull_fragment", blend: .premultiplied),
              let spark = pipeline("rocket_spark_vertex", "rocket_spark_fragment", blend: .premultiplied),
              let halo = pipeline("fullscreen_vertex", "rocket_halo_fragment", inScene: false),
              let vapour = context.renderPipeline(RocketShaders.source, fragment: "rocket_vapour_fragment", format: Self.hdr, extraFormats: [Self.hdr]),
              let finish = context.renderPipeline(RocketShaders.source, fragment: "rocket_finish_fragment"),
              let nearest = state(.less, write: true), let readOnly = state(.less, write: false), let ignore = state(.always, write: false),
              let vertices = mesh.vertices.withUnsafeBytes({ raw in raw.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: raw.count) } }),
              let indices = mesh.indices.withUnsafeBytes({ raw in raw.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: raw.count) } })
        else { return nil }
        self.context = context
        (self.sky, self.layer, self.hull, self.spark, self.halo, self.vapour, self.finish) = (sky, layer, hull, spark, halo, vapour, finish)
        (self.nearest, self.readOnly, self.ignore) = (nearest, readOnly, ignore)
        (self.vertices, self.indices, indexCount) = (vertices, indices, mesh.indices.count)
    }

    /// 尺寸或畫質改變時重建；平常只比對大小。
    func prepare(_ pass: GPUPass, quality: RenderQuality) -> Bool {
        if solid == nil { bakeSolid(pass) }
        if scene?.width != pass.width || scene?.height != pass.height {
            scene = context.texture(width: pass.width, height: pass.height, format: Self.hdr, label: "rocket scene")
            colorMSAA = context.texture(width: pass.width, height: pass.height, format: Self.hdr, samples: Self.samples, label: "rocket msaa")
            depthMSAA = context.texture(width: pass.width, height: pass.height, format: Self.depth, samples: Self.samples, label: "rocket depth")
            glow = context.texture(width: max(1, pass.width / 4), height: max(1, pass.height / 4), format: Self.hdr, label: "rocket glow")
        }
        let budget: Float = quality == .high ? 260_000 : quality == .medium ? 130_000 : 60_000
        let detail = min(1, (budget / Float(pass.width * pass.height)).squareRoot())
        let width = max(1, Int(Float(pass.width) * detail)), height = max(1, Int(Float(pass.height) * detail))
        if back?.width != width || back?.height != height {
            back = context.texture(width: width, height: height, format: Self.hdr, label: "rocket vapour back")
            front = context.texture(width: width, height: height, format: Self.hdr, label: "rocket vapour front")
        }
        return solid != nil && scene != nil && colorMSAA != nil && depthMSAA != nil && glow != nil && back != nil && front != nil
    }

    private func bakeSolid(_ pass: GPUPass) {
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type3D
        descriptor.pixelFormat = .rg8Unorm
        (descriptor.width, descriptor.height, descriptor.depth) = (64, 64, 64)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let kernel = context.computePipeline(RocketShaders.source, "rocket_solid_kernel"),
              let texture = context.device.makeTexture(descriptor: descriptor), let encoder = pass.commandBuffer.makeComputeCommandEncoder() else { return }
        encoder.label = "rocket solid"
        encoder.setComputePipelineState(kernel)
        encoder.setTexture(texture, index: 0)
        encoder.dispatchThreadgroups(MTLSize(width: 16, height: 16, depth: 16), threadsPerThreadgroup: MTLSize(width: 4, height: 4, depth: 4))
        encoder.endEncoding()
        texture.label = "rocket solid"
        solid = texture
    }

    func vapourEncoder(_ pass: GPUPass) -> (any MTLRenderCommandEncoder)? {
        let descriptor = MTLRenderPassDescriptor()
        for (index, texture) in [back, front].enumerated() {
            descriptor.colorAttachments[index].texture = texture
            descriptor.colorAttachments[index].loadAction = .dontCare
            descriptor.colorAttachments[index].storeAction = .store
        }
        return pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor)
    }

    func sceneEncoder(_ pass: GPUPass) -> (any MTLRenderCommandEncoder)? {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = colorMSAA
        descriptor.colorAttachments[0].resolveTexture = scene
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].storeAction = .multisampleResolve
        descriptor.depthAttachment.texture = depthMSAA
        descriptor.depthAttachment.loadAction = .clear
        descriptor.depthAttachment.storeAction = .dontCare
        descriptor.depthAttachment.clearDepth = 1
        return pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor)
    }
}
