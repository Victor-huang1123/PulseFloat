import Metal
import PulseFloatCore
import simd

/// 一次性烘焙的貼圖：可拼接的噪聲與鯨體內的星圖。
@MainActor
struct WhaleTextures {
    let noise: any MTLTexture
    let stars: any MTLTexture

    init?(context: GPUContext, commandBuffer: any MTLCommandBuffer) {
        guard let noise = context.texture(width: 512, height: 512, format: .rgba16Float, mipmapped: true, label: "whale noise"),
              let stars = context.texture(width: 2048, height: 512, format: .rgba8Unorm, mipmapped: true, label: "whale stars") else { return nil }
        self.noise = noise
        self.stars = stars
        for (texture, name) in [(noise, "whale_bake_noise"), (stars, "whale_bake_stars")] {
            let descriptor = MTLRenderPassDescriptor()
            descriptor.colorAttachments[0].texture = texture
            descriptor.colorAttachments[0].loadAction = .dontCare
            descriptor.colorAttachments[0].storeAction = .store
            guard let pipeline = context.renderPipeline(WhaleShaders.source, fragment: name, format: texture.pixelFormat),
                  let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return nil }
            encoder.label = name
            encoder.setRenderPipelineState(pipeline)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        }
        guard let blit = commandBuffer.makeBlitCommandEncoder() else { return nil }
        blit.generateMipmaps(for: noise)
        blit.generateMipmaps(for: stars)
        blit.endEncoding()
    }
}

/// 依視窗大小與畫質配置的中間貼圖。
@MainActor
struct WhaleTargets {
    struct Key: Equatable {
        /// 鯨與場景、雲、光暈三種解析度。
        let full, cloud, half: SIMD2<Int>
        let samples: Int

        @MainActor
        init(_ pass: GPUPass, quality: RenderQuality) {
            let size = SIMD2(pass.width, pass.height), pixels = pass.width * pass.height
            func scaled(_ ratio: Double) -> SIMD2<Int> { SIMD2(max(1, Int(Double(size.x) * ratio)), max(1, Int(Double(size.y) * ratio))) }
            full = scaled(quality == .low && !pass.isThumbnail ? 0.75 : 1)
            // 雲很柔，半解析度就夠；高畫質在平常的視窗大小多畫一點，雲的邊緣才細。
            cloud = scaled(quality == .high ? (pixels <= 450_000 ? 0.75 : 0.5) : (quality == .medium ? 0.5 : 0.36))
            half = scaled(0.5)
            samples = quality == .low ? 1 : 4
        }
    }

    let key: Key
    let whale, depth, front, back, scene, emission: any MTLTexture
    let whaleSamples, depthSamples: (any MTLTexture)?
    let zBuffer: any MTLTexture
    let zState: (any MTLDepthStencilState)?
    var samples: Int { key.samples }

    init?(context: GPUContext, key: Key) {
        func make(_ size: SIMD2<Int>, _ format: MTLPixelFormat, _ label: String, samples: Int = 1) -> (any MTLTexture)? {
            context.texture(width: size.x, height: size.y, format: format, samples: samples, label: label)
        }
        guard let whale = make(key.full, .rgba16Float, "whale color"), let depth = make(key.full, .rg16Float, "whale depth"),
              let front = make(key.cloud, .rgba16Float, "whale cloud front"), let back = make(key.cloud, .rgba16Float, "whale cloud back"),
              let scene = make(key.full, .rgba16Float, "whale scene"), let emission = make(key.half, .rgba16Float, "whale emission"),
              let zBuffer = make(key.full, .depth32Float, "whale z", samples: key.samples) else { return nil }
        self.key = key
        (self.whale, self.depth, self.front, self.back, self.scene, self.emission, self.zBuffer) = (whale, depth, front, back, scene, emission, zBuffer)
        whaleSamples = key.samples > 1 ? make(key.full, .rgba16Float, "whale color samples", samples: key.samples) : nil
        depthSamples = key.samples > 1 ? make(key.full, .rg16Float, "whale depth samples", samples: key.samples) : nil
        let state = MTLDepthStencilDescriptor()
        state.depthCompareFunction = .less
        state.isDepthWriteEnabled = true
        zState = context.device.makeDepthStencilState(descriptor: state)
    }
}
