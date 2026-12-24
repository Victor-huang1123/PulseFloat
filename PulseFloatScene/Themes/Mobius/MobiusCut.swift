import Metal
import PulseFloatCore
import simd

/// 「無限」的爆點：張力時環帶收緊、轉慢，光退到帶子正中央的一條細線；爆點時那道光沿著中線把帶子剪開。
/// 莫比烏斯環沿中線剪開不會斷成兩條，而是變成一條兩倍長、扭轉更多的環：每片鰭片分成兩半，
/// 繞第一圈的是 +側、繞第二圈的是 −側，走完兩圈剛好接回起點。展開後繞著長軸翻一整圈，再合回原來的樣子。
/// 全部由 `drop.age` 與濾過的張力算出，沒有其他狀態。
struct MobiusCut {
    /// 與 MSL 的 `Cut` 相同。
    struct Uniforms: BitwiseCopyable {
        /// 爆點後秒數、強度、張力、整條環繞長軸翻轉的角度。
        var time: SIMD4<Float>
        /// 旋向、種子、展開的幅度、縮圖為 1。
        var look: SIMD4<Float>
    }

    private(set) var tension: Float = 0
    private var burst = BeatPulse()

    var isActive: Bool { tension > 0 || burst.strength > 0 }

    mutating func update(_ beat: BeatField) {
        burst = beat.drop
        tension = approach(tension, beat.tension, dt: beat.dt, attack: 0.40, release: burst.strength > 0 ? 0.09 : 0.50, snap: 4e-3)
    }

    /// 鏡頭擺動的倍率：張力越高轉得越慢；環帶展開時也收斂，不會甩出視窗。
    var sway: Float {
        let wide = burst.strength > 0 ? simd_smoothstep(0, 0.5, burst.age) * (1 - simd_smoothstep(1.5, 2.35, burst.age)) : 0
        return (1 - 0.85 * simd_smoothstep(0, 1, tension)) * (1 - 0.65 * wide)
    }

    /// 剪開的前緣走到哪裡（從最低頻的左端往兩側同時走，0...1 是到對面的右端）。
    private var front: Float { min(1.2, max(0, burst.age - 0.01) / 0.30) }

    func uniforms(amount: Float, small: Bool) -> Uniforms {
        // 0.3 秒後開始翻轉，1.75 秒翻完一整圈，那時環帶正要合起來。
        let x = min(1, max(0, (burst.age - 0.22) / 1.60)), turned = x * x * x * (x * (x * 6 - 15) + 10)
        let way: Float = burst.seed > 0.4 ? 1 : -1
        return Uniforms(time: SIMD4(burst.age, burst.strength, tension, burst.strength > 0 ? way * 2 * .pi * turned : 0),
                        look: SIMD4(way, burst.seed, (0.72 + 0.28 * burst.strength) * (0.88 + 0.12 * min(1.6, amount)), small ? 1 : 0))
    }

    /// 剪開環帶的兩個光點：位置（沿緞帶 0...1）與亮度；也當成點光源照亮附近。
    func sparks() -> (u: SIMD2<Float>, light: Float) {
        guard burst.strength > 0 else { return (.zero, 0) }
        let fade = 1 - simd_smoothstep(0.26, 0.42, burst.age)
        return (SIMD2(0.25 + 0.5 * front, 0.25 - 0.5 * front), 1.3 * burst.strength * fade)
    }
}

/// 剪開的環帶用的 pipeline；第一次有張力或爆點時建立。
@MainActor
final class MobiusCutPipelines {
    let fins, rail, finGlow, railGlow, shadow, ground: any MTLRenderPipelineState

