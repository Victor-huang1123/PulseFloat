/// 水墨山水的 MSL（自動接在 `GPUShaders.common` 後面）。烘焙用的部分在 `InkBakeShaders`。
enum InkShaders {
    static let source = GPUShader(InkBakeShaders.source + "\n" + tools + "\n" + InkDropShaders.source + "\n" + scene + "\n" + InkCraneShaders.source)

    /// 取樣、上墨與墨漬：平常的畫面與爆點共用。
    private static let tools = """
    constexpr sampler inkTiled(filter::linear, mip_filter::linear, address::repeat);
    constexpr sampler inkArt(filter::linear, mip_filter::linear, address::clamp_to_zero);
    constant int inkLayers = 5;
    constant int inkSamples = 640;
    constant float inkWater = 0.735;   // 水面的高度

    // 霧與水的流速：六小時走 cycles 個整數週期，時鐘回到 0 時剛好接上。
    static float inkDrift(float cycles) { return cycles / 21600.0; }

    // 一個像素周圍共用的東西。
    struct InkScene {
        constant InkUniforms &u;
        const device float *ridges;
        texture2d<float> noise;
        float aspect, texel;            // 畫心寬高比、一個像素在畫心裡的大小
        bool indigo;
    };

    inline float4 ink_tap(thread const InkScene &s, float2 uv, float stretch) {
        return s.noise.sample(inkTiled, uv, level(log2(max(1.0, stretch * 512 * s.texel))));
    }
    // 上墨：宣紙上是一層層吸收光的墨，瓷青紙上是蓋上去的泥金。
    inline float3 ink_apply(float3 base, float3 colour, float density, bool indigo) {
        return indigo ? mix(base, colour, 1 - exp(-density * 1.55)) : base * exp(log(max(colour, 0.02)) * density);
    }

    // 霧的濃淡變化：大鼓落下時推出一圈空白，霧堆在外緣，之後慢慢流回來。
    // y 是這圈波前本身：經過時稜線更濃。
    inline float2 ink_wind(thread const InkScene &s, float2 p) {
        float clear = 0, crest = 0;
        for (int i = 0; i < 6; i++) {
            float4 g = s.u.gusts[i];
            if (g.w <= 0) continue;
            float r = length((p - float2(g.x * s.aspect, g.y)) * float2(1, 1.15)), front = 0.10 + 0.95 * (1 - exp(-g.z * 2.6));
            float fade = g.w * (1 - smoothstep(0.35, 1.6, g.z));
            float ring = exp(-pow((r - front) / 0.085, 2));
            clear += fade * (0.62 * smoothstep(front, front * 0.45, r) - 0.36 * ring);
            crest += g.w * exp(-g.z * 2.4) * exp(-pow((r - front) / 0.13, 2));
        }
        return float2(clear, min(crest, 1.5));
    }

    // 一滴墨：到達時間圖決定邊緣的羽狀細絲；墨被推到外緣成一圈濕邊，接著邊緣化開、變成一抹雲氣才乾掉。
    // 回傳墨的濃度與顏色偏移。
    inline float2 ink_bloom(float2 p, float4 spot, float4 look, texture2d<float> arrival, float aspect, float detail) {
        float2 v = (p - float2(spot.x * aspect, spot.y)) / spot.z;
        // 落在水面的墨是斜著看的。
        if (spot.y > inkWater) v.y *= 2.2;
        if (max(abs(v.x), abs(v.y)) > 1.38) return 0;
        float c = cos(look.z), n = sin(look.z);
        v = float2(c * v.x - n * v.y, n * v.x + c * v.y);
        if (max(abs(v.x), abs(v.y)) > 0.99) return 0;
        float2 cell = float2(fmod(look.y, 2.0), floor(look.y / 2));
        float when = arrival.sample(linearClamp, (cell + v * 0.5 + 0.5) * 0.5).r, age = spot.w;
        when += detail * (0.05 + 0.16 * when);
        float reach = 0.46 + 0.40 * (1 - exp(-age / 0.16)) + 0.16 * (1 - exp(-age / 0.9));
        float wet = exp(-age / 0.32), dry = exp(-age / 0.85) * (1 - smoothstep(1.2, 2.5, age));
        float inside = smoothstep(reach, reach - 0.10 - 0.45 * smoothstep(0.1, 1.4, age), when);
        float rim = exp(-pow((when - reach + 0.045) / (0.030 + 0.012 * age), 2));
        float pool = exp(-pow(when / (0.34 + 0.20 * age), 2));
        float density = inside * (0.26 + 0.95 * pool * mix(0.35, 1.0, wet)) + rim * (0.12 + 0.42 * wet) + 0.13 * wet * smoothstep(reach + 0.22, reach, when);
        return float2(density * look.x * dry * (0.34 + 0.66 * wet) * (1 + 0.35 * exp(-age / 0.07)), saturate(when * 1.1));
    }
    """

