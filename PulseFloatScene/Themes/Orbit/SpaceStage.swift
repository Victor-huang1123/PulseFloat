import Metal
import PulseFloatCore
import simd

/// 「軌道」與「星圖」共用的電影感輸出：場景先畫進 HDR 貼圖（premultiplied、亮度可以超過 1），
/// 取亮部做 bloom，再一次完成光暈、文字層、高光壓縮、視窗邊緣淡出與抖色。
/// 貼圖只在尺寸或畫質改變時重建。只在主執行緒使用。
@MainActor
final class SpaceStage {
    /// 與 MSL 的 `SpaceGrade` 相同。
    struct Grade: BitwiseCopyable {
        /// 光暈強度、光暈自帶的 alpha 比例、左右邊緣淡出（pt）、上下邊緣淡出（pt）。
        var light: SIMD4<Float>
        /// 寬、高（pt）、文字層透明度、文字層水平漂移（pt）。
        var frame: SIMD4<Float>
    }

    private let context: GPUContext
    private let glow: GlowPass
    private var bright: (any MTLTexture)?
    /// 場景貼圖（rgba16Float、premultiplied）；`prepare` 成功後才有。
    private(set) var scene: (any MTLTexture)?
    /// 場景貼圖每 pt 的像素數（低畫質時比輸出小）。
    private(set) var scale: Float = 2

    init(context: GPUContext) {
        self.context = context
        glow = GlowPass(context: context)
    }

    /// 準備好這一幀的場景貼圖；resolution 是相對輸出的解析度倍率。
    func prepare(_ pass: GPUPass, resolution: Float) -> (any MTLTexture)? {
        let width = max(1, Int((Float(pass.width) * resolution).rounded())), height = max(1, Int((Float(pass.height) * resolution).rounded()))
        scale = pass.scale * Float(width) / Float(max(1, pass.width))
        if scene?.width != width || scene?.height != height {
            scene = context.texture(width: width, height: height, format: .rgba16Float, label: "space scene")
            bright = context.texture(width: max(1, width / 2), height: max(1, height / 2), format: .rgba16Float, label: "space bright")
        }
        return scene
    }

    /// 把場景加上光暈與文字，輸出到 `pass.target`。threshold 以上的亮度才會發光。
    func finish(_ pass: GPUPass, grade: Grade, levels: Int, spread: Float, threshold: Float, labels: (any MTLTexture)?) {
        guard let scene, let bright else { return }
        pass.fullscreen(context.renderPipeline(Self.source, fragment: "space_bright", format: .rgba16Float), to: bright, label: "space bright") {
            $0.setFragmentTexture(scene, index: 0)
            $0.setUniforms(SIMD4<Float>(threshold, 0, 0, 0), index: 0, vertex: false)
        }
        let halo = glow.blur(bright, commandBuffer: pass.commandBuffer, levels: levels, spread: spread) ?? bright
        var grade = grade
        if labels == nil { grade.frame.z = 0 }
        pass.fullscreen(context.renderPipeline(Self.source, fragment: "space_grade"), label: "space grade") {
            $0.setFragmentTexture(scene, index: 0)
            $0.setFragmentTexture(halo, index: 1)
            $0.setFragmentTexture(labels ?? scene, index: 2)
            $0.setUniforms(grade, index: 0, vertex: false)
        }
    }

    private static let source = GPUShader("""
    struct SpaceGrade { float4 light, frame; };

    fragment float4 space_bright(FullscreenOut in [[stage_in]], texture2d<float> scene [[texture(0)]], constant float4 &p [[buffer(0)]]) {
        float3 c = max(scene.sample(linearClamp, in.uv).rgb, 0.0);
        float m = max(c.r, max(c.g, c.b));
        return float4(min(c, 6.0) * smoothstep(p.x, p.x + 0.6, m), 0);
    }

    fragment float4 space_grade(FullscreenOut in [[stage_in]], texture2d<float> scene [[texture(0)]], texture2d<float> halo [[texture(1)]],
                                texture2d<float> labels [[texture(2)]], constant SpaceGrade &g [[buffer(0)]]) {
        float2 size = g.frame.xy, p = in.uv * size;
        float4 c = max(scene.sample(linearClamp, in.uv), 0.0);
        float3 h = 1.0 - exp(-halo.sample(linearClamp, in.uv).rgb * g.light.x);
        float top = max(c.r, max(c.g, c.b));
        // 已經很亮的地方少加一點光暈，亮部才留得住顏色。
        float3 rgb = c.rgb + h * (1.0 - 0.45 * saturate(top));
        float a = 1.0 - (1.0 - saturate(c.a)) * (1.0 - saturate(max(h.r, max(h.g, h.b)) * g.light.y));
        if (g.frame.z > 0) {
            float4 t = labels.sample(linearZero, (p - float2(g.frame.w, 0)) / size) * g.frame.z;
            rgb = t.rgb + rgb * (1 - t.a);
            a = t.a + a * (1 - t.a);
        }
        rgb = softClip(rgb);
        // 視窗四邊與 14 pt 圓角內側柔和淡出，看不出視窗的矩形。
        float2 e = min(p, size - p);
        float corner = -sdBox(p - size * 0.5, size * 0.5, min(14.0, min(size.x, size.y) * 0.5));
        float mask = smoothstep(0.0, g.light.z, e.x) * smoothstep(0.0, g.light.w, e.y) * smoothstep(0.0, g.light.w, corner);
        float4 o = float4(rgb, a) * mask;
        float n = (hash21(in.position.xy) + hash21(in.position.xy + 71.7) - 1.0) / 255.0;
        return max(o + n * step(0.002, max(o.a, max(o.r, max(o.g, o.b)))), 0.0);
    }
    """)
}
