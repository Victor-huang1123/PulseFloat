/// 天空：烘焙一次的銀河與雲氣、逐像素的星星、有環的行星，以及遠山。
enum TrainSkyShaders {
    static let text = """
    // x 方向以 period 循環的 value noise 與 fbm，貼圖左右相接。
    inline float train_wrapnoise(float2 p, float period) {
        float2 i = floor(p), f = fract(p);
        f = f * f * (3 - 2 * f);
        float x0 = i.x - period * floor(i.x / period), x1 = (i.x + 1) - period * floor((i.x + 1) / period);
        return mix(mix(hash21(float2(x0, i.y)), hash21(float2(x1, i.y)), f.x), mix(hash21(float2(x0, i.y + 1)), hash21(float2(x1, i.y + 1)), f.x), f.y);
    }
    inline float train_wrapfbm(float2 p, float period, int octaves) {
        float sum = 0, amp = 0.5;
        for (int i = 0; i < octaves; i++) { sum += amp * train_wrapnoise(p + float2(0, 37.0 * i), period); p *= 2; period *= 2; amp *= 0.5; }
        return sum;
    }
    // R 銀河的亮度、G 暗塵、B 色相、A 細碎的星塵。u 沿銀河（循環），v 橫過銀河。
    fragment float4 train_heaven_fragment(FullscreenOut in [[stage_in]]) {
        float2 p = float2(in.uv.x * 8, (in.uv.y - 0.5) * 4);
        float2 warp = float2(train_wrapfbm(p * 1.0, 8, 4), train_wrapfbm(p * 1.0 + float2(0, 19), 8, 4)) - 0.47;
        float y = p.y + warp.y * 0.9;
        float cloud = train_wrapfbm(p * 2 + float2(0, 5) + warp * 1.5 * float2(0, 1), 16, 6);
        float band = exp(-sq(y / 0.52)), core = exp(-sq(y / 0.24));
        float lane = train_wrapfbm(p * 2 + float2(0, 51) + float2(0, warp.x * 2), 16, 6);
        float dust = smoothstep(0.42, 0.62, lane) * exp(-sq((y - 0.06) / 0.30));
        float light = band * (0.12 + 1.6 * sq(smoothstep(0.25, 0.80, cloud))) + core * 0.65 * smoothstep(0.35, 0.75, cloud);
        light *= 1 - 0.82 * dust;
        float veil = 0.18 * smoothstep(0.38, 0.75, train_wrapfbm(p + float2(0, 77), 8, 5));
        float hue = train_wrapfbm(p * 1 + float2(0, 101), 8, 4);
        return float4(1 - exp(-0.62 * light - veil * (1 - band)), dust, saturate((hue - 0.25) * 2), saturate(band * (1 - dust)));
    }

    // 一層星星：cells 是銀河一圈的格數；size 是半徑（pt）。
    inline float train_stars(float2 ab, float cells, float seed, float size, float rare, float twinkle, float pt) {
        float2 g = float2(ab.x * cells, ab.y * cells), i = floor(g), f = g - i;
        i.x -= cells * floor(i.x / cells);
        float2 h = hash22(i + seed), at = 0.2 + 0.6 * h;
        float k = hash21(i * 1.7 + seed + 3.1);
        float bright = pow(k, rare), d = length(f - at) * (1.6 / cells) * pt;
        float wink = 1 + 0.45 * sin(twinkle * (1 + floor(h.x * 5)) + h.y * TAU);
        return bright * wink * exp(-sq(d / size));
    }

    // q 是方向投影到正前方平面的座標（地平線在 y = 0）；full 為 false 時只算大塊的顏色（水中倒影）。
    inline float3 train_sky(float2 q, float pt, bool full, constant TrainScene &S, texture2d<float> heaven) {
        float h = saturate(q.y / 0.30);
        float3 c = mix(S.tint[2].rgb, S.tint[1].rgb, smoothstep(0.0, 0.34, h));
        c = mix(c, S.tint[0].rgb, smoothstep(0.25, 1.0, h));
        c += S.tint[2].rgb * 1.1 * exp(-q.y / 0.030);
        // 銀河斜斜升起；帶狀座標 a 沿著它、b 橫過它。
        float2 r = q - float2(0.02, 0.150);
        float2 ab = float2(r.x * 0.930 + r.y * 0.367, -r.x * 0.367 + r.y * 0.930);
        float2 uv = float2(ab.x / 1.6 + S.sky.z, ab.y / 0.8 + 0.5);
        float4 m = heaven.sample(linearRepeat, uv);
        float ignite = S.sky.x, wave = 1;
        if (ignite > 0) {
            // 亮起來的波前由星環往外掃。
            float reach = length(q - float2(0.0, 0.06));
            wave = smoothstep(0.0, 0.12, max(S.ring.w, 0.0) * 1.9 - reach + 0.10);
        }
        float glow = ignite * wave;
        float3 nebula = mix(S.tint[3].rgb, S.tint[4].rgb, m.b);
        c += nebula * m.r * (0.10 + 0.55 * m.r + 1.15 * glow) + mix(nebula, float3(1.0, 0.93, 0.82), 0.6) * sq(m.r) * (0.34 + 0.75 * glow);
        c *= 1 - 0.35 * m.g * (1 - 0.6 * glow);
        if (full) {
            float2 st = float2(fract(uv.x), uv.y * 0.5);
            float tw = S.sky.w, cut = smoothstep(0.004, 0.05, q.y);
            float s = (0.45 + 1.1 * m.a) * train_stars(st, 128, 11.3, 0.36, 22, tw, pt) + 3.4 * train_stars(st, 46, 47.1, 0.68, 22, tw, pt);
            if (S.size.z > 0) s += (0.10 + 0.95 * m.a) * train_stars(st, 256, 83.7, 0.32, 9, tw, pt);
            s *= 1 + (1.5 + 3.5 * m.a) * glow;
            c += mix(float3(0.80, 0.90, 1.0), S.tint[4].rgb * 2, 0.25) * s * cut * 1.5;
        }
        return c * S.sky.y;
    }

    // 有環的行星：晝夜交界、條紋、環上的縫與彼此的影子。回傳預乘的顏色。
    inline float4 train_planet(float2 q, float pt, constant TrainScene &S) {
        const float R = 0.0385;
        float2 p = (q - float2(-0.205, 0.158)) / R;
        if (dot(p, p) > 9) return float4(0);
        float aa = 1.2 / (R * pt * S.back.w);
        float2 e = float2(p.x * 0.940 - p.y * 0.342, p.x * 0.342 + p.y * 0.940);
        float2 ring = float2(e.x, e.y / 0.26);
        float rr = length(ring), ringAA = aa / 0.30;
        float gaps = 1 - 0.75 * smoothstep(0.035 + ringAA, 0.0, abs(rr - 1.83)) - 0.35 * smoothstep(0.02 + ringAA, 0.0, abs(rr - 1.52));
        float band = smoothstep(1.32 - ringAA, 1.32 + ringAA, rr) * smoothstep(2.20 + ringAA, 2.20 - ringAA, rr) * gaps * (0.55 + 0.45 * smoothstep(1.3, 1.7, rr));
        float d = length(p), disk = smoothstep(1 + aa, 1 - aa, d);
        float3 n = float3(p, sqrt(max(0.0, 1 - d * d)));
        float3 L = normalize(float3(0.62, 0.42, 0.55));
        float day = saturate(dot(n, L) * 1.25 + 0.06), lat = n.x * 0.342 + n.y * 0.940 + 0.10 * n.z;
        float stripes = 0.80 + 0.20 * sin(lat * 13 + 0.6 * sin(lat * 5)) + 0.06 * sin(lat * 37);
        float3 body = S.tint[5].rgb * stripes * day + S.tint[3].rgb * 0.05 + S.tint[4].rgb * 0.35 * pow(1 - n.z, 3) * saturate(dot(n, L) + 0.4);
        // 環投在球面上的影子
        body *= (1 - 0.45 * smoothstep(0.10, 0.0, abs(lat - 0.16 * n.x - 0.13))) * (0.35 + 0.65 * n.z);
        float shade = smoothstep(0.96, 1.10, length(p - L.xy * dot(p, L.xy) / dot(L.xy, L.xy))) + step(0.0, dot(p, L.xy));
        float3 dustRing = mix(S.tint[5].rgb, float3(0.95, 0.90, 0.82), 0.35) * 0.62 * saturate(shade);
        bool front = e.y < 0;
        float4 out = float4(dustRing, 1) * band * 0.85;
        float4 ball = float4(body, 1) * disk;
        out = front ? out + ball * (1 - out.a) : ball + out * (1 - ball.a);
        out.rgb += S.tint[5].rgb * 0.10 * exp(-max(0.0, d - 1) * 2.6) * (1 - out.a);
        return out * float4(float3(S.sky.y), 1);
    }

    // 遠山的稜線高度（q 座標）；跟著里程慢慢後退。
    inline float train_ridge(float x, float scale, float seed, float slide) {
        float u = (x * scale + slide) * 16.0;   // 里程一圈剛好 16 格，歸零時不跳
        return train_wrapfbm(float2(u, seed), 16, 4);
    }
    """
}
