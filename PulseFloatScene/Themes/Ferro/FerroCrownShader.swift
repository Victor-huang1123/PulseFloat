/// 爆點王冠的 MSL，接在 `FerroShaders` 的 shading 之後：高度場加上一組可以彎曲的長刺，打光與平常完全相同。
enum FerroCrownShader {
    static let source = """

    // MARK: - 爆點：王冠
    struct FerroHorn { float4 root, bend, screen, tip; };

    inline float horn_width(float t, constant FerroHorn &h) { return h.root.w * (0.42 * (1 - t) * (1 - 0.35 * t) + 0.58 * exp(-7.0 * t)) + 0.0035; }

    // 沿圓弧彎曲的錐體：根部像彗尾一樣張開，往尖端收成針。
    inline float ferro_horn(float3 p, constant FerroHorn &h) {
        float2 q = p.xz - h.root.xy, along = h.bend.xy;
        float radius = h.root.z / h.bend.z, side = q.x * -along.y + q.y * along.x, a = radius - dot(q, along);
        float s = atan2(p.y, a) * radius, off = radius - length(float2(a, p.y));
        float t = saturate(s / h.root.z), over = max(s - h.root.z, 0.0);
        return (length(float3(off, side, over)) - horn_width(t, h)) * 0.80;
    }

    // 畫面上離一段中心線多遠（已扣掉那裡的粗細）；span 是這一段在整根上的範圍。
    inline float horn_reach(float2 p, float2 a, float2 b, float2 span, constant FerroHorn &h) {
        float2 pa = p - a, ba = b - a;
        float k = saturate(dot(pa, ba) / max(dot(ba, ba), 1e-6));
        return length(pa - ba * k) - 1.12 * horn_width(mix(span.x, span.y, max(k - 0.12, 0.0)), h);
    }

    inline float2 ferro_horns(float3 p, uint mask, constant FerroHorn *horns) {
        float2 best = float2(10, 0);
        while (mask != 0) {
            uint i = ctz(mask);
            mask &= mask - 1;
            float d = ferro_horn(p, horns[i]);
            best = float2(smin(best.x, d, 0.018), d < best.x ? float(i) : best.y);
        }
        return best;
    }

    // 池面與長刺的合成距離：根部融進液面。
    inline float ferro_union(float gap, float horn) { return smin(gap * 0.5, horn, 0.055); }

    template <int STEPS, int REFINE, int GRAIN>
    inline bool ferro_crown_march(float3 ro, float3 rd, float t, float limit, uint mask, float2 span, float pool, constant FerroHorn *horns,
                                  texture2d<float> field, texture2d<float> bound, thread float3 &at) {
        float last = t;
        for (int i = 0; i < STEPS; i++) {
            float3 p = ro + rd * t;
            if (t > limit || p.y < -0.005) return false;
            float2 uv = field_uv(p.xz), top = bound.sample(linearClamp, uv).xy;
            float horn = 10, reach = 10, stride;
            if (t < span.x) reach = max(span.x - t, 0.003); else if (t < span.y) reach = horn = ferro_horns(p, mask, horns).x;
            float f = horn;
            if (p.y > top.y + 0.03) stride = max(0.085, (p.y - pool) / -rd.y);
            else {
                float gap = p.y - field.sample(linearClamp, uv, level(0)).x;
                f = ferro_union(gap, horn);
                stride = p.y > top.x ? 0.028 : clamp(gap * 0.2, 0.0022 * GRAIN, min(0.009 * GRAIN, 0.03));
            }
            if (f < 0) {
                float a = last, b = t;
                for (int k = 0; k < REFINE; k++) {
                    float m = 0.5 * (a + b);
                    float3 q = ro + rd * m;
                    if (ferro_union(q.y - field.sample(linearClamp, field_uv(q.xz), level(0)).x, ferro_horns(q, mask, horns).x) < 0) b = m; else a = m;
                }
                at = ro + rd * b;
                return at.y > 0.001;
            }
            last = t;
            t += min(stride, max(reach * 0.9, 0.003 * GRAIN));
        }
        return false;
    }

    template <bool FINE>
    inline float4 ferro_crown(float2 pixel, float2 size, constant GPUAudio &audio, constant FerroUniforms &u, constant FerroHorn *horns,
                              texture2d<float> field, texture2d<float> bound) {
        float2 screen;
        float3 ro, rd = ferro_ray(pixel, size, u, ro, screen);
        uint mask = 0;
        float2 span = float2(10, 0);
        for (uint i = 0; i < uint(u.scene.w); i++) {
            constant FerroHorn &h = horns[i];
            float2 low = min(h.screen.xy, min(h.screen.zw, h.tip.xy)) - 0.13, high = max(h.screen.xy, max(h.screen.zw, h.tip.xy)) + 0.13;
            if (any(screen < low) || any(screen > high)) continue;
            // 根部粗、尖端細；彎曲時折線與圓弧的差距另外留一點。
            float slack = 0.010 + 0.045 * h.root.z * h.bend.z;
            // 根部融進液面的範圍比長刺本身寬。
            float near = min(horn_reach(screen, h.screen.xy, h.screen.zw, float2(0, 0.5), h) - 0.02, horn_reach(screen, h.screen.zw, h.tip.xy, float2(0.5, 1), h));
            if (near < slack) { mask |= 1u << i; span = float2(min(span.x, h.tip.z), max(span.y, h.tip.w)); }
        }
        // 上界要用長刺的高度；沒有長刺的 px 仍從高度場的上界出發。
        float top = mask != 0 ? max(u.frame.z, u.scene.z) : u.frame.z;
        float start = (top + 0.004 - ro.y) / rd.y, end = -ro.y / rd.y + 0.01;
        if (rd.y >= -1e-3 || start < 0) return 0;
        if (mask == 0) return ferro_shade<FINE>(pixel, size, audio, u, field, bound);
        start = max(start, min(span.x, (u.frame.z + 0.004 - ro.y) / rd.y));
        float3 at;
        bool found = FINE ? ferro_crown_march<130, 5, 1>(ro, rd, start, end, mask, span, u.frame.z, horns, field, bound, at)
                          : ferro_crown_march<70, 5, 2>(ro, rd, start, end, mask, span, u.frame.z, horns, field, bound, at);
        if (!found) return 0;

        float4 surface = field.sample(linearClamp, field_uv(at.xz), level(0));
        float2 horn = ferro_horns(at, mask, horns);
        const float e = 0.0016;
        float a = ferro_horns(at + e * float3(1, -1, -1), mask, horns).x, b = ferro_horns(at + e * float3(-1, -1, 1), mask, horns).x;
        float c = ferro_horns(at + e * float3(-1, 1, -1), mask, horns).x, d = ferro_horns(at + e, mask, horns).x;
        float3 slope = float3(a - b - c + d, -a - b + c + d, -a + b - c + d) / (4 * e);
        // 依融合的權重混合兩種法線，根部才會平順地流進液面。
        float pool = (at.y - surface.x) * 0.5, k = 0.055;
        float w = saturate(0.5 + 0.5 * (pool - horn.x) / k);
        float3 n = normalize(mix(float3(-surface.y, 1, -surface.z) * 0.5, slope, w));
        constant FerroHorn &h = horns[uint(horn.y)];
        float up = saturate(at.y / max(h.root.z, 0.05));
        surface.w = mix(surface.w, h.bend.w * smoothstep(0.62, 1.0, up) * 0.35, w);
        // 輪廓光：黑色的王冠靠它從背光裡站出來。
        float rim = saturate(1 + dot(rd, n));
        surface.w += w * 0.30 * rim * rim * rim * smoothstep(0.05, 0.5, up);
        return ferro_light<FINE>(at, n, surface, rd, u, field);
    }

    fragment float4 ferro_crown_high(FullscreenOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]], constant FerroUniforms &u [[buffer(1)]],
                                     constant FerroHorn *horns [[buffer(2)]], texture2d<float> field [[texture(0)]], texture2d<float> bound [[texture(1)]]) {
        return ferro_crown<true>(in.uv * audio.view.xy, audio.view.xy, audio, u, horns, field, bound);
    }
    fragment float4 ferro_crown_low(FullscreenOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]], constant FerroUniforms &u [[buffer(1)]],
                                    constant FerroHorn *horns [[buffer(2)]], texture2d<float> field [[texture(0)]], texture2d<float> bound [[texture(1)]]) {
        return ferro_crown<false>(in.uv * audio.view.xy, audio.view.xy, audio, u, horns, field, bound);
    }
    """
}
