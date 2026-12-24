import Metal
import PulseFloatCore
import simd

/// 「軌道」的爆點：張力時一圈小行星沿著收緊的軌道往發紅的太陽墜；爆點時太陽炸開，震波沿著軌道面往外跑，
/// 每顆行星沿弧線被甩回自己的軌道、拖著長長的彗尾，震波經過的地方軌道重新畫出來。
/// 全部由 `drop.age`、`drop.strength` 與濾過的張力算出來，沒有會卡住的狀態；張力 0 而且沒有爆點時完全不畫。
struct OrbitDrop: Sendable {
    /// 濾過的張力 0...1；爆點後約 0.1 秒內放掉。
    private(set) var tension: Float = 0
    /// 衛星被拉向太陽的程度；放掉得比較慢，看得到它飛回去。
    private(set) var pull: Float = 0
    /// 爆點那一刻的張力：震波還沒到的地方仍然收著。
    private var held: Float = 0
    private var burst = BeatPulse()
    private var phase: Float = 0

    /// 震波前緣的半徑（視窗寬為 1）與走到半徑 radius 要多久。
    private static func front(_ age: Float) -> Float { 1.5 * (1 - exp(-age / 0.42)) }
    private static func arrival(_ radius: Float) -> Float { -0.42 * log(max(0.05, 1 - radius / 1.5)) }

    var isActive: Bool { tension > 0 || burst.strength > 0 }
    var isAtRest: Bool { tension == 0 && pull == 0 && burst.strength == 0 }

    mutating func update(_ beat: BeatField) {
        if beat.dropHit != nil { held = max(tension, 0.35) }
        burst = beat.drop
        let released: Float = burst.strength > 0 ? 0.035 : 0.50
        tension = approach(tension, beat.tension, dt: beat.dt, attack: 0.40, release: released, snap: 4e-3)
        pull = approach(pull, beat.tension, dt: beat.dt, attack: 0.45, release: burst.strength > 0 ? 0.20 : 0.50, snap: 4e-3)
        phase = Float(beat.angle(0.16))
    }

    /// 0...1 的爆發包絡：attack 秒升到頂、from 到 to 秒收掉。
    private func envelope(_ attack: Float, _ from: Float, _ to: Float) -> Float {
        guard burst.strength > 0 else { return 0 }
        return burst.strength * simd_smoothstep(0, attack, burst.age) * (1 - simd_smoothstep(from, to, burst.age))
    }

    /// 日出量的加成：張力時地平線的白光退去，爆點時整片地面被照亮。
    func sunrise(_ value: Float, amount: Float) -> Float {
        guard isActive else { return value }
        return max(0.03, value * (1 - 0.75 * tension)) + 0.75 * min(1.2, amount) * envelope(0.05, 0.25, 2.0)
    }

    /// 頻段高度的倍率；reach 是到日出點的水平距離（視窗寬為 1）。
    func beamScale(reach: Float, amount: Float) -> Float {
        guard isActive else { return 1 }
        guard burst.strength > 0 else { return 1 - tension * (0.30 + 0.35 * min(1, reach)) }
        let since = burst.age - Self.arrival(reach)
        let tight = held * (0.30 + 0.35 * min(1, reach)) * (1 - simd_smoothstep(-0.05, 0.10, since))
        let x = (since - 0.10) / 0.11
        return 1 - tight + 0.34 * min(1.2, amount) * burst.strength * exp(-x * x)
    }

    /// 巨大的太陽：中心離地平線的高度、半徑（pt）、熱度（0 暗紅、1 白熱）、不透明度。
    func star(unit: Float, amount: Float) -> SIMD4<Float> {
        guard isActive else { return .zero }
        let ember = simd_smoothstep(0, 0.25, tension) * (6 + 17 * tension)
        let flash = envelope(0.05, 0.10, 0.9), body = envelope(0.05, 0.9, 2.2)
        let radius = max(ember, (15 * body + 17 * flash) * (0.8 + 0.2 * amount))
        let heat = burst.strength > 0 ? simd_smoothstep(0, 0.05, burst.age) : 0
        return SIMD4(radius * unit * (0.22 + 0.25 * heat * body), radius * unit, heat, max(simd_smoothstep(0, 0.2, tension), min(1, body * 1.6)))
    }