    private static let scene = """
    // 天空、日月與層層的山。p 是畫心座標；soft 是額外的模糊（倒影用）。
    float3 ink_landscape(thread const InkScene &s, float2 p, float3 paper, float grain, float soft, float2 wind, bool surging) {
        constant InkUniforms &u = s.u;
        float t = u.clock.x;
        bool fine = u.clock.z > 0.5, finest = u.clock.z > 1.5;
        float3 mistTone = s.indigo ? mix(paper, u.mist.rgb, 0.42) : mix(paper, u.mist.rgb, 0.55);
        float3 col = paper;

        // 日月：周圍先刷一層淡墨，圓才會浮出來（烘雲托月）。
        float2 m = p - float2(0.685 * s.aspect, 0.235);
        float r = length(m), maria = s.noise.sample(inkTiled, m * 1.5 + 0.21, level(0)).r, disc = smoothstep(0.0035 + soft, -0.0035 - soft, r - 0.088 + (grain - 0.5) * 0.004);
        float wash = exp(-max(r - 0.085, 0.0) / 0.16);
        if (surging) {
            // 霧裡的月色也淡了；爆點後和近山一起染回來。
            float2 calm = ink_calm(s, p, 0.6);
            disc *= 1 - 0.62 * calm.x;
            wash *= 1 - 0.30 * calm.x;
        }
        col = s.indigo ? mix(col, u.mist.rgb, wash * (0.26 + 0.10 * u.beat.z)) : col * (1 - wash * 0.055);
        col = s.indigo ? mix(col, u.disc.rgb * (0.87 + 0.09 * grain + 0.09 * smoothstep(0.22, 0.72, maria)), disc * 0.95) : mix(col, col * mix(u.disc.rgb, float3(1), 0.10) * (0.90 + 0.12 * grain + 0.10 * maria), disc * mix(0.97, 0.62, smoothstep(-0.05, 0.10, m.y)));

        // 倒影只看得見近的幾層；低畫質再少一層。
        int first = (soft > 0 ? 2 : inkLayers - 1) - (fine ? 0 : 1);
        for (int k = first; k >= 0; k--) {
            const device float *h = s.ridges + k * inkSamples;
            float x = clamp(p.x / s.aspect, 0.0, 1.0) * (inkSamples - 1);
            int i = min(int(x), inkSamples - 2);
            float height = mix(h[i], h[i + 1], x - i);
            float d = p.y - (inkWater - height);
            if (d < -0.05) continue;
            float perSample = s.aspect / (inkSamples - 1);
            float steep = (h[min(i + 2, inkSamples - 1)] - h[max(i - 1, 0)]) / (3 * perSample);
            const device float *even = h + inkLayers * inkSamples;
            float lean = (even[min(i + 13, inkSamples - 1)] - even[max(i - 12, 0)]) / (25 * perSample);
            float under = p.y - (inkWater - mix(even[i], even[i + 1], x - i));
            float far = float(k) / (inkLayers - 1), weight = mix(1.0, 0.30, pow(far, 0.75));
            // 毛筆的邊不是完美的線：沿著紙的顆粒咬進咬出。
            d += (grain - 0.5) * 0.010 * (1 - 0.5 * far);
            // 前兩層稜線上的小樹：一簇簇直立的墨點。
            if (fine && k < 2) {
                float cell = 0.0125 + 0.004 * k, id = floor(p.x / cell);
                float2 rnd = hash22(float2(id, k * 13.0 + 5));
                float grove = smoothstep(0.50, 0.62, s.noise.sample(inkTiled, float2(p.x * 0.55 + k * 0.4, 0.37), level(0)).r) * smoothstep(1.5, 0.6, abs(steep)) * step(0.22, rnd.x);
                float2 q = float2((fract(p.x / cell) - 0.5) * cell, d);
                float tall = (0.003 + 0.011 * rnd.y * rnd.y) * grove;
                d = max(d, tall * (2 * sqrt(max(0.0, 1 - pow(q.x / (cell * 0.52), 2))) - 1) + q.y);
            }
            float edge = s.texel * 0.75 * sqrt(1 + steep * steep) + soft + 0.0012 + 0.003 * far;
            float cover = smoothstep(-edge, edge, d);
            if (cover <= 0) continue;
            d = max(d, 0.0);

            // 山體：從峰頂往外散開的座標，讓皺褶與皴筆順著山勢下來；分母讓峰下的線只會靠攏、不會交叉成拱形。
            float span = 16 * perSample, bow = (even[min(i + 16, inkSamples - 1)] - 2 * even[i] + even[max(i - 16, 0)]) / (span * span);
            float fall = max(under, 0.0) * 0.46;
            float2 q = float2(p.x + clamp(lean, -2.6, 2.6) * fall / (1 + max(-bow, 0.0) * fall), under);
            float2 shift = float2(k * 0.371, k * 0.233);
            float fold = ink_tap(s, q * float2(0.95, 0.42) + shift, 0.95).b;
            float lit = fine ? ink_tap(s, (q + float2(0.012, 0.004)) * float2(0.95, 0.42) + shift, 0.95).b : 0.52;
            float shade = saturate(0.42 + (fold - lit) * 3.4 + (0.62 - fold) * 0.9);

            float fog = p.y + (s.noise.sample(inkTiled, float2(p.x * 0.30 - t * inkDrift(216.0 + 86.0 * k), p.y * 0.85 + k * 0.31 + t * inkDrift(65.0)), level(0)).r - 0.5) * (fine ? 0.34 : 0.26);
            // 霧本身也有濃淡：一縷一縷橫著走。
            float veil = s.noise.sample(inkTiled, float2(p.x * 0.42 - t * inkDrift(302.0 + 108.0 * k), p.y * 1.9 + k * 0.43), level(0)).r;
            float foot = inkWater - mix(0.045, 0.235, far);
            float mist = smoothstep(foot - 0.13, foot + 0.035, fog - wind.x * 0.30);

            float2 calm = surging ? ink_calm(s, p, float(k)) : float2(0);
            if (surging) mist = smoothstep(foot - 0.13, foot + 0.035, fog - wind.x * 0.30 + calm.x * mix(0.16, 0.24, far));

            float top = exp(-d / 0.0055), upper = exp(-d / 0.045), body = exp(-d / 0.20);
            float density = (top * 0.85 + upper * 0.52 + body * 0.34) * (0.45 + 0.95 * shade);
            if (fine) {
                // 披麻皴：很窄很長的筆觸，陰面密、陽面疏，乾筆處露出紙。
                float hemp = ink_tap(s, q * float2(finest ? 2.9 : 2.2, 0.17) + shift, finest ? 2.9 : 2.2).g;
                density += smoothstep(0.50, 0.74, hemp + 0.13 * shade) * (0.12 + 0.62 * shade) * body * (1 - 0.6 * far);
                if (finest && k < 3) {
                    // 苔點。
                    float moss = ink_tap(s, q * float2(1.5, 1.7) + shift.yx, 1.7).a;
                    density += smoothstep(0.66, 0.74, moss) * upper * 0.75;
                }
            }
            density *= weight * (0.80 + 0.40 * grain) * (1 + 0.14 * u.beat.x * (1 - far));
            density += (top * 1.1 + upper * 0.80) * wind.y * mix(1.0, 0.5, far);
            if (surging) {
                // 墨變淡、山往紙裡退，遠的退得多；重新染開時前緣是一道濕邊。
                density *= 1 - 0.45 * calm.x;
                density += calm.y * (0.55 + 0.9 * upper) * (0.5 + 0.8 * grain);
                cover *= 1 - calm.x * mix(0.62, 0.90, far);
            }
            // 礦物顏料：山頭石青石綠，薄薄一層，山腰就化掉。
            float glaze = exp(-d / 0.13) * (0.62 + 0.55 * (1 - shade)) * mix(1.0, 0.62, far);
            float3 mineral = mix(u.mineral[min(k / 2, 2)].rgb, u.mineral[min((k + 1) / 2, 2)].rgb, saturate(d * 5 + fold - 0.4));
            float3 rock;
            if (s.indigo) {
                float3 deep = paper * mix(0.62, 0.95, far);
                rock = mix(deep, mineral * (0.72 + 0.5 * grain), saturate(glaze) * 0.80);
                rock = mix(rock, u.ink.rgb, 1 - exp(-density * 0.95));
            } else {
                rock = ink_apply(mix(paper, mistTone, 0.4), mineral, glaze * mix(0.62, 0.90, far), false);
                rock = ink_apply(rock, u.ink.rgb, density * 0.72, false);
            }
            col = mix(col, mix(rock, mix(paper, mistTone, 0.35 + 1.30 * smoothstep(0.30, 0.72, veil)), mist), cover);
        }
        return col;
    }

    // 水：倒影壓短、往下淡去，幾道橫筆，雨點的漣漪。
    float3 ink_lake(thread const InkScene &s, float2 p, float3 paper, float grain, float2 wind, bool surging) {
        constant InkUniforms &u = s.u;
        float depth = (p.y - inkWater) / (1 - inkWater), t = u.clock.x;
        float2 bend = float2(0);
        float line = 0;
        for (int i = 0; i < 8; i++) {
            float4 ring = u.rings[i];
            if (ring.w <= 0) continue;
            float2 v = (p - float2(ring.x * s.aspect, ring.y)) * float2(1, 3.0);
            float r = length(v), front = 0.018 + 0.16 * (1 - exp(-ring.z * 2.6)), fade = ring.w * pow(1 - ring.z / 0.95, 1.5);
            float near = (r - front) / (0.0055 + 0.010 * ring.z);
            line += fade * (exp(-near * near) + 0.5 * exp(-pow((r - front * 0.52) / 0.006, 2)));
            bend += v / max(r, 0.01) * exp(-near * near * 0.4) * fade * 0.010;
        }
        float ripple = ink_tap(s, float2(p.x * 0.55 + t * inkDrift(216.0), p.y * 3.1 - t * inkDrift(475.0)), 3.1).r - 0.5;
        float2 q = float2(p.x + ripple * (0.020 + 0.055 * depth) * (1 + 0.7 * u.beat.z) + bend.x, inkWater - (p.y - inkWater) * 1.75 + bend.y);
        float3 mirror = ink_landscape(s, q, paper, 0.5, 0.004 + 0.012 * depth, wind, surging);
        float3 tone = s.indigo ? mix(paper * 0.86, u.mineral[1].rgb, 0.12) : ink_apply(paper, u.mineral[1].rgb, 0.09, false);
        float3 col = mix(mirror, tone, 0.34 + 0.46 * depth);
        // 橫筆：近水處少，越近岸越長。
        float dash = ink_tap(s, float2(p.x * 0.21 + t * inkDrift(86.0), p.y * 5.3), 5.3).g;
        float strokes = smoothstep(0.60, 0.74, dash) * (0.25 + 0.75 * depth) * (0.6 + 0.8 * grain);
        col = ink_apply(col, u.ink.rgb, strokes * (s.indigo ? 0.26 : 0.17), s.indigo);
        return ink_apply(col, u.ink.rgb, min(line, 1.4) * (s.indigo ? 0.52 : 0.34), s.indigo);
    }

    // 灑金：造紙時撒上的碎金箔，高頻打擊時零星幾片閃一下。p 的單位是 pt。
    inline float3 ink_flecks(float3 paper, float2 p, constant InkUniforms &u) {
        const float cell = 8.5;
        float2 id = floor(p / cell), a = hash22(id + 3.7), b = hash22(id + 91.3);
        if (b.x > 0.42) return paper;
        float size = 0.28 + 0.85 * b.y * b.y;
        float2 v = p - (id + 0.18 + 0.64 * a) * cell;
        float turn = a.x * 6.0;
        v = float2(cos(turn) * v.x - sin(turn) * v.y, sin(turn) * v.x + cos(turn) * v.y);
        float edge = 0.55 / (u.view.z * u.view.w), d = max(max(abs(v.x), abs(v.y) * 1.5), abs(v.x) * 0.8 + abs(v.y)) - size;
        float glint = step(0.62, fract(a.y * 7.0 + b.y * 3.0)) * u.beat.y;
        bool indigo = u.clock.w > 0.5;
        float3 leaf = indigo ? u.ink.rgb : mix(paper, float3(0.80, 0.62, 0.30), 0.75);
        return mix(paper, leaf, smoothstep(edge, -edge, d) * ((indigo ? 0.34 : 0.42) + 0.6 * glint));
    }

    inline float4 ink_picture(FullscreenOut in, constant InkUniforms &u, const device float *ridges, texture2d<float> paperMap, texture2d<float> frameMap,
                              texture2d<float> noise, texture2d<float> arrival, texture2d<float> art, bool surging) {
        uint2 pixel = uint2(in.position.xy);
        float4 sheet = paperMap.read(pixel), frame = frameMap.read(pixel);
        if (sheet.a <= 0.002) return frame;
        InkScene s = { u, ridges, noise, u.sheet.z / u.sheet.w, 1.0 / u.sheet.w, u.clock.w > 0.5 };
        float2 p = (in.position.xy - u.sheet.xy) / u.sheet.w;
        sheet.rgb = ink_flecks(sheet.rgb, in.position.xy / (u.view.z * u.view.w), u);
        float3 col = sheet.rgb;
        // 畫心之內才有墨；靠近邊緣留一點乾。
        float inset = min(p.x, s.aspect - p.x) - 0.008;
        if (inset > 0) {
            float grain = noise.sample(inkTiled, p * 2.3, level(log2(max(1.0, 2.3 * 512 * s.texel)))).a;
            float2 wind = ink_wind(s, p);
            float3 painted;
            if (p.y < inkWater) {
                painted = ink_landscape(s, p, sheet.rgb, grain, 0, wind, surging);
            } else {
                painted = ink_lake(s, p, sheet.rgb, grain, wind, surging);
            }
            // 水岸交界處的一抹霧。
            float bank = exp(-pow((p.y - inkWater) / 0.030, 2));
            painted = mix(painted, s.indigo ? mix(sheet.rgb, u.mist.rgb, 0.50) : mix(sheet.rgb, u.mist.rgb, 0.5), bank * 0.80 * saturate(1 - wind.x));

            // 小舟與倒影。
            float2 b = p - float2(u.boat.x * s.aspect, u.boat.y + u.boat.z);
            float c = cos(u.boat.w), n = sin(u.boat.w);
            float2 v = float2(c * b.x + n * b.y, c * b.y - n * b.x) / float2(0.175, 0.0875);
            float lod = log2(max(1.0, 512 * s.texel / 0.175));
            if (max(abs(v.x), abs(v.y)) < 0.5) painted = ink_apply(painted, u.ink.rgb, art.sample(inkArt, float2(0.75 + v.x * 0.5, 0.25 + v.y * 0.5), level(lod)).r * 1.25, s.indigo);
            float2 w = float2(v.x + (noise.sample(inkTiled, float2(p.x, p.y * 4 - u.clock.x * 0.03), level(1)).r - 0.5) * 0.22, 0.88 - v.y);
            if (abs(w.x) < 0.5 && abs(w.y) < 0.5 && v.y > 0.42) {
                painted = ink_apply(painted, u.ink.rgb, art.sample(inkArt, float2(0.75 + w.x * 0.5, 0.25 + w.y * 0.5), level(lod + 1.2)).r * 0.42, s.indigo);
            }
            // 右下的坡岸與古松：先壓一層底色，遠山才不會透過來。
            float2 a = (p - float2(s.aspect - 0.70, 0.31)) / 0.70;
            if (a.x > 0 && a.y > 0) {
                float pine = art.sample(inkArt, float2(a.x * 0.496, a.y * 1.0), level(log2(max(1.0, 512 * s.texel / 0.70)))).r;
                float solid = smoothstep(0.03, 0.40, pine);
                if (surging) {
                    float left = 1 - 0.78 * ink_calm(s, p, 0.3).x;
                    pine *= left;
                    solid *= left;
                }
                if (s.indigo) {
                    painted = mix(painted, mix(sheet.rgb * 0.55, u.mineral[0].rgb, 0.40), solid * 0.88);
                    painted = mix(painted, u.ink.rgb, smoothstep(0.45, 1.0, pine) * (0.62 + 0.3 * grain));
                } else {
                    painted = ink_apply(mix(painted, sheet.rgb, solid * 0.6), u.mineral[0].rgb, solid * 0.25, false);
                    painted = ink_apply(painted, u.ink.rgb, pine * (0.95 + 0.35 * grain), false);
                }
            }
            // 落下的墨；邊緣再順著紙上看得見的細毛咬進咬出。
            float hair = u.clock.z < 0.5 ? 0 : ink_tap(s, float2(p.x * 0.8 + p.y * 0.5, p.y * 3.4 - p.x * 1.1), 3.4).g - 0.5;
            for (int i = 0; i < 5; i++) {
                float4 spot = u.blooms[i * 2], look = u.blooms[i * 2 + 1];
                if (look.x <= 0) continue;
                float2 drop = ink_bloom(p, spot, look, arrival, s.aspect, hair);
                if (drop.x <= 0) continue;
                // 大場面進行時，平常的墨滴退成淡墨，不跟主角搶。
                if (surging && u.veil.z > 0) drop.x *= mix(0.40, 1.0, smoothstep(1.7, 2.35, u.veil.y));
                float3 tint = mix(u.ink.rgb, u.mineral[int(look.w * 2.99)].rgb, (s.indigo ? 0.25 : 0.55) * drop.y);
                painted = ink_apply(painted, tint, drop.x * (0.85 + 0.3 * grain) * (s.indigo ? 1.35 : 0.95), s.indigo);
            }
            if (surging) {
                // 屏息：四周暗下去，只留小舟一帶的光。
                float away = length((p - float2(0.545 * s.aspect, 0.70)) * float2(0.72, 1));
                painted *= 1 - (s.indigo ? 0.50 : 0.24) * u.veil.x * smoothstep(0.30, 1.15, away) * (u.veil.z > 0 ? 1 - smoothstep(0.0, 0.5, u.veil.y) : 1.0);
            }
            if (surging) painted = ink_paint_stroke(s, painted, p, sheet.rgb, grain, hair, arrival);
            // 朱印。
            float2 seal = (p - float2(0.075, 0.875)) / 0.092;
            if (max(abs(seal.x), abs(seal.y)) < 0.5) {
                float stamp = art.sample(inkArt, float2(0.625 + seal.x * 0.25, 0.75 + seal.y * 0.5), level(log2(max(1.0, 256 * s.texel / 0.092)))).r;
                painted = mix(painted, float3(0.74, 0.150, 0.105) * (0.90 + 0.25 * grain), stamp * (0.78 + 0.25 * grain));
            }
            col = mix(col, painted, smoothstep(0.0, 0.012, inset));
        }
        float alpha = 0.965 * sheet.a;
        return dither(float4(saturate(col) * alpha, alpha) + frame * (1 - sheet.a), in.position.xy);
    }

    fragment float4 ink_scene(FullscreenOut in [[stage_in]], constant InkUniforms &u [[buffer(0)]], const device float *ridges [[buffer(1)]],
                              texture2d<float> paperMap [[texture(0)]], texture2d<float> frameMap [[texture(1)]], texture2d<float> noise [[texture(2)]],
                              texture2d<float> arrival [[texture(3)]], texture2d<float> art [[texture(4)]]) {
        return ink_picture(in, u, ridges, paperMap, frameMap, noise, arrival, art, false);
    }
    // 張力與爆點專用；平常不付這份成本，畫面也逐像素不變。
    fragment float4 ink_drop_scene(FullscreenOut in [[stage_in]], constant InkUniforms &u [[buffer(0)]], const device float *ridges [[buffer(1)]],
                                   texture2d<float> paperMap [[texture(0)]], texture2d<float> frameMap [[texture(1)]], texture2d<float> noise [[texture(2)]],
                                   texture2d<float> arrival [[texture(3)]], texture2d<float> art [[texture(4)]]) {
        return ink_picture(in, u, ridges, paperMap, frameMap, noise, arrival, art, true);
    }

    // MARK: 飛鳥與飛墨
    struct InkSprite { float4 place, look; };
    struct InkSpriteOut { float4 position [[position]]; float2 p; float4 look [[flat]]; float pixel [[flat]]; };
    vertex InkSpriteOut ink_sprite_vertex(uint id [[vertex_id]], uint instance [[instance_id]], constant InkUniforms &u [[buffer(0)]],
                                          const device InkSprite *sprites [[buffer(1)]]) {
        InkSprite s = sprites[instance];
        float2 corner = float2(id & 1, id >> 1) * 2 - 1;
        float size = max(s.place.z * u.sheet.w, 0.8);
        float2 extent = size * (s.look.x > 0.5 ? float2(1.3 * s.look.w, 1.3) : float2(1.25)), local = corner * extent;
        float c = cos(s.place.w), n = sin(s.place.w);
        float2 centre = u.sheet.xy + s.place.xy * u.sheet.zw, at = centre + float2(c * local.x - n * local.y, n * local.x + c * local.y);
        InkSpriteOut out;
        out.position = float4(at / u.view.xy * float2(2, -2) + float2(-1, 1), 0, 1);
        out.p = local / size;
        out.look = s.look;
        // 飛到畫心邊緣前淡掉。
        float2 inside = min(s.place.xy, 1 - s.place.xy) * float2(u.sheet.z / u.sheet.w, 1);
        out.look.z *= smoothstep(0.0, 0.07, min(inside.x, inside.y));
        out.pixel = 1 / size;
        return out;
    }
    fragment float4 ink_sprite_fragment(InkSpriteOut in [[stage_in]], constant InkUniforms &u [[buffer(0)]]) {
        float cover;
        if (in.look.x > 0.5) {
            float2 v = in.p / float2(in.look.w, 1);
            float r = length(v);
            cover = smoothstep(1.0, 0.72 - in.pixel, r);
        } else {
            // 兩筆寫成的鳥：翅膀從身體往外彎，下拍時翅尖壓低。
            float beat = sin(in.look.y * TAU), side = abs(in.p.x);
            float lift = 0.40 * beat + 0.20;
            float arc = -lift * side * 1.5 + side * side * (0.62 * lift + 0.22);
            float thick = 0.115 * (1 - smoothstep(0.1, 1.0, side)) + 0.030;
            float wing = abs(in.p.y - arc) - thick;
            float body = length((in.p - float2(0.03, 0.02)) * float2(0.55, 1.5)) - 0.17;
            float soft = max(in.pixel, 0.05);
            cover = smoothstep(soft, -soft * 0.4, min(side < 1.0 ? wing : 1.0, body));
        }
        float a = cover * in.look.z * 0.92;
        return float4(u.ink.rgb * a, a);
    }
    """
}
