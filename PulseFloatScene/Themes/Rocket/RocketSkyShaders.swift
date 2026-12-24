/// 最後面的一層：夜空、海霧裡的光柱，以及軌道上的地球弧線、城市燈火與日出。
enum RocketSkyShaders {
    static let source = """
    constant int ROCKET_BEAMS = 52;

    // 星星：每格最多一顆，大小與亮度各自不同。
    inline float rocket_stars(float2 p, float cell, float keep) {
        float2 g = p / cell, id = floor(g);
        float2 h = hash22(id + 3.1);
        float k = hash21(id + 41.7);
        float2 d = (g - id - 0.15 - 0.7 * h) * cell;
        return step(1 - keep, k) * exp(-dot(d, d) / (0.00028 + 0.0010 * h.x * h.x * h.x * h.x)) * (0.08 + 0.92 * h.y * h.y * h.y);
    }

    // 光柱：圓錐形的柔光，頂端有清楚的高度；一排的高度就是頻譜。
    inline float3 rocket_beams(float2 p, constant RocketView &v, constant float4 *levels, texture3d<float> solid) {
        float width = v.frame.x * 0.95, pitch = width / ROCKET_BEAMS;
        float at = (p.x + width * 0.5) / pitch - 0.5;
        int middle = int(floor(at + 0.5));
        float haze = solid.sample(rocketSolid, float3(p.x * 0.055 + v.flow.z, p.y * 0.075, 0.37)).r;
        haze = haze * 0.62 + 0.38 * solid.sample(rocketSolid, float3(p.x * 0.13 - v.flow.z * 0.7, p.y * 0.16, 0.81)).r;
        haze = 0.34 + 1.25 * smoothstep(0.28, 0.74, haze);
        // 大鼓：一道光從發射台旁沿著光柱往上衝，往兩側依序晚一點。
        float shot = 0;
        for (int i = 0; i < 3; i++) {
            float2 hit = v.rings[i].xy;
            if (hit.y <= 0) continue;
            float d = p.y - (0.45 + 15.5 * hit.x - 0.42 * abs(p.x - v.anchor.z));
            shot += hit.y * exp(-hit.x * 2.6) * exp(-d * d * (d > 0 ? 5.0 : 1.5));
        }
        float3 sum = 0;
        for (int k = -1; k <= 1; k++) {
            int i = clamp(middle + k, 0, ROCKET_BEAMS - 1);
            if (i != middle + k) continue;
            float level = levels[i / 4][i % 4];
            if (level < 0.001) continue;
            float x = (float(i) + 0.5) * pitch - width * 0.5, dx = p.x - x;
            float reach = (0.35 + 5.9 * pow(level, 1.3)) * (1 + 0.24 * v.mood.z * v.mood.w);
            // 細而亮的芯，外面一圈被霧散開的光；越往上越寬。
            float w = pitch * (0.105 + 0.030 * p.y);
            float core = 0.86 * exp(-dx * dx / (w * w)) + 0.20 * exp(-abs(dx) / (pitch * 0.30));
            float u = p.y / reach;
            // 頂端留一點亮，光柱才有明確的高度。
            float body = (1 - smoothstep(0.80, 1.04, u)) * (0.52 + 0.34 * exp(-p.y * 1.1) + 0.42 * smoothstep(0.55, 0.92, u));
            float t = float(i) / float(ROCKET_BEAMS - 1);
            float3 tone = t < 0.5 ? mix(v.tone[0].rgb, v.tone[1].rgb, t * 2) : mix(v.tone[1].rgb, v.tone[2].rgb, t * 2 - 1);
            sum += (tone * body * haze * (0.16 + 0.95 * level) + (0.22 + 0.78 * tone) * shot * 1.9 * v.mood.w * (0.08 + 0.92 * body)) * core * smoothstep(0.0, 0.10, level);
        }
        return sum * step(0.0, p.y) * (0.66 + 0.45 * v.mood.z * v.mood.w);
    }

    inline float3 rocket_ground_sky(float2 p, constant RocketView &v, constant float4 *levels, texture3d<float> solid) {
        float y = max(p.y, 0.0);
        float3 c = v.night.rgb * (0.55 + 1.5 * exp(-y * 0.42));
        float veil = solid.sample(rocketSolid, float3(p.x * 0.030 + v.flow.z, y * 0.055, 0.71)).r;
        c += mix(v.tone[0].rgb, v.tone[1].rgb, 0.5) * exp(-y * 0.75) * (0.018 + 0.030 * veil + 0.05 * v.mood.z * v.mood.w * veil);
        c += rocket_stars(p, 0.62, 0.42) * smoothstep(1.6, 5.5, y) * 0.5 * (0.6 + 0.4 * v.tone[1].rgb);
        // 泛光燈打在低處的海霧上。
        float2 d = (p - float2(v.anchor.z, 0.5)) * float2(0.34, 0.62);
        c += v.keyTone.rgb * v.keyTone.w * 0.085 * exp(-dot(d, d)) * (0.5 + veil);
        float3 toward;
        float3 fire = rocket_fire_light(float3(p, -1.6), v, toward);
        c += fire * 0.13 * (0.35 + 1.1 * veil);
        // 火焰太亮，曝光收下來，光柱跟著暗一些。
        return c + rocket_beams(p, v, levels, solid) * v.steam.z;
    }

    // 夜半球的城市：海岸線旁聚成一團團、之間有細細的路網。
    inline float rocket_cities(float2 g, texture3d<float> solid) {
        g += (float2(vnoise(g * 0.35), vnoise(g * 0.35 + 31.0)) - 0.5) * 1.3;
        float land = solid.sample(rocketSolid, float3(g * 0.043, 0.13)).r;
        float dense = smoothstep(0.42, 0.72, land);
        float roads = 1 - abs(2 * vnoise(g * 1.9 + 3.0) - 1), fine = 1 - abs(2 * vnoise(g * 4.3 + 9.0) - 1);
        float net = pow(saturate(roads), 18.0) * 0.30 + pow(saturate(fine), 14.0) * 0.16;
        float2 id = floor(g * 7.0), f = fract(g * 7.0) - 0.5;
        float2 h = hash22(id);
        float dot2 = length_squared(f - (h - 0.5) * 0.6);
        float points = step(0.62, hash21(id + 7.0)) * exp(-dot2 * 34) * (0.3 + 1.7 * h.x * h.x);
        float hubs = smoothstep(0.66, 0.92, vnoise(g * 0.75 + 21.0));
        return dense * (net * (0.20 + 0.7 * hubs) + points * (0.50 + 2.6 * hubs) + hubs * hubs * 0.26);
    }

    inline float3 rocket_space(float2 s, constant RocketView &v, constant float4 *levels, texture3d<float> solid) {
        const float R = 27;
        float age = max(v.film.x, 0.0), drop = (1 - v.film.y) * 9.0;
        // 地平線由下方升起來：鏡頭離開雲頂，雲頂遠成地球的弧線。
        float2 center = float2(-1.5, 1.15 - R - drop), q = s - center;
        float d = length(q), h = d - R;
        float sunX = 0.31 * v.frame.x, rise = v.film.z;
        float2 sun = float2(sunX, center.y + sqrt(R * R - (sunX - center.x) * (sunX - center.x)) - 0.42 + 0.50 * rise);
        float2 e = s - sun;
        float near = exp(-dot(e * float2(0.15, 0.55), e * float2(0.15, 0.55))), side = smoothstep(-13.0, 9.0, s.x);
        float3 dawn = float3(1.0, 0.44, 0.13), blue = mix(float3(0.10, 0.38, 1.0), v.tone[1].rgb, 0.25);
        float3 c = float3(0.0012, 0.0018, 0.004) + v.night.rgb * 0.10;
        if (h > 0) {
            c += (rocket_stars(s + float2(0, drop), 0.66, 0.45) + 0.7 * rocket_stars(s * 1.9 + float2(9, drop), 0.66, 0.45)) * smoothstep(0.1, 1.4, h) * 0.9;
            float thin = exp(-h / 0.10), wide = exp(-h / 0.42);
            c += blue * (thin * (0.16 + 0.95 * side * (0.35 + rise)) + wide * (0.030 + 0.17 * side * (0.3 + rise)));
            c += dawn * near * (thin * 2.2 + wide * 0.9) * rise;
            // 極光沿著地平線升起，每一段的高度是頻譜。
            float at = saturate(s.x / (v.frame.x * 0.95) + 0.5) * (ROCKET_BEAMS - 1);
            int i = int(at), j = min(i + 1, ROCKET_BEAMS - 1);
            float level = mix(levels[i / 4][i % 4], levels[j / 4][j % 4], smoothstep(0.0, 1.0, at - i));
            float fold = 0.65 + 0.7 * vnoise(float2(s.x * 3.1, age * 2.0));
            float tall = 0.10 + 1.7 * level * (1 + 0.3 * v.mood.z);
            float3 tone = palette3(v.tone, at / (ROCKET_BEAMS - 1));
            c += tone * level * fold * 0.42 * exp(-h / tall) * (1 - exp(-h * 9)) * (0.6 + 0.5 * v.mood.z) * (1 - 0.75 * near);
        } else {
            float3 n = float3(q / R, 0);
            n.z = sqrt(max(0.0, 1 - dot(n.xy, n.xy)));
            // 越靠近弧線越扁：把球面往下捲開成平面。
            float2 g = float2(atan2(n.x, n.z + 0.35) * R * 1.3 + age * 2.2, acos(clamp(n.y, -1.0, 1.0)) * R * 1.05);
            float facing = saturate(n.z * 2.6);
            float cloud = smoothstep(0.42, 0.78, solid.sample(rocketSolid, float3(g * float2(0.050, 0.075), 0.55)).r);
            float lights = rocket_cities(g, solid) * (1 - 0.75 * cloud) * smoothstep(0.0, 0.35, facing);
            c = float3(0.0016, 0.0035, 0.010) + blue * 0.012 * cloud;
            c += float3(1.0, 0.56, 0.20) * lights * (2.1 + 0.9 * v.mood.z * v.mood.w) * (1 - 0.6 * near * rise);
            c += blue * exp(h / 0.55) * (0.10 + 0.42 * side * (0.35 + rise));
            c += dawn * near * exp(h / 0.8) * rise * 0.9 * (0.5 + cloud);
        }
        float disc = smoothstep(0.24, 0.17, length(e)) * smoothstep(-0.02, 0.05, h);
        c += float3(1.0, 0.78, 0.48) * (disc * 40 + 1.5 * exp(-length(e) * 2.2) * step(0.0, h)) * rise;
        // 變形鏡頭的一道水平光。
        c += mix(dawn, blue, 0.35) * 0.55 * rise * exp(-abs(e.y) * 17) * exp(-abs(e.x) * 0.20);
        return c;
    }

    fragment float4 rocket_sky_fragment(FullscreenOut in [[stage_in]], constant RocketView &v [[buffer(0)]],
                                        constant float4 *levels [[buffer(1)]], texture3d<float> solid [[texture(0)]]) {
        float2 s = rocket_screen(in.position.xy, v), p = rocket_world(s, v);
        float3 c = 0;
        // 低空的夜色隨高度變暗，過了雲層才換成太空。
        if (v.film.y < 1) c += rocket_ground_sky(p, v, levels, solid) * (1 - v.film.y);
        if (v.film.y > 0) c += rocket_space(s, v, levels, solid) * v.film.y;
        float air = mix(0.955 - 0.045 * smoothstep(2.0, 7.0, p.y), 0.965, v.film.y);
        return float4(max(c, 0.0), air);
    }

    """
}
