import Metal
import PulseFloatCore
import simd

/// 真正的光暈：把發光來源逐級縮小再逐級放大相加（每級 13-tap 降採樣＋3×3 tent 升採樣），
/// 最後疊回輸出。只在主執行緒使用；貼圖在尺寸不變時重複使用。
@MainActor
public final class GlowPass {
    private let context: GPUContext
    private var chain: [any MTLTexture] = []
    private var key = SIMD3<Int>(0, 0, 0)

    public init(context: GPUContext) { self.context = context }

    /// 對 source（premultiplied 的發光色，建議 `.rgba16Float`、半解析度）做光暈，回傳與 source 同尺寸的結果。
    /// - Parameters:
    ///   - levels: 級數 2...7；越多光暈越寬。
    ///   - spread: 0...1；越大越偏向寬而柔的光。
    ///   - threshold: 亮度門檻；0 表示全部都發光（來源已經只有發光物時用 0）。
    public func blur(_ source: any MTLTexture, commandBuffer: any MTLCommandBuffer, levels: Int = 5, spread: Float = 0.65,
                     threshold: Float = 0) -> (any MTLTexture)? {
        let wanted = min(7, max(2, levels))
        if key != SIMD3(source.width, source.height, wanted) {
            key = SIMD3(source.width, source.height, wanted)
            chain.removeAll()
            var width = source.width, height = source.height
            var index = 0
            while index < wanted {
                guard let texture = context.texture(width: width, height: height, format: .rgba16Float, label: "glow \(index)") else { return nil }
                chain.append(texture)
                guard width > 4 && height > 4 else { break }
                width = max(1, width / 2)
                height = max(1, height / 2)
                index += 1
            }
        }
        guard chain.count > 1,
              let down = context.renderPipeline(Self.source, fragment: "glow_down", format: .rgba16Float),
              let up = context.renderPipeline(Self.source, fragment: "glow_up", format: .rgba16Float, blend: .additive) else { return nil }
        // chain[0] 最後放結果；先從 source 往下縮到 chain[1…]。
        var level = 1
        while level < chain.count {
            let input = level == 1 ? source : chain[level - 1]
            draw(commandBuffer, down, from: input, to: chain[level], clear: true, params: SIMD4(level == 1 ? threshold : 0, 0, 0, 0))
            level += 1
        }
        level = chain.count - 2
        let weight = 0.35 + 0.65 * min(1, max(0, spread))
        while level >= 0 {
            // 加到上一級的降採樣結果上；最頂層從透明開始。
            draw(commandBuffer, up, from: chain[level + 1], to: chain[level], clear: level == 0, params: SIMD4(weight, 0, 0, 0))
            level -= 1
        }
        return chain[0]
    }

    /// 放掉光暈的中間貼圖；下一次 `blur` 會重新配置。
    public func releaseTextures() {
        chain.removeAll()
        key = SIMD3(0, 0, 0)
    }

    /// 把光暈疊到 target 現有的內容上。haze 是光暈自帶的 alpha 比例：0 是純加法光，
    /// 0.3...0.6 讓它在淺色桌布上看得見。edge 大於 0 時光暈在視窗邊緣（14 pt 圓角）內側 edge pt 內淡出，不會被切成矩形；scale 是每 pt 的像素數。
    public func composite(_ glow: any MTLTexture, over target: any MTLTexture, commandBuffer: any MTLCommandBuffer,
                          intensity: Float, haze: Float = 0.45, edge: Float = 0, scale: Float = 2) {
        guard intensity > 0, let pipeline = context.renderPipeline(Self.source, fragment: "glow_composite", format: target.pixelFormat,
                                                                   blend: .premultiplied) else { return }
        draw(commandBuffer, pipeline, from: glow, to: target, clear: false, params: SIMD4(intensity, haze, edge, scale))
    }

    private func draw(_ commandBuffer: any MTLCommandBuffer, _ pipeline: any MTLRenderPipelineState, from source: any MTLTexture,
                      to target: any MTLTexture, clear: Bool, params: SIMD4<Float>) {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = target
        descriptor.colorAttachments[0].loadAction = clear ? .clear : .load
        descriptor.colorAttachments[0].storeAction = .store
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = "glow"
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(source, index: 0)
        encoder.setUniforms(params, index: 0, vertex: false)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    static let source = GPUShader("""
    fragment float4 glow_down(FullscreenOut in [[stage_in]], texture2d<float> src [[texture(0)]], constant float4 &p [[buffer(0)]]) {
        float2 t = 1.0 / float2(src.get_width(), src.get_height());
        float4 c = src.sample(linearZero, in.uv) * 0.125;
        c += (src.sample(linearZero, in.uv + t * float2(-1, -1)) + src.sample(linearZero, in.uv + t * float2(1, -1))
            + src.sample(linearZero, in.uv + t * float2(-1, 1)) + src.sample(linearZero, in.uv + t * float2(1, 1))) * 0.125;
        c += (src.sample(linearZero, in.uv + t * float2(-2, 0)) + src.sample(linearZero, in.uv + t * float2(2, 0))
            + src.sample(linearZero, in.uv + t * float2(0, -2)) + src.sample(linearZero, in.uv + t * float2(0, 2))) * 0.0625;
        c += (src.sample(linearZero, in.uv + t * float2(-2, -2)) + src.sample(linearZero, in.uv + t * float2(2, -2))
            + src.sample(linearZero, in.uv + t * float2(-2, 2)) + src.sample(linearZero, in.uv + t * float2(2, 2))) * 0.03125;
        if (p.x > 0) {
            float m = max(c.r, max(c.g, c.b));
            c *= smoothstep(p.x, p.x + 0.25, m);
        }
        return min(max(c, 0.0), 32.0);
    }
    fragment float4 glow_up(FullscreenOut in [[stage_in]], texture2d<float> src [[texture(0)]], constant float4 &p [[buffer(0)]]) {
        float2 t = 1.0 / float2(src.get_width(), src.get_height());
        float4 c = src.sample(linearZero, in.uv) * 4.0;
        c += (src.sample(linearZero, in.uv + t * float2(-1, 0)) + src.sample(linearZero, in.uv + t * float2(1, 0))
            + src.sample(linearZero, in.uv + t * float2(0, -1)) + src.sample(linearZero, in.uv + t * float2(0, 1))) * 2.0;
        c += src.sample(linearZero, in.uv + t * float2(-1, -1)) + src.sample(linearZero, in.uv + t * float2(1, -1))
           + src.sample(linearZero, in.uv + t * float2(-1, 1)) + src.sample(linearZero, in.uv + t * float2(1, 1));
        return c / 16.0 * p.x;
    }
    fragment float4 glow_composite(FullscreenOut in [[stage_in]], texture2d<float> src [[texture(0)]], constant float4 &p [[buffer(0)]]) {
        float3 c = src.sample(linearZero, in.uv).rgb * p.x;
        c = 1.0 - exp(-c * 1.15);
        float a = saturate(max(c.r, max(c.g, c.b))) * p.y;
        float2 at = in.position.xy / p.w;
        float mask = p.z > 0 ? edge_mask(at, at / max(in.uv, 1e-5), p.z) : 1.0;
        return dither(float4(c, a) * mask, in.position.xy);
    }
    """)
}