    init?(_ context: GPUContext) {
        func make(_ vertex: String, _ fragment: String?, format: MTLPixelFormat = .bgra8Unorm, samples: Int = 1) -> (any MTLRenderPipelineState)? {
            context.renderPipeline(MobiusShaders.source, vertex: vertex, fragment: fragment, format: format, samples: samples, depth: MobiusPipelines.depthFormat)
        }
        guard let fins = make("strand_vertex", "strand_fragment", samples: MobiusPipelines.samples),
              let rail = make("strand_rail_vertex", "strand_rail_fragment", samples: MobiusPipelines.samples),
              let finGlow = make("strand_vertex", "strand_glow_fragment", format: .rgba16Float),
              let railGlow = make("strand_rail_vertex", "strand_rail_glow_fragment", format: .rgba16Float),
              let shadow = make("strand_depth_vertex", nil),
              let ground = context.renderPipeline(MobiusShaders.source, vertex: "strand_ground_vertex", fragment: "fin_ground_fragment",
                                                  format: .rgba16Float, blend: .additive)
        else { return nil }
        self.fins = fins
        self.rail = rail
        self.finGlow = finGlow
        self.railGlow = railGlow
        self.shadow = shadow
        self.ground = ground
    }
}

/// 接在 `MobiusShaders` 後面的 MSL：同一份材質與光，只有位置不同。
enum MobiusCutShaders {
    static let source = """

    struct Cut { float4 time, look; };
    inline float bell_(float x) { return exp(-x * x); }

    // 沿緞帶 u 處展開的程度：剪開的光從左端往兩側走，走過的地方才張開；最後同樣由左端開始合起來。
    inline float cut_open(constant Cut &c, float u, thread float &since) {
        float far = abs(fract(u + 0.25) - 0.5) * 2;   // 0 在最左端（u = 0.25）、1 在最右端
        since = c.time.y > 0 ? c.time.x - 0.01 - 0.30 * far : -1;
        if (since <= 0) return 0;
        float x = saturate(since / 0.62), y = saturate((c.time.x - 1.50 - 0.18 * far) / 0.62);
        // 彈開時衝過頭一點再回來。
        float open = 1 - exp(-5.2 * x) * cos(5.6 * x) * (1 - x);
        return open * (1 - y * y * y * (y * (y * 6 - 15) + 10));
    }

    inline float3 rolled(float3 p, constant Cut &c) {
        float s = sin(c.time.w), k = cos(c.time.w);
        return float3(p.x, p.y * k - p.z * s, p.y * s + p.z * k);
    }

    // 小視窗與平常一樣每隔幾片畫一片：instance → 兩倍長的環上的第幾片。
    inline uint strandIndex(uint iid, constant Scene &s) {
        uint count = uint(s.viewport.w), skip = uint(s.offset.w), n = count / skip;
        return iid % n * skip + iid / n * count;
    }

    // 半片鰭片：中心、三個軸、半長；rail 是發光的線所在的位置。
    struct Strand { float3 p, mid, rail, w, n, t, k; float half_, open, since, v; };
    inline Strand strand(uint j, constant Scene &s, constant Cut &c, const device FinFrame *frames, const device FinState *states) {
        uint count = uint(s.viewport.w), i = j % count;
        const device FinFrame &f = frames[i];
        const device FinState &st = states[i];
        float u = f.p.w, side = j < count ? 1.0 : -1.0, T = c.time.z;
        Strand o;
        o.open = cut_open(c, u, o.since);
        o.v = (u + (j < count ? 0.0 : 1.0)) * 0.5;
        float e = o.open, grown = saturate(e);
        // 原本的扭轉角，與展開後的扭轉角：左右兩圈攤平成內外兩道，扭轉集中在中央的交叉處。
        float from = u * PI + 0.35 * sin(u * 2 * TAU), to = PI * smoothstep(0.28, 0.72, u);
        float angle = mix(from, to, grown);
        // 帶子一邊飛一邊像緞帶一樣翻動：沿著兩倍長的環有三個波，頭尾接得起來。
        float flutter = grown * 0.85 * c.look.z * sin(TAU * 3 * o.v - c.look.x * 4.2 * c.time.x + c.look.y * TAU);
        float3 b = f.b.xyz, q = f.q.xyz, t = cross(f.w.xyz, f.n.xyz);
        float3 out_ = b * cos(angle) + q * sin(angle), w = b * cos(angle + flutter) + q * sin(angle + flutter);
        // 傾倒只在合起來時照原本的樣子。
        float lean = st.a.z * (1 - grown);
        w = rotateAbout(w, b, sin(lean), cos(lean));
        out_ = rotateAbout(out_, b, sin(lean), cos(lean));
        float3 n = normalize(cross(t, w));
        float long_ = st.a.x * (1 - 0.42 * T);
        o.half_ = long_ * 0.5 * mix(1.0, 0.82, grown);
        // 彎道內側的那一道少讓一點，兩端才不會擠成一團。
        float inner = smoothstep(-0.4, 2.4, dot(f.k.xyz, out_ * side));
        float spread = (0.165 - 0.045 * cos(u * 2 * TAU)) * c.look.z * (1 - 0.40 * inner);
        float away = mix(o.half_, spread, e);
        // 前後拉開一些：翻到側面時仍是一個張開的環。
        float3 center = f.p.xyz * float3(1 - 0.05 * T - 0.115 * grown, 1 - 0.13 * T - 0.07 * grown, 1 - 0.13 * T + 0.30 * grown) + q * st.a.y * mix(1.0, 0.7, grown);
        o.p = center + out_ * side * away;
        o.rail = center + out_ * side * spread * e;
        o.k = f.k.xyz;
        o.p = rolled(o.p, c); o.rail = rolled(o.rail, c); o.mid = rolled(center, c); o.k = rolled(o.k, c);
        // 翻轉後再收一點、抬高一點：靠近鏡頭的下緣才不會碰到視窗邊緣。
        float squeeze = 1 - 0.17 * grown, raise = 0.035 * grown;
        o.p.y = o.p.y * squeeze + raise; o.rail.y = o.rail.y * squeeze + raise; o.mid.y = o.mid.y * squeeze + raise;
        o.w = rolled(w, c) * side; o.n = rolled(n, c) * side; o.t = rolled(t, c);
        return o;
    }

    struct StrandOut {
        float4 position [[position]];
        float3 p, view, n, local, keyLocal;
        float4 state;
        float3 dims;
        float3 cut;       // 離中線多遠、剪開後經過的秒數、展開程度
        float v;          // 兩倍長的環上的位置 0…1
    };
    struct StrandPoint { float3 p, n, local; float gap, seam; };
    inline StrandPoint strandPoint(FinVertex v, Strand a, const device FinFrame &f, constant Scene &s) {
        float e = saturate(a.open), end = v.shape.x;
        // 還沒張開時兩半合起來就是原本那一片：靠中線的一端是中段的寬度，剪開後才變成圓頭。
        float tip = s.shape.y, wide = s.shape.x;
        float half_ = end > 0.5 ? tip : (end < -0.5 ? mix(wide, tip, e) : mix((wide + tip) * 0.5, wide * 0.86, e));
        float bevel = v.normal.w * min(s.shape.z * 0.55, s.shape.y * 0.35);
        float x = end * (a.half_ - tip) + v.shape.y * (tip - bevel) - (end < -0.5 ? tip * (1 - e) : 0.0);
        float y = v.shape.z * (half_ - bevel);
        float3 across = a.w * x + a.n * y;
        float spread = clamp(1 - dot(a.k, a.p + across - a.mid), 0.34, 1.6);
        StrandPoint o;
        o.p = a.p + across + a.t * (v.shape.w * s.shape.z * s.offset.w * mix(1.0, spread, 0.85));
        float full = a.half_ + x;
        float bow = mix(full / max(2 * a.half_, 1e-3), end, e);
        o.n = normalize(a.w * (v.normal.x * (end < -0.5 ? e : 1.0) + bow * abs(v.normal.z) * 0.50) + a.n * v.normal.y + a.t * v.normal.z);
        o.local = float3(mix(full, x, e), y, v.normal.z);
        o.gap = f.n.w * s.offset.w * spread;
        o.seam = full;
        return o;
    }

    vertex StrandOut strand_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device FinVertex *vertices [[buffer(0)]],
                                   constant Scene &s [[buffer(1)]], const device FinFrame *frames [[buffer(2)]], const device FinState *states [[buffer(3)]],
                                   constant Cut &c [[buffer(4)]]) {
        uint j = strandIndex(iid, s), i = j % uint(s.viewport.w);
        Strand a = strand(j, s, c, frames, states);
        StrandPoint q = strandPoint(vertices[vid], a, frames[i], s);
        const device FinState &st = states[i];
        StrandOut out;
        out.p = q.p;
        out.view = toView(q.p, s);
        out.position = project(out.view, s);
        out.n = toView(q.n, s);
        out.local = q.local;
        out.keyLocal = float3(dot(s.lightDir.xyz, a.w), dot(s.lightDir.xyz, a.n), dot(s.lightDir.xyz, a.t));
        out.state = float4(st.b.x, st.a.w, st.b.y, st.b.z);
        out.dims = float3(a.half_ * mix(2.0, 1.0, saturate(a.open)), q.gap, frames[i].w.w);
        out.cut = float3(q.seam, a.since, a.open);
        out.v = a.v;
        return out;
    }

    vertex StrandOut strand_rail_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant Scene &s [[buffer(1)]],
                                        const device FinFrame *frames [[buffer(2)]], const device FinState *states [[buffer(3)]], constant Cut &c [[buffer(4)]]) {
        uint quad = vid / 6, corner = vid % 6;
        uint2 k = corner == 0 ? uint2(0, 0) : corner == 1 || corner == 3 ? uint2(1, 0) : corner == 2 || corner == 5 ? uint2(0, 1) : uint2(1, 1);
        uint count = uint(s.viewport.w), j = (iid + k.y) % (2 * count), i = j % count;
        Strand a = strand(j, s, c, frames, states);
        float angle = TAU * float(quad + k.x) / 8.0;
        float3 n = rolled(frames[i].b.xyz * cos(angle) + frames[i].q.xyz * sin(angle), c);
        const device FinState &st = states[i];
        StrandOut out;
        out.p = a.rail + n * s.shape.w * (1 + 0.25 * c.time.z) * mix(1.0, 0.72, saturate(a.open));
        out.view = toView(out.p, s);
        out.position = project(out.view, s);
        out.n = toView(n, s);
        out.local = float3(0);
        out.keyLocal = float3(0, 0, 1);
        out.state = float4(st.b.x, st.a.w, st.b.y, st.b.z);
        out.dims = float3(a.half_, frames[i].n.w, frames[i].w.w);
        out.cut = float3(0, a.since, a.open);
        out.v = iid + k.y == 2 * count ? 1.0 : a.v;
        return out;
    }

    inline FinOut finOf(StrandOut in) {
        FinOut o;
        o.position = in.position; o.p = in.p; o.view = in.view; o.n = in.n; o.local = in.local; o.keyLocal = in.keyLocal; o.state = in.state; o.dims = in.dims;
        return o;
    }
    // 中線的光（張力時收成的細線、剪刀經過時的白熱、之後沿著兩倍長的環奔跑的兩道光）。x 是切口、y 是奔跑的光。
    inline float2 seamLight(StrandOut in, constant Cut &c) {
        float T = c.time.z, since = in.cut.y;
        float hot = since > 0 ? (exp(-since * 4.5) * 0.72 + 0.28 * c.time.y) * smoothstep(0.0, 0.02, since) * (1 - smoothstep(1.9, 2.3, c.time.x)) : 0;
        float close = c.time.y > 0 ? bell_((c.time.x - 2.05) / 0.16) * 0.55 : 0;
        float run = 0;
        if (c.time.y > 0) {
            float head = c.look.x * (c.time.x * 0.80), d = fract(c.look.x * (head - in.v) * 2);
            run = exp(-d * 5.0) * smoothstep(0.12, 0.45, c.time.x) * (1 - smoothstep(1.45, 2.05, c.time.x));
        }
        return float2(max(max(hot, T * 0.85), close), run) * float2(1, c.time.y);
    }

    fragment float4 strand_fragment(StrandOut in [[stage_in]], constant Scene &s [[buffer(1)]], depth2d<float> shadowMap [[texture(0)]],
                                    constant Cut &c [[buffer(4)]]) {
        float T = c.time.z;
        float2 seam = seamLight(in, c);
        FinOut f = finOf(in);
        f.state *= 1 - 0.75 * T;
        // 奔跑的光點亮整片，就像平常的脈衝。
        f.state.y = max(f.state.y, seam.y * 0.95);
        float3 color = shadeFin(f, s, shadowMap);
        // 張力時光從鰭片的兩端退向中線。
        float off = abs(in.cut.x) / max(in.dims.x, 0.03);
        color *= 1 - T * mix(0.28, 0.72, smoothstep(0.0, 0.9, off));
        float near = exp(-abs(in.cut.x) / 0.020) * seam.x;
        float3 charge = pulseColor(s);
        color = mix(color, charge * 1.15 + 0.25 * near, saturate(near * 1.05));
        return dither(float4(softClip(toSRGB(color)), 1), in.position.xy);
    }
    fragment float4 strand_rail_fragment(StrandOut in [[stage_in]], constant Scene &s [[buffer(1)]], constant Cut &c [[buffer(4)]]) {
        FinOut f = finOf(in);
        float2 seam = seamLight(in, c);
        f.state.y = max(f.state.y, max(seam.x, seam.y));
        float3 color = shadeRail(f, s);
        color = mix(color, mix(pulseColor(s) * 1.5, float3(1.2), 0.35), saturate(seam.x));
        return float4(softClip(toSRGB(color)), 1);
    }
    fragment float4 strand_glow_fragment(StrandOut in [[stage_in]], constant Scene &s [[buffer(1)]], constant Cut &c [[buffer(4)]]) {
        float2 seam = seamLight(in, c);
        FinOut f = finOf(in);
        f.state *= 1 - 0.75 * c.time.z;
        f.state.y = max(f.state.y, seam.y * 0.8);
        float4 light = finGlow(f, s);
        light.rgb += toSRGB(glowColor(s, in.dims.z)) * exp(-abs(in.cut.x) / 0.022) * seam.x * 0.9 * s.pulse.w;
        return light;
    }
    fragment float4 strand_rail_glow_fragment(StrandOut in [[stage_in]], constant Scene &s [[buffer(1)]], constant Cut &c [[buffer(4)]]) {
        float2 seam = seamLight(in, c);
        return float4(toSRGB(glowColor(s, in.dims.z)) * saturate(in.state.y + in.state.z * 0.7 + seam.y + 1.6 * seam.x) * s.pulse.w, 1);
    }

    vertex DepthOut strand_depth_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device FinVertex *vertices [[buffer(0)]],
                                        constant Scene &s [[buffer(1)]], const device FinFrame *frames [[buffer(2)]], const device FinState *states [[buffer(3)]],
                                        constant Cut &c [[buffer(4)]]) {
        uint j = strandIndex(iid, s);
        float3 p = strandPoint(vertices[vid], strand(j, s, c, frames, states), frames[j % uint(s.viewport.w)], s).p / s.lightRight.w;
        DepthOut out;
        out.position = float4(dot(p, s.lightRight.xyz), dot(p, s.lightUp.xyz), 0.5 - 0.5 * dot(p, s.lightDir.xyz), 1);
        return out;
    }
    vertex GroundOut strand_ground_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device FinVertex *vertices [[buffer(0)]],
                                          constant Scene &s [[buffer(1)]], const device FinFrame *frames [[buffer(2)]], const device FinState *states [[buffer(3)]],
                                          constant Cut &c [[buffer(4)]]) {
        uint j = strandIndex(iid, s);
        float3 p = strandPoint(vertices[vid], strand(j, s, c, frames, states), frames[j % uint(s.viewport.w)], s).p;
        return groundShadow(p, s);
    }
    """
}
