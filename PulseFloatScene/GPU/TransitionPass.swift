import Metal
import simd

/// 切換主題時的轉場：舊畫面沿著噪聲前緣碎成粒子、被流場吹散，新畫面從前緣後方浮現。
/// 換配色、材質等小改動只做短交叉淡化。只在主執行緒使用。
@MainActor
final class TransitionPass {
    enum Style {
        /// 粒子溶解（換主題）。
        case particles
        /// 交叉淡化（換配色或材質、「減少動態效果」）。
        case fade

        var duration: Double {
            switch self {
            case .particles: 1.15
            case .fade: 0.32
            }
        }
    }

    private struct Uniforms: BitwiseCopyable {
        /// 寬、高（px）、每 pt 像素數、進度 0...1
        var view: SIMD4<Float>
        /// 欄數、列數、種子、粒子壽命（佔全程比例）
        var grid: SIMD4<Float>
        /// 鼓點、強度、行進方向 x、y
        var motion: SIMD4<Float>
    }

    /// 粒子格數上限（極大的視窗會把格子放大）。
    private static let maxCells: Float = 46_000
    private let context: GPUContext
    private let glow: GlowPass
    private var glowSource: (any MTLTexture)?

    init(context: GPUContext) {
        self.context = context
        glow = GlowPass(context: context)
    }

    /// 把 from → to 的過渡畫進 target。progress 0...1；seed 0...1 決定方向與噪聲。
    func encode(_ commandBuffer: any MTLCommandBuffer, from: any MTLTexture, to: any MTLTexture, target: any MTLTexture,
                style: Style, progress: Float, scale: Float, seed: Float, kick: Float, amount: Float) {
        let p = min(1, max(0, progress))
        let width = Float(target.width), height = Float(target.height)
        // 2.25 pt 一格；太大的畫面放大格子以維持粒子數上限。
        var cell = 2.25 * scale
        cell = max(cell, (width * height / Self.maxCells).squareRoot())
        let columns = max(1, (width / cell).rounded(.up)), rows = max(1, (height / cell).rounded(.up))
        // 沿對角線方向掃過，每次的方向由 seed 決定（以水平為主，配合長條視窗）。
        let angle = (seed - 0.5) * 1.2 + (seed * 7).truncatingRemainder(dividingBy: 1).rounded() * .pi
        var uniforms = Uniforms(view: SIMD4(width, height, scale, style == .fade ? p * p * (3 - 2 * p) : p),
                                grid: SIMD4(columns, rows, seed, 0.62),
                                motion: SIMD4(kick, amount, cos(angle), sin(angle)))
        let pass = GPUPass(context: context, commandBuffer: commandBuffer, target: target, scale: scale)
        let name = style == .fade ? "transition_fade" : "transition_reveal"
        pass.fullscreen(context.renderPipeline(Self.source, fragment: name, format: target.pixelFormat), label: "transition") { encoder in
            encoder.setFragmentTexture(from, index: 0)
            encoder.setFragmentTexture(to, index: 1)
            encoder.setUniforms(uniforms, index: 0, vertex: false)
        }
        guard style == .particles, p > 0, p < 1 else { return }
        drawParticles(pass, from: from, target: target, uniforms: uniforms, count: Int(columns * rows), clear: false)
        let glowWidth = max(1, target.width / 2), glowHeight = max(1, target.height / 2)
        if glowSource?.width != glowWidth || glowSource?.height != glowHeight {
            glowSource = context.texture(width: glowWidth, height: glowHeight, format: .rgba16Float, label: "transition glow")
        }
        guard let glowSource else { return }
        uniforms.view.w = p
        drawParticles(pass, from: from, target: glowSource, uniforms: uniforms, count: Int(columns * rows), clear: true)
        if let blurred = glow.blur(glowSource, commandBuffer: commandBuffer, levels: 4, spread: 0.55) {
            // haze 接近 1：光暈是「蓋上去」而不是「加上去」，密集明亮的畫面（點陣、直條）不會疊成一片白，淺色桌布上也看得見。
            glow.composite(blurred, over: target, commandBuffer: commandBuffer, intensity: 0.5 * sin(.pi * p) * (0.6 + 0.4 * amount), haze: 0.9)
        }
    }

