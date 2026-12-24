/// 祥雲：帶捲紋的雲團先雕成一張法線圖集，再以多層看板疊出雲海；光來自月亮、龍珠、背鰭與雲裡的閃電。
enum DragonCloudShaders {
    static let source = """
    // MARK: 圖集（2 × 2，每格寬高比 1.6）
    inline float3 dragon_puff(int i, float v) { // 圓心與半徑
        float3 h = hash31(float(i) * 7.13 + v * 31.7 + 2.3);
        float t = float(i) / 12.0;
        if (i < 7) { // 底排：大、低
            float x = mix(-0.66, 0.66, float(i) / 6.0) + (h.x - 0.5) * 0.08;
            return float3(x, -0.17 + 0.10 * h.y, 0.17 + 0.07 * h.z - 0.10 * abs(x));
        }
        float x = mix(-0.40, 0.40, (float(i) - 7.0) / 5.0) + (h.x - 0.5) * 0.16;
        return float3(x, 0.02 + 0.20 * h.y * (1 - abs(x)) + 0.02 * t, 0.12 + 0.10 * h.z);
    }
    // x 高度、y 覆蓋、z 捲紋的溝。
    inline float3 dragon_relief(float2 p, float v) {
        float2 warp = (float2(vnoise(p * 5 + v * 9), vnoise(p * 5 + v * 9 + 31)) - 0.5) * 0.045;
        p += warp;
        float best = -1, cover = 0, groove = 0;
        for (int i = 0; i < 13; i++) {
            float3 c = dragon_puff(i, v);
            float2 q = p - c.xy;
            float d = length(q) / c.z;
            cover = max(cover, 1 - smoothstep(0.84, 1.0, d));
            if (d >= 1) continue;
            float lift = (i < 7 ? 0.10 : 0.0) + 0.02 * float((i * 5) % 7);
            float h = lift + c.z * sqrt(1 - d * d);
            if (h <= best) continue;
            best = h;
            // 如意雲頭：由外緣往內捲的一條溝。
            float hand = (i & 1) ? 1.0 : -1.0, a = atan2(q.y, q.x * hand) / TAU;
            float line = abs(fract(a + d * 1.75 + 0.12 * float(i)) - 0.5) * 2;
            groove = smoothstep(0.34, 0.02, line) * smoothstep(0.12, 0.40, d) * smoothstep(1.0, 0.80, d);
            best = h - groove * 0.017 + 0.012 * (vnoise(p * 16 + v * 5) - 0.5);
        }
        return float3(max(best, 0.0), cover, groove);
    }
    fragment float4 dragon_atlas_fragment(FullscreenOut in [[stage_in]]) {
        float2 g = in.uv * 2, tile = floor(min(g, 1.999));
        float2 p = (fract(g) * 2 - 1) * float2(1, -0.625);
        float v = tile.x + tile.y * 2, e = 0.006;
        float3 a = dragon_relief(p, v);
        float2 slope = float2(dragon_relief(p + float2(e, 0), v).x - a.x, dragon_relief(p + float2(0, e), v).x - a.x) / e;
        float2 n = -slope / sqrt(1 + dot(slope, slope));
        // 雲底散成霧，不會有整齊的下緣。
        float mist = fbm(p * float2(4, 6) + v * 13, 4);
        float body = a.y * smoothstep(-0.46, -0.10, p.y + (mist - 0.5) * 0.34);
        body *= smoothstep(1.0, 0.86, abs(p.x)) * smoothstep(0.625, 0.52, abs(p.y));
        return float4(n * 0.5 + 0.5, a.z, body);
    }

    // MARK: 雲團
    struct DragonCloud { float4 place, look, light; }; // xyz 與半寬；look：圖集格、左右翻、不透明度、內部的閃電；light：明暗、軟邊距離、拉高、亂數
    struct DragonCloudOut {
        float4 position [[position]];
        float2 uv, local;
        float3 world;
        float4 look [[flat]], light [[flat]];
        float away;
    };
    vertex DragonCloudOut dragon_cloud_vertex(uint id [[vertex_id]], uint which [[instance_id]], constant DragonScene &s [[buffer(1)]],
                                              constant DragonCloud *clouds [[buffer(4)]]) {
        DragonCloud in = clouds[which];
        float2 q = float2(float(id & 1) * 2 - 1, float(id >> 1) * 2 - 1);
        DragonCloudOut out;
        out.local = q;
        out.world = in.place.xyz + float3(q.x * in.place.w, q.y * in.place.w * 0.625 * in.light.z, 0);
        float2 tile = float2(float(int(in.look.x) & 1), float(int(in.look.x) >> 1));
        out.uv = (tile + float2(q.x * in.look.y, -q.y) * 0.496 + 0.5) * 0.5;
        out.look = in.look;
        out.light = in.light;
        out.position = dragon_project(out.world, s);
        out.away = out.position.w;
        return out;
    }
    inline DragonPixel dragon_cloud(DragonCloudOut in, float fade, constant DragonScene &s, constant float4 *levels, texture2d<float> atlas, depth2d<float> shadow) {
        float2 roll = float2(sin(in.local.y * 3 + s.eye.z + in.light.w * 6), cos(in.local.x * 4 - s.eye.z + in.light.w * 9)) * 0.004 * s.eye.w;
        float4 t = atlas.sample(mipClamp, in.uv + roll);
        float alpha = t.a * in.look.z * fade * dragon_border(in.position.xy, s) * mix(0.45, 1.0, smoothstep(-0.75, 0.05, in.local.y));
        DragonPixel out;
        if (alpha < 0.003) { out.color = 0; out.glow = 0; return out; }
        float2 m = (t.xy * 2 - 1) * float2(in.look.y, 1);
        float3 n = float3(m, sqrt(max(0.05, 1 - dot(m, m))));
        float key = saturate(dot(n, DRAGON_KEY) * 0.75 + 0.25), top = saturate(in.local.y * 0.75 + 0.45);
        float3 moon = (s.cloudHigh.rgb * 0.75 + 0.25) * s.look.x;
        // 暗部是雲自己的顏色，月光只落在每一朵的上緣。
        // 龍的影子落在雲上，身體才有重量。
        key *= mix(0.45, 1.0, dragon_sun(in.world, float3(0), 0.11, s, shadow));
        float lit = saturate(key * key * 1.7 * mix(0.35, 1.0, top) + in.light.x * 0.35);
        float3 c = mix(s.cloudLow.rgb * 0.42, s.cloudHigh.rgb * 1.42, lit) * (0.5 + 0.55 * lit) * (s.look.x * 0.96 + 0.04);
        c *= 1 - 0.38 * t.z;
        // 邊緣薄，月光從後面透過來。
        float thin = saturate(1 - n.z), rim = thin * thin * saturate(m.y * 0.8 + 0.35);
        c += moon * rim * 1.05;
        float3 at = float3(in.world.xy, in.world.z + 0.1);
        float3 toPearl = s.pearl.xyz - at;
        float d2 = dot(toPearl, toPearl);
        c += s.pearlLight.rgb * s.pearlLight.w * (0.20 + 0.95 * saturate(dot(n, toPearl / sqrt(d2 + 1e-3)) * 0.8 + 0.2)) / (1 + 9 * d2) * mix(1.0, 0.6, t.z) * (1 - 0.4 * s.look.y);
        // 背鰭的光由上面照下來。
        float level = dragon_level((in.world.x + 2.45) / 3.9, levels);
        c += s.glow.rgb * level * level * 0.42 * (1 - 0.92 * s.look.y) * saturate(m.y * 0.6 + 0.5) * smoothstep(-1.1, 0.1, in.world.y);
        // 閃電藏在雲的裡面：厚的地方透得少，溝縫亮。
        float vein = in.look.w * (0.12 + 1.35 * smoothstep(0.95, 0.0, length(in.local * float2(1, 1.2) - float2(in.light.w - 0.5, -0.1) * 0.8)));
        float3 bolt = (s.glow.rgb * 0.65 + 0.35) * vein * (0.55 + 0.9 * t.z + 0.5 * thin);
        c += bolt + s.gold.rgb * s.look.z * 0.55 * (0.3 + 0.7 * saturate(m.y + 0.4)) / (1 + 0.8 * d2);
        out.color = dragon_encode(c) * alpha;
        out.glow = float4(bolt * 0.50, 1) * alpha;
        return out;
    }
    fragment DragonPixel dragon_cloud_far_fragment(DragonCloudOut in [[stage_in]], constant DragonScene &s [[buffer(1)]], constant float4 *levels [[buffer(3)]],
                                                   texture2d<float> atlas [[texture(0)]], depth2d<float> shadow [[texture(2)]]) {
        return dragon_cloud(in, 1.0, s, levels, atlas, shadow);
    }
    // 前景的雲：和身體相交的地方依深度淡出，龍像是從雲裡穿過去。
    fragment DragonPixel dragon_cloud_near_fragment(DragonCloudOut in [[stage_in]], constant DragonScene &s [[buffer(1)]], constant float4 *levels [[buffer(3)]],
                                                    texture2d<float> atlas [[texture(0)]], depth2d<float> depth [[texture(1)]],
                                                    depth2d<float> shadow [[texture(2)]]) {
        float behind = dragon_distance(depth.read(uint2(in.position.xy))) - in.away;
        return dragon_cloud(in, smoothstep(-0.02, in.light.y, behind + 0.10 * (atlas.sample(mipClamp, in.uv).a - 0.5)), s, levels, atlas, shadow);
    }
    // 雲團之間的薄霧：由下往上變淡，被龍珠與月光染色。
    vertex DragonCloudOut dragon_mist_vertex(uint id [[vertex_id]], constant DragonScene &s [[buffer(1)]], constant float4 &layer [[buffer(5)]]) {
        float2 q = float2(float(id & 1) * 2 - 1, float(id >> 1) * 2 - 1);
        DragonCloudOut out;
        out.local = q;
        out.world = float3(q.x * 3.6, layer.x + q.y * 0.62, layer.y);
        out.uv = q;
        out.look = layer;
        out.light = 0;
        out.position = dragon_project(out.world, s);
        out.away = out.position.w;
        return out;
    }
    fragment DragonPixel dragon_mist_fragment(DragonCloudOut in [[stage_in]], constant DragonScene &s [[buffer(1)]], depth2d<float> depth [[texture(1)]]) {
        float2 p = in.world.xy, flow = float2(sin(s.eye.z), cos(s.eye.z)) * 0.10 * s.eye.w;
        float n = fbm(p * float2(1.5, 2.9) + flow + in.look.y * 7, 4);
        float body = smoothstep(0.95, -0.75, in.local.y) * smoothstep(0.22, 0.72, n + 0.28 * (1 - in.local.y * 0.5) - 0.10);
        body *= smoothstep(0.0, 0.5, dragon_distance(depth.read(uint2(in.position.xy))) - in.away) * smoothstep(-1.0, -0.8, in.local.y);
        body *= smoothstep(1.0, 0.76, abs(in.local.x)); // 比雲海更寬的視窗看得到兩端
        float3 toPearl = s.pearl.xyz - in.world;
        float near = s.pearlLight.w / (1 + 4.5 * dot(toPearl, toPearl));
        float3 c = mix(s.cloudLow.rgb * 0.8, s.cloudHigh.rgb * 0.8, 0.25 + 0.5 * n) * (s.look.x * 0.92 + 0.08) + s.pearlLight.rgb * near * 0.45 + s.gold.rgb * s.look.z * 0.25;
        float a = body * in.look.z * dragon_border(in.position.xy, s);
        DragonPixel out;
        out.color = dragon_encode(c) * a;
        out.glow = float4(0, 0, 0, a * 0.7);
        return out;
    }
    fragment float4 dragon_mask_fragment(FullscreenOut in [[stage_in]], constant float4 &view [[buffer(0)]]) {
        return float4(0, 0, 0, edge_mask(in.position.xy / view.z, view.xy / view.z, view.w));
    }
    """
}
