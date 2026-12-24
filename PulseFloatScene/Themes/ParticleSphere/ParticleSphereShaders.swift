/// 粒子球的著色器：形狀與飛行（compute）在另外兩個檔案，這裡把算好的粒子畫出來、合成光與地面。
/// 粒子先不分前後地累加「光 × 覆蓋率」與「覆蓋率」，最後才換算成顏色與透明度：不必排序，再密也不會糊成一片白。
enum ParticleSphereShaders {
    static let source = GPUShader(ParticleSphereShapes.source + ParticleSphereFlight.source + drawing)

    private static let drawing = """
    // MARK: 遮蔽：把粒子當成粗點畫進四分之一解析度的「最近距離」，後面的粒子才知道自己被擋住。
    struct CoverOut { float4 position [[position]]; float size [[point_size]]; float near [[flat]]; };
    vertex CoverOut particle_cover_vertex(uint id [[vertex_id]], const device Mote *motes [[buffer(0)]], constant Sculpture &k [[buffer(1)]]) {
        Mote m = motes[id]; CoverOut o;
        bool skip = m.size <= 0 || m.extra.x > 0.7 || m.kind > 1;
        o.position = skip ? float4(0, 0, -1, 1) : float4(m.clip.xy, 0.5 * m.clip.w, m.clip.w);
        o.size = clamp(m.size * 0.95, 1.6, 6.0);
        o.near = skip ? 0 : 1 / max(m.clip.w, 0.05);
        return o;
    }
    fragment float4 particle_cover_fragment(CoverOut in [[stage_in]]) { return float4(in.near, 0, 0, 1); }

    // MARK: 粒子
    struct MoteOut {
        float4 position [[position]];
        float2 at;                          // 離頭端的 px
        float2 tail [[flat]];
        float3 shape [[flat]];              // 半徑、形狀、星芒強度
        half4 color [[flat]];
    };
    vertex MoteOut particle_vertex(uint corner [[vertex_id]], uint id [[instance_id]], const device Mote *motes [[buffer(0)]],
                                   constant Sculpture &k [[buffer(1)]], texture2d<float> cover [[texture(0)]]) {
        Mote m = motes[id]; MoteOut o;
        o.color = m.color; o.tail = m.tail; o.shape = float3(m.size, m.kind, m.extra.y); o.at = 0;
        if (m.size <= 0) { o.position = float4(0, 0, -1, 1); return o; }
        float run = length(m.tail);
        float2 along = run > 0.5 ? m.tail / run : float2(1, 0), side = float2(-along.y, along.x);
        float reach = m.size * (m.kind == 1 ? 5.0 : 1.0) + 0.8;
        float2 pick = float2(corner & 1, corner >> 1);
        o.at = along * mix(-reach, run + reach, pick.x) + side * mix(-reach, reach, pick.y);
        o.position = float4(m.clip.xy + o.at * float2(2, -2) / k.view.xy * m.clip.w, clamp(m.clip.z, 0.0, m.clip.w), m.clip.w);
        if (k.ground.w > 0 && m.kind < 2 && m.clip.z < m.clip.w * 0.998) {
            float2 uv = m.clip.xy / m.clip.w * float2(0.5, -0.5) + 0.5;
            float front = cover.sample(linearClamp, uv).x, behind = front > 0.01 ? m.clip.w - 1 / front : 0.0;
            float hidden = smoothstep(0.10, 0.50, behind) * k.ground.w * mix(1.0, 0.45, m.extra.x);
            o.color.rgb *= half(1 - 0.80 * hidden); o.color.a *= half(1 - 0.62 * hidden);
        }
        return o;
    }
    fragment half4 particle_fragment(MoteOut in [[stage_in]]) {
        float r = in.shape.x, run2 = dot(in.tail, in.tail);
        if (in.shape.y > 1.5) {
            // 失焦的光點：平的圓，邊緣稍亮。
            float d = length(in.at) / r;
            return in.color * half(smoothstep(1.0, 0.70, d) * (0.75 + 0.25 * smoothstep(0.4, 0.8, d)));
        }
        float h = run2 > 0.25 ? saturate(dot(in.at, in.tail) / run2) : 0.0, d = length(in.at - in.tail * h);
        float shape = saturate(r - d + 0.5) * (0.62 + 0.38 * saturate(1 - d / r));
        shape *= 1 - h * h * 0.85;
        if (in.shape.y > 0.5) {
            float2 a = abs(in.at) / r; float cross = exp(-a.x * 3.2) * exp(-a.y * 0.75) + exp(-a.y * 3.2) * exp(-a.x * 0.75);
            shape = max(shape, cross * 0.9 * smoothstep(5.0, 3.0, max(a.x, a.y)));
        }
        return in.color * half(shape);
    }

    // MARK: 合成
    inline float3 hue_of(float4 sum) { return sum.rgb / max(sum.a, 1e-4); }

    fragment float4 particle_bright(FullscreenOut in [[stage_in]], constant Sculpture &k [[buffer(0)]], texture2d<float> sum [[texture(0)]]) {
        float4 e = sum.sample(linearZero, in.uv);
        float3 c = hue_of(e) * (1 - exp(-1.25 * e.a));
        float m = max(c.r, max(c.g, c.b));
        return float4(c * (0.10 + 1.5 * smoothstep(0.55, 1.20, m)), 1);
    }

    struct Resolve {
        float4 flare;   // 中心 px x、y、亮度、橫向光芒
        float4 ring;    // 衝擊波半徑（pt）、寬（pt）、亮度、扁平程度
        float4 mix;     // 光暈亮度、爆點時邊緣的暗角 0…1、有沒有地面、縮圖
    };

    fragment float4 particle_resolve(FullscreenOut in [[stage_in]], constant Sculpture &k [[buffer(0)]], constant Resolve &r [[buffer(1)]],
                                     texture2d<float> sum [[texture(0)]], texture2d<float> glow [[texture(1)]], texture2d<float> mirror [[texture(2)]]) {
        float2 px = in.position.xy, pt = px / k.view.z;
        float4 e = sum.read(uint2(px));
        float cover = 1 - exp(-1.25 * e.a);
        // 實心的材質：每顆珠子有自己的暗邊，疊得密的地方才整片受光，淺色桌布上白瓷也有輪廓。
        float cloud = k.film.x >= 0 ? k.film.y * smoothstep(1.75, 1.35, k.film.x) : 0.0, bead = smoothstep(0.75, 0.95, k.make.z) * (1 - 0.85 * cloud);
        float3 body = mix(hue_of(e), mix(k.shade.rgb, hue_of(e), 0.55 + 0.45 * cover), bead) * cover;
        float3 light = glow.sample(linearZero, in.uv).rgb * r.mix.x;

        // 核心的光：小而亮的點，加上一道橫的光芒。
        float2 off = (px - r.flare.xy) / k.view.z / (k.view.y / k.view.z / 155);
        if (r.flare.z > 0) {
            float d = length(off);
            float point = exp(-d * d / 22) * 1.6 + exp(-d / 9) * 0.55 + exp(-d / 34) * 0.16;
            float beam = exp(-abs(off.y) / 1.3) * exp(-abs(off.x) / 58) * r.flare.w + exp(-abs(off.x) / 1.0) * exp(-abs(off.y) / 15) * r.flare.w * 0.5;
            light += (mix(palette3(k.tint, 0.35), k.hot.rgb, 0.35 + 0.65 * exp(-d / 12)) * (point + beam)) * r.flare.z;
        }
        if (r.ring.z > 0) {
            float d = length(off * float2(1, r.ring.w)), gap = (d - r.ring.x) / r.ring.y;
            float wall = exp(-gap * gap) + 0.35 * exp(-max(0.0, -gap) * 0.35) * step(gap, 0.0) * smoothstep(-9.0, 0.0, gap);
            light += mix(palette3(k.tint, 0.5 + 0.5 * off.x / 201), k.hot.rgb, 0.35) * wall * r.ring.z;
        }
        light = 1 - exp(-light);
        float3 c = body + light * (1 - 0.45 * cover);
        // 過亮的地方往熱色而不是往白色走：淺色桌布上白芯等於挖空。
        float m = max(c.r, max(c.g, c.b));
        if (m > 0.82) { float t = 0.82 + 0.18 * (1 - exp(-(m - 0.82) / 0.30)); c = mix(c * (t / m), mix(k.hot.rgb, float3(1), 0.25) * t, saturate((m - 1.05) * 0.35)); }
        m = max(c.r, max(c.g, c.b));
        float a = saturate(max(m, cover * mix(m, 1.0, k.make.z)));

        if (r.mix.z > 0) {
            // 雕塑模式的黑鏡地面：從鏡頭射到地面的那一點，中央亮、往外淡掉。
            float2 ndc = float2(in.uv.x * 2 - 1, 1 - in.uv.y * 2);
            float3 ray = k.forward.xyz + k.right.xyz * k.right.w * ndc.x + k.up.xyz * k.up.w * ndc.y;
            float t = (k.ground.x - k.eye.y) / min(ray.y, -1e-3);
            float3 at = k.eye.xyz + ray * t;
            float disc = ray.y < -1e-3 ? smoothstep(2.46, 2.36, length(at.xz)) : 0.0;
            float3 seen = 1 - exp(-mirror.sample(linearZero, in.uv).rgb * 1.5);
            float pool = exp(-dot(at.xz, at.xz) * 0.42), lip = exp(-pow((length(at.xz) - 2.34) / 0.035, 2.0));
            float3 floor_c = (mix(k.shade.rgb, float3(0.03, 0.035, 0.05), 0.72) * 0.55 + palette3(k.tint, 0.35) * pool * (0.05 + 0.13 * k.beat.x + 0.05 * k.beat.y)) * disc + seen * disc * 0.85 + palette3(k.tint, in.uv.x) * lip * 0.30;
            float floor_a = max(0.86 * disc, max(floor_c.r, max(floor_c.g, floor_c.b)));
            c += floor_c * (1 - a); a += floor_a * (1 - a);
        }
        float edge = r.mix.w > 0 ? 1.0 : edge_mask(pt, k.view.xy / k.view.z, 12.0);
        if (r.mix.y > 0) {
            // 碎片滿到鏡頭外：四周慢慢暗下去，不會被視窗切成一個框。
            float2 q = abs(in.uv * 2 - 1); q *= q; q *= q;
            edge *= mix(1.0, smoothstep(1.02, 0.42, pow(q.x + q.y, 0.25)), r.mix.y);
        }
        return dither(float4(c, a) * edge, px);
    }
    """
}
