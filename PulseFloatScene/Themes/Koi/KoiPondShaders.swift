/// 池子不動的部分，只在尺寸或配色改變時烘焙一次：池底、岸石、睡蓮與焦散網紋。
enum KoiPondShaders {
    static let source = """
    // MARK: 池子的輪廓
    // 內部為正的距離（單位同池子座標）。
    inline float pond_inside(float2 p, float2 world) {
        float2 c = p - world * 0.5;
        float wobble = (vnoise(p * 0.016 + 3.1) - 0.5) * 11 + (vnoise(p * 0.045 + 9.7) - 0.5) * 3.5;
        float2 b = world * 0.5 - 9.0;
        return -sdBox(c, b, min(46.0, min(b.x, b.y) * 0.75)) + wobble - 2.0;
    }

    // MARK: 焦散網紋（可拼接）
    fragment float4 koi_bake_tile(FullscreenOut in [[stage_in]]) {
        const float cells = 5;
        float2 p = in.uv * cells;
        p += 0.20 * float2(sin(in.uv.y * TAU * 2 + 1.0) + 0.5 * sin(in.uv.x * TAU * 3), sin(in.uv.x * TAU * 2 + 2.6) + 0.5 * sin(in.uv.y * TAU * 3 + 0.7));
        float2 i = floor(p), f = fract(p);
        float first = 8, second = 8;
        for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
            float2 o = float2(x, y), cell = fmod(i + o + cells * 2, cells);
            float2 r = o + 0.12 + 0.76 * hash22(cell + 4.7) - f;
            float d = length(r);
            if (d < first) { second = first; first = d; } else { second = min(second, d); }
        }
        float edge = second - first;
        return float4(exp(-edge * 8.5) + 0.16 * exp(-edge * 2.4), 0, 0, 1);
    }

    // MARK: 池底
    struct KoiPebble { float height; float tone; float cell; };
    inline KoiPebble pebble_layer(float2 p, float size, float fill, float seed) {
        p /= size;
        float2 i = floor(p), f = fract(p);
        KoiPebble best = { 0, 0, 0 };
        for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
            float2 o = float2(x, y), h = hash22(i + o + seed);
            float keep = hash21(i + o + seed + 31.0);
            if (keep > fill) continue;
            float turn = h.x * TAU;
            float2 r = o + 0.2 + 0.6 * h - f;
            r = float2(r.x * cos(turn) + r.y * sin(turn), (-r.x * sin(turn) + r.y * cos(turn)) * (1.15 + 0.5 * h.y));
            float d = length(r) / (0.40 + 0.18 * h.y);
            float dome = d < 1 ? sqrt(1 - d * d) : 0;
            if (dome > best.height) { best.height = dome; best.tone = hash21(i + o + seed + 7.7); best.cell = h.x; }
        }
        return best;
    }
    inline float2 pebble_field(float2 p, int layer) {
        KoiPebble b = layer == 0 ? pebble_layer(p, 13, 0.42, 3) : layer == 1 ? pebble_layer(p, 7, 0.75, 17) : pebble_layer(p, 3.6, 0.95, 41);
        return float2(b.height, b.tone);
    }

    struct KoiSolid { float4 shape; };  // x、y、半徑、種子（或缺口方向）

    // rgb 池底的顏色、a 光照得到的程度（浮葉與岸石的影子）。
    fragment float4 koi_bake_bottom(FullscreenOut in [[stage_in]], constant KoiFrame &f [[buffer(0)]],
                                    constant float4 *stones [[buffer(1)]], constant float4 *pads [[buffer(2)]], constant int2 &counts [[buffer(3)]]) {
        float2 p = in.uv * f.world.xy;
        float inside = pond_inside(p, f.world.xy);
        float depth = smoothstep(-2.0, 46.0, inside + (fbm(p * 0.03, 3) - 0.45) * 24);
        float3 sand = mix(f.shallow.rgb, f.stone.rgb, 0.45) * (0.40 + 0.35 * fbm(p * 0.35, 4));
        float3 color = sand;
        const float3 light = normalize(float3(-0.55, -0.70, 0.75));
        for (int layer = 2; layer >= 0; layer--) {
            float2 c = pebble_field(p, layer);
            if (c.x <= 0) {
                // 石頭下緣的接觸陰影。
                float2 near = pebble_field(p + light.xy * (layer == 0 ? 1.6 : 0.8), layer);
                color *= near.x > 0 ? 0.62 : 1.0;
                continue;
            }
            float e = layer == 0 ? 0.5 : layer == 1 ? 0.32 : 0.22, k = layer == 0 ? 3.2 : layer == 1 ? 2.0 : 1.1;
            float hx = pebble_field(p + float2(e, 0), layer).x - c.x, hy = pebble_field(p + float2(0, e), layer).x - c.x;
            float3 n = normalize(float3(-hx / e * k, -hy / e * k, 1));
            float3 body = mix(f.stone.rgb, mix(f.shallow.rgb, f.moss.rgb, step(0.8, c.y)), 0.18 + 0.4 * fract(c.y * 5.3)) * (0.42 + 0.75 * c.y);
            body *= 0.90 + 0.20 * vnoise(p * 1.6 + c.y * 50);
            color = body * (0.30 + 0.85 * saturate(dot(n, light)));
        }
        // 越深越看不清：對比與亮度一起被水吃掉。
        color *= mix(float3(1), f.shallow.rgb * 2.1, 0.72);
        float3 abyss = f.deep.rgb * (0.85 + 0.55 * (1 - in.uv.y) + 0.35 * vnoise(p * 0.018));
        color = mix(color, abyss, 0.12 + 0.74 * depth);
        float shade = 1;
        for (int i = 0; i < counts.y; i++) {
            float4 o = pads[i];
            float d = length((p - o.xy - float2(7, 10)) / o.z);
            shade *= 1 - 0.62 * (1 - smoothstep(0.62, 1.22, d));
        }
        for (int i = 0; i < counts.x; i++) {
            float d = length((p - stones[i].xy - float2(3.5, 5)) / stones[i].z);
            shade *= 1 - 0.7 * (1 - smoothstep(0.8, 1.35, d));
        }
        return dither(float4(color * mix(0.42, 1.0, shade), shade * (1 - 0.35 * depth)), in.position.xy);
    }

    // MARK: 岸石與水面遮罩
    struct KoiShoreOut { float4 stone [[color(0)]]; float4 mask [[color(1)]]; };
    // 石頭的高度場：0 以下在外面。
    inline float stone_height(float2 p, float4 s) {
        float2 r = (p - s.xy) / s.z;
        float turn = s.w * TAU;
        r = float2(r.x * cos(turn) + r.y * sin(turn), (-r.x * sin(turn) + r.y * cos(turn)) * (1.08 + 0.25 * fract(s.w * 7.3)));
        float d = length(r) + (vnoise(r * 2.1 + s.w * 40) - 0.5) * 0.34;
        float dome = 1 - d * d * d;
        // 幾個斜切面，像劈過的石頭而不是卵石。
        float facet = abs(vnoise(r * 1.5 + s.w * 90) - 0.5) + 0.35 * vnoise(r * 5 + s.w * 20) + 0.05 * vnoise(p * 1.1);
        return dome <= 0 ? dome : dome * (0.62 + 0.55 * facet);
    }
    fragment KoiShoreOut koi_bake_shore(FullscreenOut in [[stage_in]], constant KoiFrame &f [[buffer(0)]],
                                        constant float4 *stones [[buffer(1)]], constant int2 &counts [[buffer(3)]]) {
        float2 p = in.uv * f.world.xy;
        const float3 light = normalize(float3(-0.55, -0.70, 0.62));
        float pixel = 1 / max(f.world.z, 0.05);
        float inside = pond_inside(p, f.world.xy);
        float4 out = float4(0);
        float wet = smoothstep(0.0, 3.0, inside), foot = 0;
        for (int i = 0; i < counts.x; i++) {
            float4 s = stones[i];
            if (length(p - s.xy) > s.z * 1.7) continue;
            float h = stone_height(p, s);
            foot = max(foot, smoothstep(-0.55, 0.05, h));
            wet *= 1 - smoothstep(-0.02, 0.05, h);
            float cover = smoothstep(0.0, 1.6 * pixel / s.z * 1.6, h);
            if (cover <= 0) continue;
            float e = 0.7;
            float2 slope = float2(stone_height(p + float2(e, 0), s) - h, stone_height(p + float2(0, e), s) - h) / e * s.z * 0.75;
            float3 n = normalize(float3(-slope, 1));
            float grain = fbm(p * 0.55 + s.w * 60, 4);
            float3 rock = f.stone.rgb * (0.55 + 0.75 * grain);
            float green = smoothstep(0.36, 0.62, fbm(p * 0.13 + s.w * 30, 4) + 0.20 * (n.z - 0.6) + 0.06 * n.x);
            float3 moss = f.moss.rgb * (0.70 + 0.62 * vnoise(p * 1.7)) * (0.75 + 0.5 * vnoise(p * 0.5));
            float3 color = mix(rock, moss, green * 0.86);
            float lit = 0.22 + 0.98 * saturate(dot(n, light));
            color *= lit * mix(float3(1), mix(float3(1), f.gold.rgb, 0.45) * 1.25, saturate(dot(n, light)));
            color += f.sky.rgb * 0.10 * pow(saturate(n.z), 3.0) * (1 - green);
            // 水線：貼水的一圈是濕的、比較暗。
            color *= 0.42 + 0.58 * smoothstep(0.02, 0.24, h);
            out = float4(color * cover, cover) + out * (1 - cover);
        }
        KoiShoreOut result;
        result.stone = out;
        // r 水的不透明度、g 波可以傳到的地方、b 離岸的距離（0…1 = 0…24）、a 岸邊石腳。
        float body = smoothstep(-1.5, 6.5, inside);
        result.mask = float4(body, saturate(wet), saturate(inside / 24.0), foot);
        return result;
    }

    // MARK: 睡蓮
    inline float4 koi_over(float4 top, float4 bottom) { return top + bottom * (1 - top.a); }
    inline float4 pad_paint(float2 p, float4 pad, constant KoiFrame &f, float pixel) {
        float2 r = (p - pad.xy) / pad.z;
        float angle = atan2(r.y, r.x) - pad.w;
        angle -= TAU * floor((angle + PI) / TAU);
        float d = length(r);
        float edge = 1 + 0.025 * sin(angle * 9 + pad.w * 5) + 0.018 * sin(angle * 17);
        float cut = 0.21 - 0.10 * d + 0.03 * sin(d * 9);
        float aa = pixel / pad.z * 1.2;
        float cover = (1 - smoothstep(edge - aa, edge + aa, d)) * max(smoothstep(cut - aa / max(d, 0.1), cut + aa / max(d, 0.1), abs(angle)), 0.0);
        if (cover <= 0) return float4(0);
        float ribs = abs(fract(angle / TAU * 17 + 0.5) - 0.5) * 2;
        float vein = (1 - smoothstep(0.0, 0.16 + 0.10 * (1 - d), 1 - ribs)) * smoothstep(0.03, 0.2, d) * smoothstep(1.02, 0.7, d);
        float lightSide = dot(normalize(r + 1e-4), normalize(float2(-0.6, -0.8)));
        float3 green = f.moss.rgb * float3(0.95, 1.15, 1.0) * (0.80 + 0.35 * fbm(p * 0.22 + pad.w * 9, 3));
        green = mix(green, f.shallow.rgb * 1.1, 0.16);
        float3 color = green * (0.78 + 0.30 * smoothstep(0.0, 1.0, d) * (0.55 + 0.6 * lightSide));
        color = mix(color, green * 1.75 + 0.05, vein * 0.42);
        // 捲起的葉緣接到最後的天光。
        float rim = smoothstep(0.84, 0.985, d / edge);
        color = mix(color, mix(green * 1.5, f.sky.rgb, 0.35), rim * (0.30 + 0.55 * saturate(lightSide)));
        color = mix(color, f.lotus.rgb * 0.42, rim * 0.38 * saturate(-lightSide));
        color *= 0.72 + 0.28 * smoothstep(0.0, 0.14, d);
        return float4(color, 1) * cover;
    }
    inline float4 petal(float2 r, float turn, float reach, float width, float lift, constant KoiFrame &f, float aa) {
        float2 q = float2(r.x * cos(turn) + r.y * sin(turn), -r.x * sin(turn) + r.y * cos(turn));
        float t = q.x / reach;
        if (t < 0 || t > 1.05) return float4(0);
        // 寬在中段、末端收尖。
        float half_ = width * pow(saturate(t), 0.55) * pow(saturate(1 - t), 0.48) * 1.75;
        float cover = smoothstep(-aa, aa, half_ - abs(q.y));
        if (cover <= 0) return float4(0);
        float across = q.y / max(half_, 1e-3);
        float3 color = mix(float3(1.0, 0.95, 0.93), f.lotus.rgb, 0.06 + 0.86 * pow(t, 2.0));
        color *= 0.90 + 0.10 * cos(across * 2.6) - 0.05 * smoothstep(0.75, 1.0, abs(sin(across * 9.0)));
        float side = dot(normalize(float2(cos(turn), sin(turn))), normalize(float2(-0.6, -0.8)));
        color *= (0.70 + 0.36 * lift) * (0.92 + 0.20 * side) * (0.50 + 0.55 * smoothstep(0.05, 0.5, t));
        color = mix(color, f.lotus.rgb * 0.55, 0.45 * smoothstep(0.72, 1.0, abs(across)));
        return float4(color, 1) * cover;
    }
    fragment float4 koi_bake_flora(FullscreenOut in [[stage_in]], constant KoiFrame &f [[buffer(0)]], constant float4 *pads [[buffer(2)]],
                                   constant int2 &counts [[buffer(3)]], constant float4 &bloom [[buffer(4)]]) {
        float2 p = in.uv * f.world.xy;
        float pixel = 1 / max(f.world.z, 0.05);
        float4 out = float4(0);
        for (int i = 0; i < counts.y; i++) {
            if (length(p - pads[i].xy) > pads[i].z * 1.1) continue;
            out = koi_over(pad_paint(p, pads[i], f, pixel), out);
        }
        float2 r = (p - bloom.xy) / bloom.z;
        float d = length(r);
        // 花落在葉上的影子。
        float2 cast = (p - bloom.xy - float2(3.2, 4.6)) / bloom.z;
        out.rgb *= 1 - 0.60 * (1 - smoothstep(0.45, 1.12, length(cast)));
        if (d < 1.2) {
            float aa = pixel / bloom.z;
            for (int ring = 0; ring < 4; ring++) {
                int count = ring == 0 ? 9 : ring == 1 ? 8 : ring == 2 ? 7 : 5;
                float reach = ring == 0 ? 1.06 : ring == 1 ? 0.86 : ring == 2 ? 0.64 : 0.42;
                for (int k = 0; k < count; k++) {
                    float jitter = hash21(float2(k, ring)) - 0.5;
                    float turn = (float(k) + 0.5 * float(ring % 2) + 0.22 * jitter) / float(count) * TAU + bloom.w;
                    out = koi_over(petal(r, turn, reach * (1 + 0.10 * jitter), 0.215 - 0.028 * ring, float(ring) / 3, f, aa * 1.2), out);
                }
            }
            float heart = 1 - smoothstep(0.17 - aa, 0.17 + aa, d);
            float3 seed = f.gold.rgb * (0.85 + 0.4 * smoothstep(0.35, 0.75, vnoise(r * 26)));
            out = koi_over(float4(seed, 1) * heart, out);
        }
        return out;
    }
    """
}
