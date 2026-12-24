/// 只在尺寸或配色改變時跑一次的 MSL：噪聲、墨在紙上暈開的先後順序、紙與木軸。
enum InkBakeShaders {
    static let source = """
    // 與 Swift 的 InkUniforms 逐位元相同。長度單位：畫紙高度；畫心座標 x 0…aspect、y 0…1（向下）。
    struct InkUniforms {
        float4 view;       // 寬 px、高 px、每 pt 像素數、縮放（相對 155 pt 高）
        float4 sheet;      // 畫心左、上、寬、高（px）
        float4 clock;      // 音訊時鐘、activity、畫質 0/1/2、瓷青紙 1／宣紙 0
        float4 beat;       // 大鼓包絡 × 跳動力度、高頻包絡、bass、energy
        float4 boat;       // x、y（畫心比例）、起伏、傾斜
        float4 paper, ink, mist, disc, border;
        float4 mineral[3];
        float4 gusts[6];   // x、y、經過秒數、強度
        float4 rings[8];   // x、y、經過秒數、強度
        float4 blooms[10]; // 每滴墨兩個：x、y、半徑、秒數；濃度、樣式、旋轉、顏色
        float4 veil;       // 張力（爆點時停在當下的值）；爆點的經過秒數、強度、種子
        float4 path;       // 橫掃那一筆的筆勢（見 InkDrop.path）
    };

    // MARK: 可重複鋪貼的噪聲（R 雲狀、G 細絲、B 稜狀、A 顆粒）
    inline float tileNoise(float2 p, float period, float seed) {
        float2 i = floor(p), f = fract(p);
        f = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
        float2 a = i - period * floor(i / period), b = (i + 1) - period * floor((i + 1) / period);
        return mix(mix(hash21(a + seed), hash21(float2(b.x, a.y) + seed), f.x), mix(hash21(float2(a.x, b.y) + seed), hash21(b + seed), f.x), f.y);
    }
    inline float tileFbm(float2 uv, float period, int octaves, float seed) {
        float sum = 0, amp = 0.5, total = 0;
        for (int i = 0; i < octaves; i++) { sum += amp * tileNoise(uv * period, period, seed + i * 19.0); total += amp; amp *= 0.5; period *= 2; }
        return sum / total;
    }
    fragment float4 ink_noise(FullscreenOut in [[stage_in]]) {
        float ridge = 0, amp = 0.5, period = 6;
        for (int i = 0; i < 5; i++) { ridge += amp * (1 - abs(tileNoise(in.uv * period, period, 211 + i * 23.0) * 2 - 1)); amp *= 0.5; period *= 2; }
        return float4(tileFbm(in.uv, 6, 5, 3), tileFbm(in.uv, 34, 3, 101), ridge, tileFbm(in.uv, 128, 2, 307));
    }

    // MARK: 暈開的順序
    // 墨沿著纖維走得快、在漿厚的地方走得慢：每格有不同的阻力，反覆鬆弛求出墨到達每一格的「時間」。
    constant uint inkTile = 256;
    kernel void ink_bloom_seed(texture2d<float, access::write> arrival [[texture(0)]], texture2d<float, access::write> cost [[texture(1)]],
                               uint2 id [[thread_position_in_grid]]) {
        float2 tile = float2(id / inkTile), p = float2(id % inkTile) - float(inkTile) * 0.5 + 0.5;
        float seed = tile.x * 53 + tile.y * 97 + 11;
        float2 q = p / float(inkTile);
        // 兩組方向略有不同的長纖維，加上較大的濃淡不均。
        float2 a = float2(q.x * 0.94 + q.y * 0.34, q.y * 0.94 - q.x * 0.34), b = float2(q.x * 0.5 - q.y * 0.87, q.y * 0.5 + q.x * 0.87);
        float bend = fbm(q * 5 + seed, 2) * 0.16;
        float fibre = max(1 - abs(vnoise(float2(a.x * 7, (a.y + bend) * 40) + seed) * 2 - 1), 1 - abs(vnoise(float2(b.x * 8, (b.y - bend) * 36) + seed + 31) * 2 - 1));
        float slow = fbm(q * 7 + seed * 1.7, 3);
        cost.write(float4(0.46 + 1.5 * slow * slow + 4.6 * pow(1 - saturate(fibre), 1.1)), id);
        arrival.write(float4(length(p) < 6 ? 0.0 : 1e5), id);
    }
    kernel void ink_bloom_relax(texture2d<float, access::read> before [[texture(0)]], texture2d<float, access::read> cost [[texture(1)]],
                                texture2d<float, access::write> after [[texture(2)]], uint2 id [[thread_position_in_grid]]) {
        int2 p = int2(id), low = p / int(inkTile) * int(inkTile), high = low + int(inkTile) - 1;
        float best = before.read(id).r, here = cost.read(id).r;
        for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
            if (x == 0 && y == 0) continue;
            uint2 n = uint2(clamp(p + int2(x, y), low, high));
            best = min(best, before.read(n).r + (x != 0 && y != 0 ? 1.4142 : 1.0) * 0.5 * (here + cost.read(n).r));
        }
        after.write(float4(best), id);
    }
    // 換算成 1 ≈ 完全暈開；順便輕輕抹平。
    fragment float4 ink_bloom_finish(FullscreenOut in [[stage_in]], texture2d<float> arrival [[texture(0)]], texture2d<float> cost [[texture(1)]]) {
        uint2 p = uint2(in.position.xy), limit = uint2(arrival.get_width() - 1, arrival.get_height() - 1);
        float sum = 0, hold = 0;
        for (uint y = 0; y < 2; y++) for (uint x = 0; x < 2; x++) {
            uint2 at = min(p + uint2(x, y), limit);
            sum += min(arrival.read(at).r, 400.0) * 0.25;
            hold += saturate((cost.read(at).r - 0.5) / 3.2) * 0.25;
        }
        // 單根纖維會把墨吸得更遠：外緣因此是羽狀的細絲，而不是圓滑的花邊。
        return float4(sum / 128.0 * mix(0.89, 1.15, hold));
    }

    // MARK: 紙
    // 上下兩邊是不規則的毛邊（左右藏在木軸下）。負值在紙內，單位 px。
    inline float ink_sheet(float2 pixel, constant InkUniforms &u) {
        float s = u.view.z * u.view.w, x = pixel.x / s;
        float2 c = u.sheet.xy + u.sheet.zw * 0.5;
        bool top = pixel.y < c.y;
        float side = top ? 7.0 : 91.0;
        float ragged = (vnoise(float2(x * 0.045, side)) - 0.5) * 1.8 + (vnoise(float2(x * 0.17, side + 3)) - 0.5) * 0.9 + (vnoise(float2(x * 0.9, side + 5)) - 0.5) * 0.45;
        return abs(pixel.y - c.y) - u.sheet.w * 0.5 + ragged * s;
    }
    inline float ink_rod(float2 pixel, constant InkUniforms &u) {
        float s = u.view.z * u.view.w, w = u.view.x;
        float x = min(pixel.x, w - pixel.x) - 13.0 * s;
        float2 p = float2(x, pixel.y - u.view.y * 0.5);
        float rod = u.sheet.w * 0.5;
        // 天地桿、收頸、軸頭。
        float body = sdBox(p, float2(4.2, rod / s + 0.6) * s, 1.0 * s);
        float neck = sdBox(p, float2(2.4, rod / s + 2.6) * s, 0.6 * s);
        float knob = sdBox(float2(p.x, abs(p.y) - rod - 4.0 * s), float2(3.6, 1.9) * s, 1.5 * s);
        return min(body, min(neck, knob));
    }
    // rgb 紙色，a 紙的覆蓋率。
    fragment float4 ink_paper(FullscreenOut in [[stage_in]], constant InkUniforms &u [[buffer(0)]], texture2d<float> noise [[texture(0)]]) {
        float2 px = in.position.xy;
        float s = u.view.z * u.view.w;
        float2 p = px / s;
        bool indigo = u.clock.w > 0.5;
        float cloud = noise.sample(linearRepeat, p * 0.0031).r, speck = noise.sample(linearRepeat, p * 0.031).a;
        // 長短纖維：扭曲座標上的細線。
        float2 warp = float2(noise.sample(linearRepeat, p * 0.006 + 0.3).r, noise.sample(linearRepeat, p * 0.006 + 0.7).r) * 34;
        float fibre = 0;
        for (int i = 0; i < 3; i++) {
            float angle = 0.25 + i * 1.13;
            float2 q = float2x2(cos(angle), sin(angle), -sin(angle), cos(angle)) * (p + warp);
            float line = 1 - abs(vnoise(float2(q.x * 0.045, q.y * 0.42) + i * 31.0) * 2 - 1);
            fibre += smoothstep(0.93, 1.0, line) * smoothstep(0.45, 0.75, vnoise(q * 0.09 + i * 17.0));
        }
        float laid = sin(p.x * 2.1 + cloud * 3) * 0.5;
        float shade = (cloud - 0.5) * (indigo ? 0.34 : 0.085) + (speck - 0.5) * (indigo ? 0.12 : 0.045) + laid * (indigo ? 0.012 : 0.006);
        float3 c = u.paper.rgb * (1 + shade) + fibre * (indigo ? float3(0.055, 0.060, 0.070) : float3(-0.050, -0.056, -0.064));
        // 兩端的綾邊：帶一點織紋，與畫心之間一道細線。
        float edgeX = min(px.x - u.sheet.x, u.sheet.x + u.sheet.z - px.x) / s;
        float band = 1 - smoothstep(-0.35, 0.35, edgeX);
        float2 weave = p * 0.62;
        float pattern = smoothstep(0.35, 0.75, cos(weave.x * PI) * cos(weave.y * PI) * 0.5 + 0.5);
        float3 silk = u.border.rgb * (0.90 + 0.13 * pattern + (speck - 0.5) * 0.18);
        c = mix(c, silk, band);
        float3 seam = indigo ? u.ink.rgb * 0.78 : u.ink.rgb * 0.9 + u.border.rgb * 0.25;
        c = mix(c, seam, (1 - smoothstep(0.25, 0.75, abs(edgeX - 0.9))) * 0.62);
        // 靠近木軸處紙捲起來，暗一些。
        float roll = min(px.x, u.view.x - px.x) / s - 17.2;
        c *= 1 - 0.42 * exp(-max(roll, 0.0) / 2.6);
        // 毛邊：外緣是撕開的淡色纖維，往內一圈略深。
        float d = ink_sheet(px, u) / s;
        c = mix(c, indigo ? c * 1.5 + 0.04 : min(c * 1.05 + 0.02, 1.0), smoothstep(-1.4, 0.0, d) * 0.7);
        c *= 1 - 0.10 * exp(-max(-d - 1.2, 0.0) / 3.5);
        float cover = smoothstep(0.55, -0.55, d + (speck - 0.5) * 1.2) * step(u.sheet.x - 14 * s, px.x) * step(px.x, u.sheet.x + u.sheet.z + 14 * s);
        return float4(c, cover * (1 - smoothstep(0.6, -0.6, ink_rod(px, u) / u.view.z * 1.0)));
    }
    // 木軸與落在桌布上的影子（premultiplied）。
    fragment float4 ink_frame(FullscreenOut in [[stage_in]], constant InkUniforms &u [[buffer(0)]]) {
        float2 px = in.position.xy, size = u.view.xy;
        float s = u.view.z * u.view.w;
        float2 lifted = px - float2(0, 1.6 * s);
        float solid = min(max(ink_sheet(lifted, u), max(17.0 * s - px.x, px.x - size.x + 17.0 * s)), ink_rod(lifted, u)) / s;
        float shadow = 0.34 * exp(-max(solid, 0.0) / 2.3) * edge_mask(px / u.view.z, size / u.view.z, 5 * u.view.w);
        float rod = ink_rod(px, u), cover = smoothstep(0.5, -0.5, rod);
        float x = (min(px.x, size.x - px.x) / s - 13.0) / 4.2, y = abs(px.y - size.y * 0.5) - u.sheet.w * 0.5;
        // 圓柱的明暗與木紋。
        float bulge = sqrt(max(0.0, 1 - x * x * 0.92));
        float grain = vnoise(float2(px.x / s * 2.4, px.y / s * 0.11)) * 0.6 + vnoise(float2(px.x / s * 6.0, px.y / s * 0.30 + 9)) * 0.4;
        bool indigo = u.clock.w > 0.5, knob = y > 2.0 * s;
        float3 wood = indigo ? float3(0.235, 0.150, 0.125) : float3(0.40, 0.245, 0.150);
        if (knob) wood = indigo ? u.ink.rgb * 0.62 : float3(0.24, 0.135, 0.085);
        float light = 0.30 + 0.72 * bulge + 0.55 * exp(-pow((x + 0.38) / 0.24, 2)) * (knob ? 1.0 : 0.62);
        float3 c = wood * light * (knob ? 1.0 : 0.78 + 0.44 * grain);
        return float4(c * cover, cover + (1 - cover) * shadow);
    }
    """
}
