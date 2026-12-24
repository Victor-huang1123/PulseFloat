/// 山谷的夜：星空、四層在霧裡退遠的山、亮著窗的小村、倒映一切的河，與近岸的草。
enum LanternValleyShaders {
    static let source = """
    struct LanternAir { float2 px; float detail; };

    inline float3 lantern_stars(float2 q, constant LanternFrame &f) {
        float2 g = q * 46.0, cell = floor(g);
        float2 r = hash22(cell + 17.0);
        float pick = hash21(cell + 5.0);
        if (pick < 0.62) return float3(0);
        float d = length(g - cell - 0.2 - 0.6 * r) / 46.0, size = max(f.view.w * 0.85, 0.0011);
        float twinkle = 0.75 + 0.25 * sin(f.clock.w * floor(1.0 + 3.0 * r.y) + r.x * TAU);
        float bright = pow((pick - 0.62) / 0.38, 3.0);
        return mix(f.haze.rgb, float3(1), 0.65) * exp(-d * d / (size * size)) * (0.16 + 0.84 * bright) * twinkle;
    }

    // 水線以上的一切。y 是還沒套鏡頭的畫面高度；倒影用同一個函式從鏡射的位置取樣。
    static float3 lantern_scenery(float2 q, float soft, constant LanternFrame &f, texture2d<float> heights, texture2d<float> town, float3 glow) {
        float lift = f.camera.x, shore = f.sparkle.w, detail = f.camera.z;
        float u = q.x / LANTERN_SPAN + 0.5;
        float fall = saturate(q.y / 0.66 - lift * 0.28);
        float3 c = mix(f.night.rgb, f.sky.rgb, fall * fall);
        // 山谷開口後面一點殘餘的天光。
        float2 dawn = (q - float2(f.camera.y, 0.56 + lift * 0.4)) / float2(0.75, 0.30);
        c += f.haze.rgb * 0.17 * exp(-dot(dawn, dawn));
        if (detail > 0.5) {
            c += lantern_stars(q + float2(0, -lift * 0.10), f) * smoothstep(0.62, 0.15, q.y - lift * 0.3) * (0.85 + 0.6 * saturate(lift));
            float2 band = float2(q.x * 0.9 + q.y * 0.6, q.y * 1.5 - q.x * 0.5 - lift * 0.12);
            float milk = exp(-pow((band.y - 0.10) / 0.30, 2.0)) * vnoise(band * 4.0 + 3.0);
            c += f.haze.rgb * 0.060 * milk;
        }
        c += glow * 0.11;
        float4 h = heights.sample(linearClamp, float2(u, 0.25));
        for (int i = 0; i < 4; i++) {
            float near = float(i) / 3.0, parallax = float4(0.34, 0.47, 0.74, 0.92)[i];
            float base = shore - lift + lift * parallax, top = base - h[i];
            float cover = smoothstep(-soft, soft, q.y - top);
            if (cover <= 0.0) continue;
            float below = q.y - top;
            float3 land = mix(f.haze.rgb * 0.36 + f.sky.rgb * 0.35, f.ridge.rgb, 0.12 + 0.88 * near);
            // 谷底的霧：越往下越濃，遠的山整座浮在霧裡。
            float mist = smoothstep(0.0, 0.24 - 0.07 * near, below) * (0.90 - 0.45 * near);
            float drift = detail > 1.5 ? vnoise(float2(q.x * 3.1 + 0.25 * cos(f.clock.x) + 9.0 * near, q.y * 11.0 + 0.25 * sin(f.clock.x))) : 0.5;
            land = mix(land, f.haze.rgb * (0.62 - 0.26 * near), saturate(mist * (0.45 + 0.9 * drift)));
            // 被燈光照亮的坡面，與稜線上薄薄的一圈光。
            land += glow * (0.13 + 0.24 * near) * (0.6 + 0.4 * smoothstep(0.10, 0.0, below));
            land += (f.haze.rgb * 0.05 + glow * 0.16) * smoothstep(0.010, 0.0, below) * (1.0 - 0.5 * near);
            c = mix(c, land, cover);
        }
        float over = (shore - q.y) / LANTERN_TOWN;
        if (over < 1.0) {
            float4 t = town.sample(mipClamp, float2(u, 1.0 - saturate(over)), level(max(0.0, log2(819.2 * f.view.w))));
            float3 wall = f.ridge.rgb * 0.55 + glow * 0.16;
            c = mix(c, wall, t.r);
            c += (f.haze.rgb * 0.16 + glow * 0.40) * t.a * t.r;
            float lit = smoothstep(0.0, 0.12, t.b + 0.04 - f.fire.y * 1.1);
            float blink = 1.0 + 0.55 * f.sparkle.x * step(0.62, fract(t.b * 9.1 + f.sparkle.y));
            c = mix(c, softClip(f.window.rgb * 1.10 * blink), saturate(t.g * 1.35) * lit);
        }
        return c;
    }

    fragment float4 lantern_valley(FullscreenOut in [[stage_in]], constant LanternFrame &f [[buffer(0)]],
                                   texture2d<float> heights [[texture(0)]], texture2d<float> town [[texture(1)]], texture2d<float> glow [[texture(2)]]) {
        float2 q = float2((in.uv.x - 0.5) * f.view.z, in.uv.y);
        float shore = f.sparkle.w, soft = f.view.w * 0.8;
        float3 light = glow.sample(linearClamp, in.uv).rgb;
        float3 c;
        if (q.y < shore) {
            c = lantern_scenery(q, soft, f, heights, town, light);
        } else {
            // 河面：越近的波越大；慢波讓倒影左右搖，細波把它切成一片一片。
            float down = q.y - shore, near = saturate(down / 0.285), row = 1.0 / (0.05 + down);
            float ruffle = f.fire.z;
            float slow = sin(row * 5.0 + q.x * 3.0 + f.clock.y) + sin(row * 8.6 - q.x * 4.7 + f.clock.z + 1.3);
            float fine = sin(q.x * 31.0 + row * 23.0 - f.clock.y * 2.0) * sin(q.x * 13.0 - row * 17.0 + f.clock.z * 2.0);
            float2 wobble = float2(slow * 0.006 + fine * 0.005, slow * 0.008 + fine * 0.012) * (0.25 + near) * (0.55 + 0.45 * ruffle);
            float2 m = float2(q.x + wobble.x, shore - down * 1.18 - abs(wobble.y));
            float3 around = glow.sample(linearClamp, float2(in.uv.x + wobble.x, m.y)).rgb;
            c = lantern_scenery(m, soft + 0.004 * near, f, heights, town, around) * mix(0.62, 0.42, near);
            c = mix(c, f.night.rgb * 0.8, 0.12 + 0.25 * near);
            // 燈火在水裡拉長的光。
            float strip = 0.65 + 0.35 * fine;
            c += light * (0.20 + 0.30 * strip) * (0.5 + 0.5 * near);
            c += f.haze.rgb * 0.10 * smoothstep(0.016, 0.0, down);
            // hi-hat：河面的碎光，一格一片，每一下換一組。
            if (f.sparkle.x > 0.01) {
                float2 g = float2(q.x * mix(150.0, 62.0, near), row * 26.0), cell = floor(g);
                float pick = hash21(cell + floor(f.sparkle.y * 97.0));
                float2 e = (g - cell - 0.5) * float2(1.0, 1.4);
                c += (f.window.rgb * 0.7 + around * 0.5 + 0.12) * f.sparkle.x * step(0.90, pick) * smoothstep(0.5, 0.05, length(e)) * smoothstep(0.0, 0.02, down);
            }
        }
        // 貼著河面的夜霧：在水線附近最濃，被燈火染色。
        if (f.camera.z > 1.5) {
            float2 at = float2(q.x * 2.2 + 0.4 * cos(f.clock.x), q.y * 9.0 + 0.4 * sin(f.clock.x));
            float wisp = vnoise(at) * 0.6 + vnoise(at * 2.3 + 5.0) * 0.4, height = (q.y - shore + 0.018) / 0.052;
            c = mix(c, f.haze.rgb * 0.42 + light * 0.30, 0.62 * exp(-height * height) * smoothstep(0.28, 0.75, wisp));
        }
        // 月亮（由燈聚成）的暈與點火那一瞬間谷裡的光。
        float2 centre = q - float2(0, 0.5);
        float disc = length(centre);
        c += f.moon.rgb * f.drop.y * (0.16 * smoothstep(0.40, 0.34, disc) + 0.46 * exp(-max(0.0, disc - 0.39) * 7.5) * smoothstep(0.34, 0.41, disc) + 0.07 * exp(-abs(disc - 0.60) * 22.0));
        float2 floor_ = (q - float2(f.camera.y, 0.74)) / float2(1.3, 0.22);
        c += f.flame.rgb * f.fire.w * 0.26 * exp(-dot(floor_, floor_));
        return dither(float4(softClip(max(c, 0.0)), 1), in.position.xy);
    }

    // 近岸：一道長著草的土堤，燈就站在上面。
    struct LanternBankOut { float4 position [[position]]; float2 q; };
    vertex LanternBankOut lantern_bank_vertex(uint vid [[vertex_id]], constant LanternFrame &f [[buffer(0)]]) {
        float2 corner = float2(float(vid & 1), float(vid >> 1)), q;
        q.x = (corner.x - 0.5) * f.view.z;
        q.y = f.sparkle.z + mix(-0.055, 0.030, corner.y);
        LanternBankOut out;
        out.position = float4(lantern_clip(q, f), 0, 1);
        out.q = q;
        return out;
    }
    fragment float4 lantern_bank(LanternBankOut in [[stage_in]], constant LanternFrame &f [[buffer(0)]],
                                 texture2d<float> heights [[texture(0)]], texture2d<float> glow [[texture(1)]]) {
        float2 q = in.q;
        float grass = heights.sample(linearClamp, float2(q.x / LANTERN_SPAN + 0.5, 0.75)).r;
        float y = f.sparkle.z - q.y, soft = f.view.w * 0.8;
        float under = 0.007 + 0.006 * sin(q.x * 7.0) * sin(q.x * 3.1 + 1.0);
        float a = smoothstep(soft, -soft, y - grass) * smoothstep(-soft, soft, y + under);
        float3 light = glow.sample(linearClamp, in.position.xy / f.view.xy).rgb;
        float3 c = f.ridge.rgb * 0.45 + light * (0.10 + 0.38 * smoothstep(0.012, 0.0, grass - y));
        return float4(c, 1) * a;
    }

    // 鏡頭的光暈：越亮的地方蓋掉越多底色，紙才不會被加成一片白。
    fragment float4 lantern_bloom(FullscreenOut in [[stage_in]], constant LanternFrame &f [[buffer(0)]], texture2d<float> glow [[texture(0)]]) {
        float3 c = 1.0 - exp(-glow.sample(linearClamp, in.uv).rgb * f.camera.w);
        return float4(c, 0.50 * max(c.r, max(c.g, c.b)));
    }
    // 照片四邊的柔和淡出。
    fragment float4 lantern_edge(FullscreenOut in [[stage_in]], constant LanternFrame &f [[buffer(0)]]) {
        float2 size = float2(f.view.z, 1.0), p = in.uv * size;
        float inside = -sdBox(p - size * 0.5, size * 0.5, min(0.24, size.x * 0.4));
        return float4(0, 0, 0, 0.97 * lantern_glide(0.0, 0.125, inside));
    }
    """
}
