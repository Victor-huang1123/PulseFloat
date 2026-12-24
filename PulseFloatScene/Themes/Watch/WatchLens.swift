import Metal
import PulseFloatCore
import simd

/// 爆炸圖的景深：場景先畫到自己的貼圖，依深度算出每一點的模糊圈，半解析度收集後疊回輸出。
/// 只在爆點中、鏡頭靠近時使用；光圈由 0 打開再收回 0，平常的畫面不經過這裡。
@MainActor
final class WatchLens {
    /// 與 MSL 的 `WatchFocus` 逐位元相同。
    struct Focus: BitwiseCopyable {
        /// 對焦距離、光圈（px）、最大的模糊圈（px）、取樣數。
        var optics: SIMD4<Float>
    }

    /// 場景的 resolve 目標：顏色與深度。
    private(set) var sharp, depth: (any MTLTexture)?
    /// 模糊的零件本身、溢出到輪廓外面的部分。
    private var soft, spill: (any MTLTexture)?
    private let context: GPUContext

    init(context: GPUContext) { self.context = context }

    /// 這一刻的光圈與焦點：先停在擺輪，移到發條盒，再回到擺輪；還不需要景深時為 nil。
    static func focus(age: Float, close: Float, unit: Float, balance: Float, barrel: Float, quality: RenderQuality) -> Focus? {
        let aperture = close * unit * 0.50
        guard aperture > 1 else { return nil }
        let travel = WatchDrop.smooth(0.55, 0.95, age) * (1 - WatchDrop.smooth(1.20, 1.60, age))
        return Focus(optics: SIMD4(balance + (barrel - balance) * travel, aperture, close * unit * 0.125, quality == .high ? 32 : 18))
    }

    /// 尺寸改變時重建貼圖；第一次爆點才配置。
    func prepare(_ pass: GPUPass) -> Bool {
        guard sharp?.width != pass.width || sharp?.height != pass.height else { return soft != nil && spill != nil }
        sharp = context.texture(width: pass.width, height: pass.height, format: .bgra8Unorm, label: "watch sharp")
        depth = context.texture(width: pass.width, height: pass.height, format: WatchPipelines.depthFormat, label: "watch lens depth")
        soft = context.texture(width: max(1, pass.width / 2), height: max(1, pass.height / 2), label: "watch soft")
        spill = context.texture(width: max(1, pass.width / 2), height: max(1, pass.height / 2), label: "watch spill")
        return sharp != nil && depth != nil && soft != nil && spill != nil
    }

    func encode(_ pass: GPUPass, _ pipelines: WatchPipelines, _ focus: Focus) {
        guard let sharp, let depth, let soft, let spill else { return }
        let descriptor = MTLRenderPassDescriptor()
        for (index, texture) in [soft, spill].enumerated() {
            descriptor.colorAttachments[index].texture = texture
            descriptor.colorAttachments[index].loadAction = .dontCare
            descriptor.colorAttachments[index].storeAction = .store
        }
        guard let gather = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        gather.label = "watch lens gather"
        draw(gather, pipelines.gather, [sharp, depth], focus)
        guard let merge = pass.encoder(label: "watch lens merge") else { return }
        draw(merge, pipelines.merge, [sharp, depth, soft, spill], focus)
    }

    private func draw(_ encoder: any MTLRenderCommandEncoder, _ pipeline: any MTLRenderPipelineState, _ textures: [any MTLTexture], _ focus: Focus) {
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTextures(textures, range: 0..<textures.count)
        encoder.setUniforms(focus, index: 0, vertex: false)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    /// 接在 `WatchShaders` 後面。
    nonisolated static let source = """
    struct WatchFocus { float4 optics; };   // 對焦距離、光圈（px）、最大模糊圈（px）、取樣數
    struct WatchBlur { float4 soft [[color(0)]]; float4 spill [[color(1)]]; };
    constexpr sampler depthTap(filter::nearest, address::clamp_to_edge);

    // 深度值 → 到鏡頭的距離；與 watch_project 的 near、far 相同。
    inline float watch_away(float d) { return 12 / max(1 - d * 84 / 96, 1e-4); }
    // 模糊圈的半徑（px）：對焦面前後一小段完全清楚；沒有東西的地方沒有模糊圈。
    inline float watch_circle(float away, constant WatchFocus &f) {
        if (away > 90) return 0;
        return min(max(0.0, abs(f.optics.x - away) / away - 0.045) * f.optics.y, f.optics.z);
    }

    fragment WatchBlur watch_gather_fragment(FullscreenOut in [[stage_in]], texture2d<float> sharp [[texture(0)]], depth2d<float> depth [[texture(1)]],
                                             constant WatchFocus &f [[buffer(0)]]) {
        float2 pixel = 1.0 / float2(sharp.get_width(), sharp.get_height());
        float away = watch_away(depth.sample(depthTap, in.uv)), circle = watch_circle(away, f), reach = max(f.optics.z, 1.0);
        int count = int(f.optics.w);
        float4 here = sharp.sample(linearClamp, in.uv), back = here * 0.05, front = 0, same = 0;
        float backSum = 0.05, frontSum = 0;
        for (int i = 0; i < count; i++) {
            float d = reach * sqrt((float(i) + 0.5) / float(count)), a = float(i) * 2.39996;
            float2 uv = in.uv + float2(cos(a), sin(a)) * d * pixel;
            float4 c = sharp.sample(linearClamp, uv);
            float tapAway = watch_away(depth.sample(depthTap, uv)), tapCircle = watch_circle(tapAway, f);
            // 前面的東西用自己的模糊圈蓋過來；同一層與後面的東西，由這一點的模糊圈看得到多少。
            float isFront = saturate((away - tapAway - 0.2) * 2.5);
            float over = isFront * saturate(tapCircle - d + 0.5) * smoothstep(0.3, 1.0, tapCircle) * min(reach * reach / max(tapCircle * tapCircle, 1.0), float(count));
            // 亮點在焦外散成小小的光斑。
            float under = (1 - isFront) * saturate(circle - d + 0.5) * (1 + 1.5 * pow(luma(c.rgb), 3.0));
            front += c * over; frontSum += over;
            back += c * under; backSum += under;
            if (abs(tapAway - away) < 0.8) same += c * under;
        }
        float4 cover = frontSum > 0 ? front / frontSum * saturate(frontSum / float(count)) : 0;
        bool isSharp = circle < 0.35;
        WatchBlur out;
        out.soft = cover + (isSharp ? here : back / backSum) * (1 - cover.a);
        // 對焦面前方的零件連自己也算進溢出：放大時輪廓內外接得起來，不會夾著一圈細線。
        out.spill = cover + (isSharp || away > f.optics.x ? 0 : same / backSum) * (1 - cover.a);
        return out;
    }

    fragment float4 watch_merge_fragment(FullscreenOut in [[stage_in]], texture2d<float> sharp [[texture(0)]], depth2d<float> depth [[texture(1)]],
                                         texture2d<float> soft [[texture(2)]], texture2d<float> spill [[texture(3)]], constant WatchFocus &f [[buffer(0)]]) {
        uint2 at = uint2(in.position.xy);
        float circle = watch_circle(watch_away(depth.read(at)), f);
        float4 over = spill.sample(linearClamp, in.uv);
        return mix(over + sharp.read(at) * (1 - over.a), soft.sample(linearClamp, in.uv), smoothstep(0.35, 1.6, circle));
    }
    """
}
