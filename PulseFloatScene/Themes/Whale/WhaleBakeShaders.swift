/// 一次性烘焙：雲與星雲共用的可拼接噪聲、鯨體內的星圖。
enum WhaleBakeShaders {
    static let source = """

    inline float2 wrapHash(float2 cell, float period, float seed) { return hash22(cell - floor(cell / period) * period + seed); }
    // 可拼接的 value noise 與反相 Worley（一顆一顆的雲球）。
    inline float tileNoise(float2 p, float period, float seed) {
        float2 i = floor(p), f = fract(p);
        f = f * f * f * (f * (f * 6 - 15) + 10);
        float a = wrapHash(i, period, seed).x, b = wrapHash(i + float2(1, 0), period, seed).x;
        float c = wrapHash(i + float2(0, 1), period, seed).x, d = wrapHash(i + float2(1, 1), period, seed).x;
        return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
    }
    inline float tilePuff(float2 p, float period, float seed) {
        float2 i = floor(p), f = fract(p);
        float best = 1;
        for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
            float2 o = float2(x, y), q = o + wrapHash(i + o, period, seed) - f;
            best = smin(best, dot(q, q), 0.12);
        }
        return 1 - saturate(best);
    }

    // r 雲的高度、g 平滑的星雲、b 絲狀的星雲、a 細顆粒。
    fragment float4 whale_bake_noise(FullscreenOut in [[stage_in]]) {
        float2 p = in.uv;
        float2 bend = float2(tileNoise(p * 4, 4, 3), tileNoise(p * 4, 4, 9)) - 0.5;
        float2 q = p + bend * 0.05;
        float puff = tilePuff(q * 5, 5, 11) * 0.55 + tilePuff(q * 11, 11, 23) * 0.29 + tilePuff(q * 24, 24, 31) * 0.16;
        float body = tileNoise(p * 3, 3, 41);
        float cloud = saturate(puff * (0.55 + 0.75 * body) - 0.12);
        float smoothSum = 0, ridge = 0, amp = 0.5, period = 4;
        float2 w = p + bend * 0.16;
        for (int i = 0; i < 6; i++) {
            float n = tileNoise(w * period, period, 51 + i * 7), m = tileNoise(w * period, period, 97 + i * 5);
            smoothSum += amp * n;
            ridge += amp * pow(1 - abs(2 * m - 1), 3.0);
            amp *= 0.55;
            period *= 2;
        }
        float grain = tileNoise(p * 96, 96, 5) * 0.6 + tileNoise(p * 192, 192, 6) * 0.4;
        return float4(cloud, saturate(smoothSum * 0.95), saturate(ridge * 0.8), grain);
    }

    // 一組星座：x、y 是體內的位置（體長為單位，頭在 0），z 是與前一顆相連 1。
    constant int kFigure = 34;
    constant float3 figure[kFigure] = {
        float3(0.150, 0.020, 0), float3(0.182, 0.048, 1), float3(0.222, 0.030, 1), float3(0.262, 0.052, 1), float3(0.250, 0.004, 0), float3(0.222, 0.030, 1),
        float3(0.310, 0.062, 0), float3(0.345, 0.030, 1), float3(0.392, 0.046, 1), float3(0.428, 0.012, 1), float3(0.392, -0.018, 1), float3(0.345, 0.030, 1),
        float3(0.428, 0.012, 0), float3(0.470, 0.034, 1), float3(0.505, 0.066, 1), float3(0.470, 0.034, 0), float3(0.522, 0.010, 1), float3(0.560, 0.030, 1),
        float3(0.610, 0.060, 0), float3(0.640, 0.032, 1), float3(0.682, 0.044, 1), float3(0.715, 0.020, 1), float3(0.690, -0.008, 1), float3(0.640, 0.032, 1),
        float3(0.770, 0.026, 0), float3(0.805, 0.010, 1), float3(0.838, 0.022, 1), float3(0.872, 0.004, 1),
        float3(0.300, -0.050, 0), float3(0.352, -0.062, 1), float3(0.402, -0.044, 1), float3(0.462, -0.052, 1), float3(0.520, -0.036, 1), float3(0.575, -0.044, 1)
    };

    // x 體長 0…1、y −0.125…0.125。r 小星、g 大星（種子在 a）、b 星座的線。
    fragment float4 whale_bake_stars(FullscreenOut in [[stage_in]]) {
        float2 p = float2(in.uv.x, (0.5 - in.uv.y) * 0.25);
        float small = 0, big = 0, seed = 0, line = 0;
        for (int layer = 0; layer < 3; layer++) {
            float cells = layer == 0 ? 150 : (layer == 1 ? 84 : 34);
            float2 q = p * cells, i = floor(q);
            for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
                float2 c = i + float2(x, y), h = hash22(c + layer * 37.0), k = hash22(c * 1.7 + 13 + layer * 11.0);
                if (k.x > (layer == 2 ? 0.42 : 0.55)) continue;
                float d = length(q - c - 0.15 - h * 0.7) / cells;
                float size = layer == 2 ? 0.00105 + 0.0010 * k.y : 0.00055 + 0.00050 * k.y;
                float v = exp(-d * d / (size * size)) * (0.35 + 0.65 * k.y);
                if (layer == 2) { if (v > big) { big = v; seed = h.x; } } else { small = max(small, v); }
            }
        }
        for (int i = 0; i < kFigure; i++) {
            float d = length(p - figure[i].xy), v = exp(-d * d / 3.4e-6);
            if (v > big) { big = v; seed = fract(float(i) * 0.618); }
            if (figure[i].z > 0) {
                float gap = min(d, length(p - figure[i - 1].xy));
                line = max(line, smoothstep(0.0011, 0.0003, sdSegment(p, figure[i - 1].xy, figure[i].xy)) * smoothstep(0.003, 0.0055, gap));
            }
        }
        return float4(small, big, line, seed);
    }
    """
}