    private func drawParticles(_ pass: GPUPass, from: any MTLTexture, target: any MTLTexture, uniforms: Uniforms, count: Int, clear: Bool) {
        guard let pipeline = context.renderPipeline(Self.source, vertex: "transition_particle_vertex", fragment: "transition_particle_fragment",
                                                    format: target.pixelFormat, blend: .premultiplied),
              let encoder = pass.encoder(to: target, clear: clear, label: "transition particles") else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexTexture(from, index: 0)
        encoder.setUniforms(uniforms, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
        encoder.endEncoding()
    }

    static let source = GPUShader("""
    struct TransitionUniforms { float4 view, grid, motion; };

    // 每個位置離開的時刻 0…1：方向掃描＋噪聲，邊緣不會是一條直線。
    inline float departure(float2 uv, constant TransitionUniforms &u) {
        float aspect = u.view.x / u.view.y;
        float2 q = uv - 0.5;
        float2 dir = u.motion.zw;
        float sweep = dot(q, dir) / (abs(dir.x) + abs(dir.y)) + 0.5;
        float n = fbm(float2(uv.x * aspect, uv.y) * 3.2 + u.grid.z * 37.0, 3) * 1.15;
        return saturate(sweep * 0.72 + n * 0.42 - 0.08);
    }
    inline float front(constant TransitionUniforms &u) { return u.view.w * (1.0 + u.grid.w); }
    // 加亮但不爆成白色：本來就亮的顏色只加到頂，其餘的能量拿去加彩度；不透明度跟著提高，淺色桌布上才不會只是變白。
    inline float4 heated(float4 c, float gain) {
        float k = min(gain, max(1.0, 1.05 / max(max(c.r, max(c.g, c.b)), 1e-3)));
        float3 rgb = c.rgb * k;
        rgb = max(mix(float3(dot(rgb, float3(0.299, 0.587, 0.114))), rgb, 1.0 + 0.55 * saturate(gain - k)), 0.0);
        return float4(rgb, max(min(1.0, c.a * k), 0.92 * max(rgb.r, max(rgb.g, rgb.b)) * step(1.001, gain)));
    }

    fragment float4 transition_fade(FullscreenOut in [[stage_in]], texture2d<float> a [[texture(0)]], texture2d<float> b [[texture(1)]],
                                    constant TransitionUniforms &u [[buffer(0)]]) {
        return mix(a.sample(linearClamp, in.uv), b.sample(linearClamp, in.uv), u.view.w);
    }

    fragment float4 transition_reveal(FullscreenOut in [[stage_in]], texture2d<float> a [[texture(0)]], texture2d<float> b [[texture(1)]],
                                      constant TransitionUniforms &u [[buffer(0)]]) {
        // 以粒子格為單位決定離開時刻，與粒子完全對齊，不會重疊也不會有縫。
        float2 cell = (floor(in.uv * u.grid.xy) + 0.5) / u.grid.xy;
        float f = front(u);
        float leaving = f - departure(cell, u);
        float smooth_ = f - departure(in.uv, u);
        float4 old = a.sample(linearClamp, in.uv) * (leaving > 0 ? 0.0 : 1.0);
        float reveal = smoothstep(0.04, 0.42, smooth_);
        // 新畫面浮現時從前緣方向輕微滑入。
        float2 shift = -u.motion.zw * (1 - reveal) * 0.018;
        float4 fresh = b.sample(linearZero, in.uv + shift) * reveal;
        float edge = exp(-abs(smooth_ - 0.10) * 26.0) * step(0.001, u.view.w) * smoothstep(1.0, 0.8, u.view.w);
        float4 c = old + fresh * (1 - old.a);
        return heated(c, 1.0 + 0.9 * edge);
    }

    struct ParticleOut { float4 position [[position]]; float2 local; float4 color [[flat]]; };
    vertex ParticleOut transition_particle_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], texture2d<float> a [[texture(0)]],
                                                  constant TransitionUniforms &u [[buffer(0)]]) {
        ParticleOut out;
        out.position = float4(-4, -4, 0, 1);
        out.local = 0; out.color = 0;
        uint columns = uint(u.grid.x);
        float2 cell = float2(iid % columns, iid / columns) + 0.5;
        float2 uv = cell / u.grid.xy;
        float t = (front(u) - departure(uv, u)) / u.grid.w;
        if (t <= 0 || t >= 1) return out;
        float4 c = a.sample(linearClamp, uv, level(0));
        if (max(c.a, max(c.r, max(c.g, c.b))) < 0.03) return out;
        float2 rnd = hash22(cell + u.grid.z * 91.0);
        float aspect = u.view.x / u.view.y;
        float2 q = float2(uv.x * aspect, uv.y);
        float ease = t * t * (2.2 - 1.2 * t);
        // 先被前緣推開，再順著流場飄散、微微上升。
        float2 flow = curl(q * 2.6 + u.grid.z * 19.0, t * 0.7 + rnd.x * 0.35);
        float2 offset = u.motion.zw * (0.10 + 0.22 * rnd.y) + flow * (0.10 + 0.10 * rnd.x) + float2(0, -0.12 * rnd.x);
        offset *= ease * (0.75 + 0.35 * u.motion.y) * (1 + 0.5 * u.motion.x);
        float2 p = uv * u.view.xy + offset * u.view.y;
        float size = 0.5 * u.view.x / u.grid.x * mix(1.05, 0.35 + 0.8 * rnd.y, smoothstep(0.0, 0.35, t));
        float2 corner = float2(vid & 1, vid >> 1) * 2 - 1;
        p += corner * (size + 0.75);
        out.position = float4(p / u.view.xy * float2(2, -2) + float2(-1, 1), 0, 1);
        out.local = corner * (size + 0.75) / size;
        float fade = 1 - smoothstep(0.35, 1.0, t);
        float heat = exp(-t * 7.0);
        float4 hot = heated(c, 1 + 1.1 * heat);
        out.color = float4(hot.rgb, max(hot.a * (1 - 0.4 * smoothstep(0.1, 0.6, t)), 0.92 * max(hot.r, max(hot.g, hot.b)))) * fade;
        return out;
    }
    fragment float4 transition_particle_fragment(ParticleOut in [[stage_in]]) {
        // 一開始是方格（拼成原圖），飛散後變圓。
        float r = length(in.local);
        return in.color * (1 - smoothstep(0.85, 1.25, r));
    }
    """)
}