    /// 光芒的長度與亮度、經過秒數、亂數種子、天空與光束讓出的程度。
    func rays(amount: Float) -> SIMD4<Float> {
        guard isActive else { return .zero }
        return SIMD4(envelope(0.16, 0.5, 2.1) * min(1.25, 0.5 + 0.5 * amount), burst.age, burst.seed, min(0.6, 0.5 * tension + 0.38 * envelope(0.12, 0.9, 2.0)))
    }

    func uniforms(_ base: OrbitUniforms, size: SIMD2<Float>, sun: SIMD2<Float>, amount: Float) -> OrbitDropUniforms {
        // 每次爆點的傾角、旋向不同；張力期間用下一次還不知道的種子，所以固定一組。
        let seed = burst.strength > 0 ? burst.seed : 0.62
        let tilt: Float = burst.strength > 0 ? 0.16 * (seed - 0.45) : 0.03
        return OrbitDropUniforms(
            audio: base.audio, ink0: base.ink0, ink1: base.ink1, ink2: base.ink2, deep: base.deep, planet: base.planet,
            sun: SIMD4(sun.x, sun.y, cos(tilt), sin(tilt)),
            time: SIMD4(burst.age, min(1, burst.strength) * min(1.25, 0.45 + 0.55 * amount), tension, phase),
            look: SIMD4(0.335 * size.y / 155 * 402 / max(1, size.x), seed > 0.4 ? 1 : -1, seed, base.sun.w))
    }
}

/// 與 MSL 的 `OrbitDropUniforms` 相同（全部是 float4）。
struct OrbitDropUniforms: BitwiseCopyable {
    var audio: GPUAudio
    var ink0, ink1, ink2, deep: SIMD4<Float>
    /// 行星圓心 xy、半徑、地平線頂點 y（pt）。
    var planet: SIMD4<Float>
    /// 太陽中心 xy（pt）、軌道面傾角的 cos、sin。
    var sun: SIMD4<Float>
    /// 經過秒數、爆發強度、張力、張力期間的公轉相位。
    var time: SIMD4<Float>
    /// 軌道的扁率、旋向、種子、尺寸單位。
    var look: SIMD4<Float>
}

/// 接在 `OrbitShaders` 後面的 MSL：同一份 library，第一次爆點不必等編譯。
enum OrbitDropShaders {
    static let worlds = 12
    static let segments = 48

