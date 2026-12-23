/// 花的圖集：4×4 格，GPU 烘焙一次。R 受光、G 透光、B 花心（G 低而 B 高是花蕊）、A 覆蓋率，全部已乘上 A。
/// 0…5 單朵花的六個角度、6…7 花苞、8…12 花簇、13 嫩葉與花、14 花瓣正面、15 失焦的花瓣。
enum BlossomAtlasShaders {
    static let source = """
    inline float4 over(float4 top, float4 under) { return top + under * (1 - top.a); }

    // 一片花瓣：p.y 由花心往瓣尖 0…1。
    inline float4 atlasPetal(float2 p, float soft, float seed) {
        float u = p.y, x = (u - 0.57) / 0.43;
        float w = 0.40 * pow(max(0.0, 1 - x * x), 0.46) * (0.42 + 0.58 * smoothstep(0.1, 0.62, u));
        float notch = 0.90 + abs(p.x) * 1.5 - u;
        float inside = min(w - abs(p.x), notch * 0.6);
        float a = smoothstep(-soft, soft, inside) * step(0.05, u);
        if (a <= 0) return 0;
        float across = p.x / max(w, 0.05);
        float vein = pow(abs(sin(across * 6.5 + seed)), 6.0) * smoothstep(0.2, 0.5, u) * (1 - smoothstep(0.78, 0.95, u));
        float light = 0.52 + 0.30 * u + 0.18 * across - 0.14 * vein - 0.10 * exp(-across * across * 30) * u;
        light += 0.22 * smoothstep(0.09, 0.0, inside);
        float thin = 0.45 + 0.55 * smoothstep(0.25, 1.0, u) - 0.25 * vein;
        float heart = 0.85 * exp(-max(0.0, u - 0.12) / 0.14) + 0.10 * vein;
        return float4(saturate(light), saturate(thin), saturate(heart), 1) * a;
    }

    // 一朵花：tilt 是仰角（0 正面），turn 是自己的方向。
    float4 atlasFlower(float2 p, float2 lean, float tilt, float turn, float soft, float seed) {
        float c = cos(tilt), s = sin(tilt);
        float2 axis = normalize(lean + float2(1e-4, 0));
        float2 q = float2(dot(p, axis), dot(p, float2(-axis.y, axis.x)));
        float4 sum = 0;
        // 先畫離觀眾遠的花瓣。
        for (int ring = 0; ring < 5; ring++) {
            float k = float((ring * 2 + int(seed * 5)) % 5);
            float angle = turn + k * TAU / 5;
            float2 d = float2(cos(angle), sin(angle));
            // 花是淺碗形：側看時前後的花瓣縮短的程度不同。
            float squash = max(0.24, c + 0.42 * s * -d.x);
            float2 e = float2(q.x / squash, q.y);
            float2 local = float2(dot(e, float2(-d.y, d.x)), dot(e, d));
            float4 petal = atlasPetal(local, soft / squash, seed + k);
            petal.r *= 0.80 + 0.20 * (0.5 - 0.5 * d.x * s) + 0.10 * sin(k * 2.4 + seed * 9);
            sum = over(petal, sum);
        }
        float2 e = float2(q.x / max(0.3, c) - s * 0.16, q.y);
        float r = length(e), angle = atan2(e.y, e.x);
        float eye = smoothstep(0.13, 0.05, r);
        sum = over(float4(0.40, 0.4, 1, 1) * eye * 0.65, sum);
        float count = 13, spoke = abs(fract(angle / TAU * count) - 0.5) / count * TAU * r;
        float reach = 0.33 + 0.05 * sin(floor(angle / TAU * count) * 5.3 + seed);
        float line = smoothstep(0.012 + soft, 0.004, abs(spoke)) * step(0.04, r) * smoothstep(reach, reach - 0.02, r);
        sum = over(float4(0.9, 0.1, 0.45, 1) * line * 0.55, sum);
        float2 tip = float2(r - reach, spoke);
        float dots = smoothstep(0.032 + soft, 0.018, length(tip));
        return over(float4(1.0, 0.0, 0.95, 1) * dots, sum);
    }

    inline float4 atlasBud(float2 p, float soft, float seed) {
        float w = 0.34 * pow(max(0.0, 1 - pow(abs((p.y + 0.12) / 0.58), 2.2)), 0.6);
        float a = smoothstep(-soft, soft, w - abs(p.x));
        float across = p.x / max(w, 0.05);
        float fold = smoothstep(0.05, 0.0, abs(p.x - 0.12 * sin(p.y * 5 + seed)));
        float4 bud = float4(0.62 + 0.28 * across - 0.22 * fold, 0.55, 0.45 + 0.3 * smoothstep(-0.1, 0.5, p.y), 1) * a;
        float stem = smoothstep(0.03 + soft, 0.03 - soft, abs(p.x - 0.04)) * step(0.36, p.y) * step(p.y, 0.92);
        return over(bud, float4(0.25, 0.1, 0.9, 1) * stem);
    }

    fragment float4 blossom_atlas(FullscreenOut in [[stage_in]]) {
        float2 grid = in.uv * 4, cell = floor(grid);
        int id = int(cell.x) + int(cell.y) * 4;
        float2 p = (fract(grid) - 0.5) * 2.16;
        float soft = 0.018;
        if (id < 6) {
            float tilt = id == 0 ? 0.0 : 0.25 + 0.21 * float(id);
            float turn = float(id) * 2.4;
            return atlasFlower(p * 1.04, float2(cos(turn), sin(turn)), tilt, turn * 1.7, soft, float(id) * 0.23);
        }
        if (id < 8) return atlasBud(id == 6 ? p : float2(-p.x, p.y), soft, float(id) * 3.1);
        if (id < 14) {
            float4 sum = 0;
            int count = id == 13 ? 4 : 11;
            if (id == 13) {
                for (int i = 0; i < 3; i++) {
                    float angle = 0.5 + float(i) * 1.9;
                    float2 d = float2(cos(angle), sin(angle)), q = float2(dot(p, float2(-d.y, d.x)), dot(p, d));
                    float w = 0.17 * sin(PI * saturate(q.y));
                    float a = smoothstep(-soft, soft, w - abs(q.x)) * step(0, q.y) * step(q.y, 1);
                    sum = over(float4(0.55 + 0.3 * sign(q.x), 0.0, 0.0, 1) * a, sum);
                }
            }
            for (int i = 0; i < count; i++) {
                float3 h = hash31(float(id) * 17.3 + float(i) * 3.7);
                float t = float(i) / float(count);
                // 後面的先畫、偏外圍，前面的在中間：看起來是一球花。
                float r = 0.60 * sqrt(1 - t * 0.92), angle = float(i) * 2.4 + float(id);
                float2 at = float2(cos(angle), sin(angle)) * r + (h.xy - 0.5) * 0.10;
                float size = 0.40 + 0.08 * h.z;
                float2 q = (p - at) / size;
                if (dot(q, q) > 1.3) continue;
                float4 flower = atlasFlower(q, at, 0.25 + r * 1.25, h.x * TAU, soft / size, h.y);
                // 花球的邊緣轉暗，花與花之間才分得開。
                flower.r *= 0.62 + 0.38 * t + 0.10 * (at.x - at.y);
                float shade = smoothstep(1.15, 0.35, length(q)) * 0.45;
                sum.rg *= 1 - shade * (1 - flower.a);
                sum = over(flower, sum);
            }
            return sum;
        }
        if (id == 14) {
            float4 petal = atlasPetal(float2(p.x, 0.52 - p.y * 0.52) * float2(0.52, 1), soft, 0.4);
            petal.b *= 0.45;
            return petal;
        }
        float2 q = float2(p.x, p.y * 0.86 + 0.06 * cos(p.x * 3));
        float d = length(q * float2(1.12 + 0.25 * p.y, 1));
        float a = smoothstep(0.98, 0.52, d);
        return float4(0.75 + 0.2 * smoothstep(0.4, 0.85, d), 0.9, 0.08, 1) * a;
    }
    """
}
