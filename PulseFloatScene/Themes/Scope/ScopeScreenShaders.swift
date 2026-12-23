/// 示波器的磷光、刻度與玻璃；接在 `ScopeShaders` 的電子束後面。
enum ScopeScreenShaders {
    static let text = """

    // MARK: 磷光。r、g 是波形的快、慢磷光，b、a 是 XY 圖形的。
    fragment float4 scope_phosphor(FullscreenOut in [[stage_in]], constant ScopeUniforms &u [[buffer(0)]],
                                   texture2d<float> beam [[texture(0)]], texture2d<float> old [[texture(1)]]) {
        uint2 at = uint2(in.position.xy);
        float2 hit = beam.read(at).rg;
        // 慢磷光很快就飽和：過曝的地方留下的餘暉不會糊成一團。
        float2 soaked = hit / (1 + 0.55 * hit) * u.decay.z;
        if (u.decay.w > 0.5) return float4(hit.r, soaked.r, hit.g, soaked.g);
        float4 before = max(old.read(at) - 0.0006, 0.0);
        float2 fast = max(before.rb * u.decay.x, hit);
        float2 slow = before.ga * u.decay.y + soaked * (1 - u.decay.y);
        return float4(fast.r, slow.r, fast.g, slow.g);
    }

    inline float hair(float d, float width) { d /= width; return exp(-d * d); }

    fragment float4 scope_screen(FullscreenOut in [[stage_in]], constant ScopeUniforms &u [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]],
                                 const device float4 *bands [[buffer(2)]], texture2d<float> phosphor [[texture(0)]], texture2d<float> glow [[texture(1)]]) {
        float2 px = in.position.xy, size = u.view.xy;
        float pt = u.view.z, U = u.view.w, detail = u.count.w;
        float inset = min(1.5 * pt, 0.03 * size.y);
        float corner = min(14.0 * pt, 0.2 * size.y);
        float d = sdBox(px - size * 0.5, size * 0.5 - inset, corner);
        float shape = saturate(0.5 - d);
        if (shape <= 0) return 0;

        float4 p = phosphor.sample(linearClamp, in.uv), g = glow.sample(linearClamp, in.uv);
        float3 near = u.fastA.rgb * (g.r + 0.4 * g.g) + u.fastB.rgb * (g.b + 0.4 * g.a);
        float3 light = u.fastA.rgb * p.r + u.slowA.rgb * p.g + u.fastB.rgb * p.b + u.slowB.rgb * p.a;
        light *= 1.25;
        // 光暈：只有過曝的地方才寬。
        light += (u.slowA.rgb * 0.55 + u.fastA.rgb * 0.45) * (g.r * 0.30 + g.g * 0.10) + (u.slowB.rgb * 0.55 + u.fastB.rgb * 0.45) * (g.b * 0.30 + g.a * 0.10);

        // 刻度：和影像一起彎曲、一起被磁場推歪，並被附近的光束照亮。
        float2 q = flatten(px - magnet(px, u) - size * 0.5, U) ;
        float cell = U * 0.46;
        float2 line = abs(q - cell * round(q / cell));
        float width = max(0.55, 0.34 * pt);
        float grid = max(hair(line.x, width), hair(line.y, width)) * 0.55;
        if (detail > 0.5) {
            float2 tick = abs(q - cell * 0.2 * round(q / (cell * 0.2)));
            float reach = 2.6 * pt;
            grid = max(grid, hair(tick.x, width) * smoothstep(reach + 0.5, reach - 0.5, abs(q.y)));
            grid = max(grid, hair(tick.y, width) * smoothstep(reach + 0.5, reach - 0.5, abs(q.x)));
            grid = max(grid, max(hair(q.x, width), hair(q.y, width)) * 0.85);
        }
        float2 v = (px - size * 0.5) / (size * 0.5);
        float vignette = 1 - 0.55 * smoothstep(0.35, 1.5, dot(v * v, float2(0.75, 0.75)));
        float3 etched = mix(u.slowA.rgb, float3(luma(u.slowA.rgb)), 0.25);
        light += etched * grid * vignette * (0.34 - 0.18 * u.sweep.w) + near * grid * 0.6;

        // 頻段標記：底部一排極小的刻線，左低右高。
        float count = u.count.z;
        float left = 14 * pt, room = size.x - 2 * left;
        float lane = (px.x - left) / room * count;
        if (lane > 0 && lane < count) {
            uint index = uint(lane);
            float value = bands[index / 4][index % 4];
            float base = size.y - max(8.0 * pt, 0.05 * size.y);
            float dx = (fract(lane) - 0.5) * room / count;
            float tall = 1.6 * pt + value * 0.25 * U;
            float half_ = 0.55 * pt;
            float body = saturate(half_ + 0.5 - abs(dx)) * saturate(base - px.y + 0.5) * saturate(px.y - (base - tall) + 0.5);
            float tip = exp(-(dx * dx + (px.y - (base - tall)) * (px.y - (base - tall))) / (2.6 * pt * pt));
            float up = saturate((base - px.y) / max(tall, 1.0));
            float3 tint = mix(u.fastA.rgb, u.slowA.rgb, (float(index) + 0.5) / count);
            light += tint * (body * (0.24 + 0.75 * value * up) + tip * value * 0.9);
        }

        // 玻璃：深色、中央微亮，左上一道柔和的反光，邊緣一圈細細的高光。
        float3 base = u.glass.rgb * vignette * (1 + 0.5 * exp(-dot(v, v) * 1.6));
        if (detail > 1.5) light *= 0.95 + 0.10 * hash21(floor(px));
        light *= 1 - 0.75 * smoothstep(-5.0 * pt, 0.0, d);
        // 壓縮高光時保留色相，過曝的芯才慢慢變白。
        float strong = max(light.r, max(light.g, light.b));
        float3 shown = light / max(strong, 1e-4) * (1 - exp(-strong));
        shown = mix(shown, float3(1), 0.55 * smoothstep(1.2, 5.0, strong));
        float3 c = base + shown * (1 - base);
        float a = max(u.glass.a, max(c.r, max(c.g, c.b)));
        float2 r = float2(px.x - size.x * 0.20, px.y + size.y * 0.02) / U;
        r = turned(-0.10) * r;
        float window = smoothstep(0.16, -0.16, sdBox(r, float2(0.95, 0.34), 0.2)) * smoothstep(0.45, -0.25, r.y);
        float facing = saturate(0.5 - 0.5 * v.y);
        float rim = exp(-(d + 0.9 * pt) * (d + 0.9 * pt) / (0.55 * pt * pt)) * (0.05 + 0.20 * facing * facing);
        float sheen = window * 0.075 + rim;
        c += sheen * (1 - c) * mix(float3(1), u.slowA.rgb, 0.25);
        a = max(a, max(c.r, max(c.g, c.b)));
        return dither(float4(c, a) * shape, px);
    }
    """
}
