extension CymaticsShaders {
    /// 金屬板：陽極處理的深色髮絲面、斜邊、桌上的影子，加上沙堆的底、影子與映在板面的光。
    static let plate = """

    constant float SNAP_SPEED = 1.35;
    // 沙子的顏色：由中心往外依配色，加上該頻段的亮度與剛掃過的大鼓。
    inline float3 sand_tint(constant Cymatics &u, constant GPUAudio &a, float2 p) { return palette3(a.color, ring(p, u.view.w) * 1.08 - 0.04); }
    inline float sand_power(constant Cymatics &u, constant GPUAudio &a, float2 p) {
        float t = ring(p, u.view.w), power = 0.62 * smoothstep(0.05, 0.9, band(u, t)) * u.motion.z;
        float radius = length(p);
        for (int i = 0; i < 6; i++) {
            // 波前的速度與 `CymaticsMotion.reach` 相同。
            float4 k = a.kicks[i];
            float behind = 0.34 + 6.5 * k.x - radius;
            if (k.y > 0 && k.x < 0.5) power += k.y * k.y * a.clock.w * 0.85 * smoothstep(-0.10, 0.05, behind) * exp(-max(behind, 0.0) * 0.55 - k.x * 6.5);
            // 小鼓：細紋經過的沙子跟著亮，一圈由板邊往內收。
            float4 s = a.snaps[i];
            if (s.y <= 0 || s.x > 0.42) continue;
            float front = 0.03 + SNAP_SPEED * s.x + plate_edge(p, u.view.w);
            power += s.y * s.y * a.clock.w * 1.3 * exp(-front * front * 110.0 - s.x * 4.5);
        }
        return power;
    }
    // 沙堆表面的法線（由高度圖的斜率）。
    inline float3 heap_normal(texture2d<float> heap, float2 uv, float2 texel, float aspect) {
        float l = heap.sample(linearClamp, uv - float2(texel.x, 0), level(0)).r, r = heap.sample(linearClamp, uv + float2(texel.x, 0), level(0)).r;
        float t = heap.sample(linearClamp, uv - float2(0, texel.y), level(0)).r, b = heap.sample(linearClamp, uv + float2(0, texel.y), level(0)).r;
        float2 slope = float2(sqrt(r) - sqrt(l), sqrt(t) - sqrt(b)) * HEAP / (2.0 * float2(texel.x * aspect, texel.y));
        return normalize(float3(-slope * 2.2, 1));
    }

    // 板面的起伏：駐波、大鼓由中心推出的波、小鼓從板邊往內敲出的一圈細紋。
    inline float2 plate_slope(constant Cymatics &u, constant GPUAudio &a, float2 p, float3 f, float edge) {
        float2 slope = f.yz * 0.030 * u.motion.z * sin(u.motion.w);
        float radius = max(length(p), 1e-3);
        for (int i = 0; i < 6; i++) {
            float4 k = a.kicks[i];
            if (k.y > 0 && k.x < 0.5) {
                float behind = 0.34 + 6.5 * k.x * 0.55 - radius;
                slope += p / radius * k.y * k.y * a.clock.w * 0.42 * sin(behind * 26.0) * exp(-abs(behind) * 4.5 - k.x * 6.0);
            }
            float4 s = a.snaps[i];
            if (s.y > 0 && s.x < 0.42) {
                float behind = 0.03 + SNAP_SPEED * s.x + edge;
                float2 inward = -normalize(p / float2(u.view.w * u.view.w, 1.0) + 1e-5);
                slope += inward * s.y * s.y * a.clock.w * 0.34 * cos(behind * 62.0) * exp(-behind * behind * 80.0 - s.x * 5.0);
            }
        }
        return slope;
    }

    // 爆點那一擊：一道大波由中央推到板邊，板面在沙子下方盪著。
    inline float2 strike_slope(constant Cymatics &u, float2 p) {
        if (u.drop.z <= 0) return 0;
        float radius = max(length(p), 1e-3), behind = 0.20 + 2.6 * u.drop.y - radius;
        return p / radius * u.drop.z * u.life.y * 0.55 * sin(behind * 21.0) * smoothstep(-0.05, 0.05, behind) * exp(-max(behind, 0.0) * 2.2 - u.drop.y * 1.8);
    }
    // 張力時燈光收到沙丘上，其餘沉進暗處；沙子在空中時板面也暗一些，雕塑才浮得出來。
    inline float strike_dim(constant Cymatics &u, float2 p, float aspect) {
        float pool = exp(-dot(p, p) * 3.2);
        return mix(1.0, 0.22 + 0.55 * pool, u.drop.x) * (1.0 - 0.45 * show_aloft(u));
    }
    // 沙子還在空中，新的節線先在板面上亮起來，等它們落下。
    inline float3 strike_glow(constant Cymatics &u, float3 f, float2 p, float3 tint) {
        float d = f.x / sqrt(dot(f.yz, f.yz) + 0.02);
        float front = smoothstep(0.0, 0.15, 0.10 + 2.6 * u.drop.y - length(p));
        float charge = u.drop.x * u.drop.x * exp(-dot(p, p) * 9.0) * 0.30;
        return tint * (show_aloft(u) * front * (0.55 * exp(-d * d * 5200.0) + 0.16 * exp(-d * d * 420.0)) + charge);
    }

    template <bool DROP> __attribute__((always_inline)) float4 plate_color(FullscreenOut in, constant Cymatics &u, constant GPUAudio &a, texture2d<float> field, texture2d<float> heap) {
        float2 px = in.position.xy;
        float aspect = u.view.w, thick = u.camera.w, pt = u.size.z;
        float2 p = unproject(u, px, 0), low = unproject(u, px, -thick);
        float perPixel = (u.camera.z + p.y * u.camera.y) / u.view.z;
        float edge = plate_edge(p, aspect), under = plate_edge(low, aspect);
        float top = saturate(0.5 - edge / (perPixel * 1.15)), body = max(top, saturate(0.5 - under / (perPixel * 1.15)));
        // 燈是偏暖的白光，帶一點配色。
        float3 key = mix(a.color[1].rgb, float3(1.0, 0.95, 0.88), 0.62);

        // 桌面上的影子：緊貼板底的一圈深，加上往背光處拉開的一大片柔影；在視窗邊緣前淡出。
        float2 ground = unproject(u, px, -thick - 0.03);
        float far = plate_edge(ground - float2(0.022, -0.030), aspect), close = plate_edge(ground - float2(0.004, -0.006), aspect);
        float shadow = 0.36 * (1.0 - smoothstep(-0.06, 0.085, far)) + 0.30 * (1.0 - smoothstep(-0.02, 0.028, close));
        shadow *= edge_mask(px / pt, u.size.xy / pt, 9.0);
        float4 color = float4(0, 0, 0, shadow);
        if (body <= 0) return color;

        // 側面：上緣一線亮，往下沉入陰影。
        float3 anodised = mix(float3(0.060, 0.066, 0.082), a.color[1].rgb * 0.16, 0.45);
        float fall = saturate(edge / (thick * 0.75));
        float sweep = exp(-pow((p.x / aspect + 0.22) * 3.2, 2.0));
        float3 side = anodised * mix(1.5, 0.45, fall) + key * (0.05 + 0.20 * sweep) * exp(-fall * 3.0);

        // 板面
        float2 uv = plate_uv(p, aspect);
        float3 f = field.sample(linearClamp, uv).xyz;
        float2 slope = plate_slope(u, a, p, f, edge);
        if (DROP) slope += strike_slope(u, p);
        float hair = vnoise(float2(p.x * 5.0 + 40.0, p.y * 210.0)) * 0.6 + vnoise(float2(p.x * 13.0, p.y * 460.0 + 90.0)) * 0.4 - 0.5;
        // 髮絲沿 x：反光往垂直方向拉長，成為一道斜斜的光帶；板面一有起伏光帶就跟著彎。
        float at = p.x / aspect + 0.16 * p.y + slope.x * 1.15 + slope.y * 0.75 + hair * 0.020;
        float wide = exp(-pow((at + 0.24) / 0.20, 2.0)), tight = exp(-pow((at + 0.24) / 0.055, 2.0)), back = exp(-pow((at - 0.40) / 0.10, 2.0));
        float raking = 0.5 + 0.5 * dot(p / float2(aspect * 0.5, 0.5), float2(-0.6, 0.5));
        float3 metal = anodised * (0.75 + 1.05 * raking) * (1.0 + hair * 0.42);
        metal += key * (0.095 * wide + 0.085 * tight + 0.050 * back) * (1.0 + hair * 1.1);
        metal += key * dot(slope, normalize(LIGHT.xy)) * 0.62 * (1.0 + hair * 0.5);
        metal = max(metal, anodised * 0.55);
        // 小鼓的波峰掃過板面的一線光
        float crest = 0;
        for (int i = 0; i < 6; i++) {
            float4 s = a.snaps[i];
            float front = 0.03 + SNAP_SPEED * s.x + edge;
            if (s.y > 0) crest += s.y * s.y * exp(-front * front * 900.0 - s.x * 5.5);
        }
        metal += mix(key, a.color[2].rgb, 0.4) * crest * a.clock.w * 0.50 * (1.0 + hair);

        // 沙子的影子與沙光映在金屬上
        float dense = heap.sample(mipClamp, uv, level(0)).g, near = heap.sample(mipClamp, uv, level(3.0)).r, around = heap.sample(mipClamp, uv, level(4.6)).r;
        if (DROP) dense = heap.sample(mipClamp, uv, level(2.6 * show_aloft(u))).g;
        float shade = 0;
        float2 cast = -CAST * float2(1.0 / aspect, -1.0);
        for (int i = 1; i <= 4; i++) {
            float reach = 0.0075 * float(i);
            shade = max(shade, sqrt(heap.sample(linearClamp, uv + cast * reach, level(0)).g) * HEAP * 1.5 - reach * 0.32);
        }
        metal *= (1.0 - 0.72 * smoothstep(0.0, 0.011, shade)) * (1.0 - 0.45 * saturate(dense * 0.9));
        float3 tint = sand_tint(u, a, p);
        float power = sand_power(u, a, p);
        if (DROP) metal = metal * strike_dim(u, p, aspect) + strike_glow(u, f, p, tint);
        metal += tint * (0.08 * near + 0.26 * around) * (0.45 + 1.9 * power);

        // 沙堆的底：顆粒畫在上面；沒有它，縫隙會透出金屬而像一片散點。
        float pile = heap.sample(linearClamp, uv, level(0)).r;
        if (pile > 0.02) {
            float2 texel = 1.0 / float2(heap.get_width(), heap.get_height());
            float3 n = heap_normal(heap, uv, texel, aspect);
            float lit = saturate(dot(n, LIGHT));
            float3 mound = tint * (0.10 + 0.72 * lit * (1.0 + 0.5 * power) + 0.10 * power);
            metal = mix(metal, mound, smoothstep(0.25, 1.1, pile) * 0.92);
        }
        // 斜邊：受光的左後緣最亮，近端只剩一線。
        float2 out = normalize(float2(dfdx(edge), -dfdy(edge)) + 1e-6);
        float rim = smoothstep(-0.020, -0.008, edge), line = smoothstep(-0.0085, -0.004, edge);
        float facing = saturate(dot(out, normalize(LIGHT.xy)) * 0.5 + 0.5);
        metal = mix(metal, anodised * 1.15 + key * (0.05 + 0.34 * facing * facing), rim * 0.75);
        metal += key * line * (0.10 + 0.40 * facing * facing + 0.24 * sweep);

        float3 solid = softClip(mix(side, metal, top));
        float opacity = 0.955 * body;
        return dither(float4(solid * opacity, opacity + shadow * (1.0 - opacity)), px);
    }
    fragment float4 cymatics_plate(FullscreenOut in [[stage_in]], constant Cymatics &u [[buffer(0)]], constant GPUAudio &a [[buffer(1)]],
                                   texture2d<float> field [[texture(0)]], texture2d<float> heap [[texture(1)]]) { return plate_color<false>(in, u, a, field, heap); }
    fragment float4 cymatics_plate_drop(FullscreenOut in [[stage_in]], constant Cymatics &u [[buffer(0)]], constant GPUAudio &a [[buffer(1)]],
                                   texture2d<float> field [[texture(0)]], texture2d<float> heap [[texture(1)]]) { return plate_color<true>(in, u, a, field, heap); }
    """
}