    static let source = """

    struct OrbitDropUniforms {
        GPUAudio audio;
        float4 ink[3];
        float4 deep;
        float4 planet, sun, time, look;
    };

    // 第 k 條軌道的半長軸（pt）；最外面一條橫跨整個視窗。
    inline float world_axis(constant OrbitDropUniforms &u, float k) {
        return u.audio.view.x / u.audio.view.z * (0.105 + 0.60 * pow(k / 7.0, 1.12));
    }
    // 第 k 顆行星的軌道：前八顆一人一條，其餘走在外側軌道之間（只在爆發時出現）。
    inline float world_lane(float k) { return k < 8 ? k : k - 5.5; }
    // 靠近太陽的一端被照成金色；中性配色仍是灰階。
    inline float3 world_warm(constant OrbitDropUniforms &u) { return mix(float3(1.0, 0.60, 0.28), float3(0.85), u.ink[0].w); }
    // 張力時所有軌道一起收緊。
    inline float world_squeeze(constant OrbitDropUniforms &u) { return mix(0.95, 0.20, smoothstep(0.0, 1.0, u.time.z)); }
    // 軌道面上的極座標 → 畫面（pt）。角度從右邊起、往上為正。
    inline float2 world_place(constant OrbitDropUniforms &u, float radius, float angle) {
        float2 e = float2(cos(angle), -sin(angle) * u.look.x) * radius;
        return u.sun.xy + float2(e.x * u.sun.z - e.y * u.sun.w, e.x * u.sun.w + e.y * u.sun.z);
    }
    // 爆發後落腳的角度：在視窗裡、地平線以上均勻散開。
    inline float world_home(constant OrbitDropUniforms &u, float k) {
        float width = u.audio.view.x / u.audio.view.z, a = world_axis(u, world_lane(k));
        float first = acos(clamp((width * 0.93 - u.sun.x) / a, -0.2, 0.93)) + 0.10;
        float last = PI - acos(clamp((u.sun.x - width * 0.06) / a, 0.0, 0.97)) - 0.10;
        return mix(first, max(first + 0.2, last), fract(k * 0.618034 + (k < 8 ? 0.0 : 0.12) + u.look.z * 3.7));
    }
    // 飛行進度：0 在太陽裡、1 到達軌道，之後沿軌道慢慢走。tail 是彗尾末端：先留在太陽裡，再追上來。
    inline float world_head(float t) { return t <= 0 ? 0 : 1 - exp(-t / 0.27) + 0.13 * t; }
    inline float world_path(constant OrbitDropUniforms &u, float k, float v) {
        float t = max(u.time.x - 0.016 * fmod(k * 5.0, 12.0), 0.0), head = world_head(t);
        return mix(head * smoothstep(0.45, 2.05, t) * 0.97, head, v);
    }
    // 沿著彗尾 v（0 末端、1 頭）的位置。mode 0 是爆發、1 是張力期間的公轉。
    inline float2 world_at(constant OrbitDropUniforms &u, float k, float v, float mode) {
        float a = world_axis(u, world_lane(k)), way = u.look.y;
        if (mode > 0.5) {
            float T = u.time.z, speed = 1 + floor((7 - k) * 0.5);
            float angle = k * 2.399 + way * (u.time.w * speed + 7 * T * T);
            return world_place(u, a * world_squeeze(u) * (1 - 0.10 * T * v), angle - way * (1 - v) * (0.25 + 1.1 * T));
        }
        float q = world_path(u, k, v), rest = max(1 - q, 0.0);
        return world_place(u, a * (1 - rest * rest), world_home(u, k) - way * (1.55 - 0.05 * k) * (1 - q));
    }
    inline float world_light(constant OrbitDropUniforms &u, float mode) {
        return mode > 0.5 ? smoothstep(0.03, 0.30, u.time.z) : saturate(u.time.y * 1.5) * smoothstep(0.0, 0.05, u.time.x);
    }
    // 行星本體擋住地平線以下的一切。
    inline float world_sky(constant OrbitDropUniforms &u, float2 p) { return smoothstep(-0.6, 0.6, length(p - u.planet.xy) - u.planet.z); }

    struct WorldOut {
        float4 position [[position]];
        float2 at;                       // 沿尾巴 0…1 與橫向；行星是 -1…1 的方塊
        float2 p;                        // pt
        float2 sunward;                  // 往太陽的方向
        float3 trait [[flat]];           // 編號、mode、半徑
    };
    inline float4 world_clip(constant OrbitDropUniforms &u, float2 p) {
        float2 n = p * u.audio.view.z / u.audio.view.xy;
        return float4(n.x * 2 - 1, 1 - n.y * 2, 0, 1);
    }

    vertex WorldOut world_tail_vertex(uint id [[vertex_id]], uint instance [[instance_id]], constant OrbitDropUniforms &u [[buffer(0)]]) {
        float k = float(instance % 12), mode = instance >= 12 ? 1.0 : 0.0;
        float v = float(id / 2) / 48.0, side = id % 2 == 0 ? -1.0 : 1.0;
        // 頭部收成圓頭，包住行星。
        float cap = sqrt(saturate((1 - v) / 0.085));
        float2 p = world_at(u, k, v, mode), d = world_at(u, k, min(v + 0.01, 1.0), mode) - world_at(u, k, max(v - 0.01, 0.0), mode);
        float2 normal = length(d) > 1e-5 ? normalize(float2(-d.y, d.x)) : float2(0, 1);
        float wide = u.look.w * (mode > 0.5 ? 0.8 + 1.8 * v : 1.6 + 7.5 * pow(v, 1.3) * (0.75 + 0.5 * hash11(k + 3.0))) * mix(0.15, 1.0, cap);
        if (mode < 0.5) wide *= (1 - 0.65 * smoothstep(1.0, 1.8, u.time.x)) * min(1.0, 0.35 + 0.16 * k);   // 內圈彎得急，窄一點才不會折疊
        WorldOut out;
        out.p = p + normal * side * wide;
        out.position = world_light(u, mode) > 0 && (mode < 0.5 || k < 8) ? world_clip(u, out.p) : float4(2, 2, 0, 1);
        out.at = float2(v, side);
        out.sunward = 0;
        out.trait = float3(k, mode, wide);
        return out;
    }

    // 彗尾：頭白、往後是配色，中間一道亮絲、兩側是散開的塵埃。
    fragment float4 world_tail_fragment(WorldOut in [[stage_in]], constant OrbitDropUniforms &u [[buffer(0)]]) {
        float k = in.trait.x, mode = in.trait.y, v = in.at.x, x = in.at.y;
        float light = world_light(u, mode) * world_sky(u, in.p);
        if (light <= 0) discard_fragment();
        float fade = mode > 0.5 ? 1 : 1 - smoothstep(1.25, 1.95, u.time.x);
        float3 hue = palette3(u.ink, fract(k * 0.382 + 0.1)), pale = palette3(u.audio.color, fract(k * 0.382 + 0.1));
        if (mode > 0.5) {
            float glow = bell(x * 2.2) * v * v * light * 0.9;
            return pigment(mix(mix(hue, pale, 0.4), world_warm(u), 0.25 + 0.45 * u.time.z), glow, u.ink[0].w);
        }
        float strand = 0.55 + 0.9 * vnoise(float2(x * 3.2 + k * 9.0, v * 5.0 - u.time.x * 2.0));
        float dust = bell(x * 1.9) * pow(v, 1.1) * strand * 0.85, core = bell(x * (7.0 - 2.5 * v)) * (0.25 + 0.75 * v);
        float glow = (dust + core) * light * fade;
        float3 rgb = mix(mix(hue, pale, 0.35 + 0.4 * v), float3(1), 0.55 * core * v * v);
        // 離太陽越近越金黃；火光隨時間退去。
        float near = exp(-length(in.p - u.sun.xy) / (u.audio.view.x / u.audio.view.z * 0.17)) * (1 - smoothstep(0.7, 1.7, u.time.x));
        rgb = mix(rgb, world_warm(u), 0.9 * near);
        float4 c = pigment(rgb, glow, u.ink[0].w);
        return float4(c.rgb * (1 + 1.2 * core * v * v * v), c.a);
    }

    vertex WorldOut world_vertex(uint id [[vertex_id]], uint instance [[instance_id]], constant OrbitDropUniforms &u [[buffer(0)]]) {
        float k = float(instance % 12), mode = instance >= 12 ? 1.0 : 0.0;
        float2 corner = float2(id % 2 == 0 ? -1 : 1, id / 2 == 0 ? -1 : 1);
        float2 p = world_at(u, k, 1, mode);
        float grown = mode > 0.5 ? smoothstep(0.03, 0.4, u.time.z) * mix(1.0, 0.72, u.time.z)
                                 : smoothstep(0.0, 0.22, u.time.x) * (1 - smoothstep(1.6 + 0.025 * k, 2.0 + 0.025 * k, u.time.x));
        float r = u.look.w * (1.9 + 2.2 * hash11(k * 7.3 + 1.0) + (k == 4 ? 2.0 : 0.0)) * grown;
        WorldOut out;
        out.at = corner * 2.6;
        out.p = p + corner * 2.6 * r;
        out.position = world_light(u, mode) > 0 && (mode < 0.5 || k < 8) && r > 0.05 ? world_clip(u, out.p) : float4(2, 2, 0, 1);
        out.sunward = normalize(u.sun.xy - p + 1e-4);
        out.trait = float3(k, mode, r);
        return out;
    }

    // 行星：面向太陽的一側亮、背側是深色的夜面；第五顆有環。
    fragment float4 world_fragment(WorldOut in [[stage_in]], constant OrbitDropUniforms &u [[buffer(0)]]) {
        float k = in.trait.x, r = max(in.trait.z, 1e-3), aa = 0.75 / (r * u.audio.view.z);
        float2 q = in.at;
        float light = world_light(u, in.trait.y) * world_sky(u, in.p), d = length(q);
        float nz = sqrt(max(1 - d * d, 0.0));
        float3 hue = palette3(u.ink, fract(k * 0.382 + 0.1)), pale = mix(palette3(u.audio.color, fract(k * 0.382 + 0.1)), float3(1), 0.35);
        float lit = smoothstep(-0.15, 0.85, dot(float3(q, nz), normalize(float3(in.sunward, 0.35))));
        float2 across = float2(q.x * 0.94 + q.y * 0.34, q.y * 0.94 - q.x * 0.34);
        float bands = 0.82 + 0.18 * sin(across.y * 9.0 + k * 2.0);
        float3 body = mix(u.deep.rgb * 1.2 + hue * 0.22, mix(hue, pale, 0.35 + 0.65 * lit) * bands * 1.1, lit) + pale * pow(1 - nz, 3.0) * 0.35;
        float disc = 1 - smoothstep(1 - aa, 1 + aa, d);
        float4 c = pigment(pale, 0.42 * exp(-max(d - 1, 0.0) * 2.6) * (1 - smoothstep(1.8, 2.6, d)), u.ink[0].w);
        c = over(c, float4(body * disc, disc));
        if (k == 4) {
            float f = length(float2(across.x, across.y * 3.4)), ring = smoothstep(1.32, 1.42, f) * (1 - smoothstep(2.05, 2.15, f)) * (1 - 0.6 * bell((f - 1.78) * 18));
            ring *= across.y > 0 ? 1 : 1 - disc;
            c = over(c, float4(pale, 1) * ring * 0.85);
        }
        return c * light;
    }

    // 軌道與震波：同一個軌道面上的橢圓。
    fragment float4 world_rings(FullscreenOut in [[stage_in]], constant OrbitDropUniforms &u [[buffer(0)]]) {
        float2 size = u.audio.view.xy / u.audio.view.z, p = in.uv * size;
        float open = world_sky(u, p);
        if (open <= 0) discard_fragment();
        float2 q = p - u.sun.xy;
        q = float2(q.x * u.sun.z + q.y * u.sun.w, q.y * u.sun.z - q.x * u.sun.w);
        float2 flat_ = float2(q.x, q.y / u.look.x);
        float f = max(length(flat_), 1e-3), unit = u.look.w;
        // 軌道面上走 1 pt，畫面上走幾 pt。
        float slope = 1 / max(length(float2(q.x, q.y / (u.look.x * u.look.x))) / f, 1e-4);
        float angle = atan2(-flat_.y, flat_.x), hair = 0.42 + 0.3 / u.audio.view.z;
        float4 c = 0;
        float T = u.time.z, t = u.time.x, D = u.time.y;
        if (T > 0) {
            float squeeze = world_squeeze(u);
            for (int k = 0; k < 8; k++) {
                float line = bell((f - world_axis(u, float(k)) * squeeze) * slope / hair) * smoothstep(0.02, 0.35, T) * (0.34 + 0.20 * T);
                c = over(c, pigment(palette3(u.ink, float(k) / 7.0), line, u.ink[0].w));
            }
        }
        if (D > 0) {
            float width = size.x, front = 1.5 * (1 - exp(-t / 0.42)) * width, away = 1 - smoothstep(1.55, 2.3, t);
            for (int k = 0; k < 8; k++) {
                float a = world_axis(u, float(k)), since = t + 0.42 * log(max(1 - a / (1.5 * width), 0.05));
                if (since <= 0) continue;
                // 震波經過時從一側畫到另一側。
                float turn = u.look.y > 0 ? angle : PI - angle;
                float drawn = 1 - smoothstep(0.0, 0.5, turn - (since / 0.38) * (PI + 0.6));
                float line = bell((f - a) * slope / (hair * (1 + 1.2 * exp(-since * 5.0)))) * drawn * (0.40 + 0.75 * exp(-since * 3.2)) * away * D;
                c = over(c, pigment(palette3(u.ink, float(k) / 7.0), line, u.ink[0].w));
            }
            // 震波：前緣銳利、身後拖著一片薄光，越遠越淡。
            float x = (f - front) * slope / unit, calm = exp(-t * 2.1) * D * smoothstep(0.0, 0.04, t);
            float edge = bell(x / (1.0 + 2.2 * t)), wake = x < 0 ? exp(x / (9 + 34 * t)) : 0;
            float grain = 0.72 + 0.56 * vnoise(float2(angle * 14, u.look.z * 30));
            c = over(c, pigment(mix(u.audio.color[2].rgb, u.audio.color[1].rgb, 0.4), wake * calm * 0.42 * grain, u.ink[0].w));
            float4 crest = pigment(mix(mix(u.audio.color[0].rgb, world_warm(u), 0.6 * exp(-t * 5.0)), float3(1), 0.35 * calm), edge * saturate(calm * 1.7), u.ink[0].w);
            c = over(c, float4(crest.rgb * (1 + 0.9 * calm), crest.a));
        }
        return c * open;
    }
    """
}
