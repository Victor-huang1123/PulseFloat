/// 雪夜的 MSL（自動接在 `GPUShaders.common` 後面）。烘焙的部分在 `SnowSceneShaders`，每幀的光、雪與粒子在這裡。
enum SnowShaders {
    static let source = GPUShader(shared + bake + frame + weather + sleigh + season)

    static let shared = """
    // 與 Swift 的 SnowView 逐位元相同。長度都是設計點（畫面高 155）。
    struct SnowView {
        float4 frame;   // 寬、155、上方留白、每設計點的像素數
        float4 hero;    // 聖誕樹：x、根部 y、高、半寬
        float4 star;    // 星星 x、y、亮度、爆點光環的半徑（沒有時 −1）
        float4 cabin;   // 地基 x、y、比例、窗光 0…1
        float4 air;     // 雪的能見度、密度、落下的相位、橫移的相位（相位以 64 為一圈）
        float4 mood;    // 畫質 0…2、動態強度、張力、有音樂的程度
        float4 drop;    // 經過秒數、強度、極光的亮度、煙的相位（以 64 為一圈）
        float4 meteor;  // 進度 0…1（沒有時 −1）、種子、強度、—
        float4 sky;     // 地平線的霧色
        float4 gold;    // 星星與窗的暖光
        float4 tones[3]; // 配色低／中／高；第一個的 a 是 0 表示中性配色
    };

    // 稜線高度（與 SnowLayout.line 相同）；q 是 0…1 的橫向位置。
    inline float snow_line(int layer, float q) {
        if (layer == 0) return 98 - 8 * q + 3 * sin(q * 9 + 1);
        if (layer == 1) return 110 - 10 * q + 3.5 * sin(q * 6.2 + 0.6);
        if (layer == 2) return 122 - 8 * q + 2.6 * sin(q * 5 + 2.2);
        return 141 - 3 * q + 2.4 * sin(q * 7.5 + 4);
    }
    inline float2 scene_point(float2 pixel, constant SnowView &V) { return pixel / V.frame.w - float2(0, V.frame.z); }
    inline float4 scene_position(float2 p, constant SnowView &V) {
        float2 ndc = (p + float2(0, V.frame.z)) / float2(V.frame.x, V.frame.y + 2 * V.frame.z) * 2 - 1;
        return float4(ndc.x, -ndc.y, 0, 1);
    }
    // 整個場景像玻璃雪景一樣在上緣與兩側淡出；輪廓略微起伏，不是一個矩形。
    inline float vignette(float2 p, constant SnowView &V) {
        float2 q = float2((p.x / V.frame.x) * 2 - 1, p.y);
        float corner = smoothstep(66.0, -6.0, q.y) * 0.13 + smoothstep(118.0, 152.0, q.y) * 0.10;
        float side = 1 - smoothstep(0.82, 0.99, abs(q.x) + corner + 0.045 * (vnoise(float2(q.y * 0.05, q.x > 0 ? 4.0 : 9.0)) - 0.5));
        return side * smoothstep(-1.0, 26.0, q.y + 10 * (1 - q.x * q.x));
    }
    """

    static let frame = """

    // MARK: 發光的小東西（燈泡、吊飾、星星、電線、雪面的光池）
    struct Sprite { float4 place, look, color; };   // 中心 xy 與半徑 xy；軸向 cos sin、種類、種子；顏色與亮度
    struct SpriteOut { float4 position [[position]]; float2 uv; float4 look [[flat]]; float4 color [[flat]]; float size [[flat]]; };

    vertex SpriteOut snow_sprite_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant Sprite *sprites [[buffer(0)]], constant SnowView &V [[buffer(1)]]) {
        Sprite s = sprites[iid];
        float2 c = float2(vid & 1, vid >> 1) * 2 - 1, d = c * s.place.zw;
        SpriteOut out;
        out.position = scene_position(s.place.xy + float2(d.x * s.look.x - d.y * s.look.y, d.x * s.look.y + d.y * s.look.x), V);
        out.uv = c; out.look = s.look; out.color = s.color; out.size = s.place.w * V.frame.w;
        return out;
    }

    // 光與光池（加法，畫在半解析度的光貼圖）。
    fragment float4 snow_light_fragment(SpriteOut in [[stage_in]]) {
        float r = dot(in.uv, in.uv);
        float k = saturate(1 - r);
        return float4(in.color.rgb * in.color.a * k * k, 0);
    }

    inline float4 lit(float3 c, float a) { return float4(min(c, 1.0) * a, a); }
    // 發光而且要在淺色桌布上看得見：alpha 跟著最亮的通道走。
    inline float4 glowing(float3 c) { c = softClip(c); return float4(c, max(c.r, max(c.g, c.b))); }

    fragment float4 snow_sprite_fragment(SpriteOut in [[stage_in]]) {
        float2 p = in.uv; float kind = in.look.z, seed = in.look.w, power = in.color.a;
        float3 tone = in.color.rgb; float px = 1.4 / max(1.0, in.size);
        if (kind < 0.5) {               // 電線
            return lit(float3(0.035, 0.045, 0.075) + tone * power * 0.1, smoothstep(1.0, 0.3, abs(p.y)) * 0.9);
        }
        if (kind < 1.5) {               // 玻璃燈泡：燈頭在上，梨形玻璃
            float2 q = float2(p.x, p.y);
            float neck = mix(0.34, 0.80, smoothstep(-0.62, 0.16, q.y));
            float glass = q.y < 0.16 ? abs(q.x) - neck : length(float2(q.x, (q.y - 0.16) * 0.98)) - 0.80;
            glass = max(glass, -0.62 - q.y);
            float cap = sdBox(q - float2(0, -0.76), float2(0.30, 0.20), 0.08);
            float body = smoothstep(px, -px, glass), metal = smoothstep(px, -px, cap);
            float rim = smoothstep(-0.34, -0.02, glass);
            float heart = exp(-dot(q - float2(0, 0.16), (q - float2(0, 0.16)) * float2(5.5, 3.2)));
            float3 c = tone * (0.10 + 0.16 * rim) + tone * power * (0.40 + 0.85 * heart) + mix(tone, float3(1), 0.72) * power * heart * heart * 0.85;
            c += float3(0.75, 0.86, 1.0) * 0.55 * smoothstep(0.24, 0.05, length((q - float2(-0.34, -0.05)) * float2(1.0, 0.55)));
            float a = body * mix(0.72, 1.0, saturate(power));
            float3 brass = float3(0.42, 0.34, 0.25) * (0.5 + 0.6 * step(0.5, fract(q.y * 7))) * (1.1 - abs(q.x) * 1.8);
            float4 out = float4(min(softClip(c), 1.0) * a, a);
            return out + float4(brass, 1) * metal * (1 - out.a);
        }
        if (kind < 2.5) {               // 樹上的小燈
            float r = length(p);
            float core = smoothstep(0.42, 0.10, r), halo = exp(-r * r * 6.0) * smoothstep(1.0, 0.7, r);
            return glowing(mix(tone, float3(1), 0.55 * core * saturate(power)) * (core * (0.30 + 0.95 * power) + halo * 0.62 * power));
        }
        if (kind < 3.5) {               // 玻璃吊飾
            float r = length(p), a = smoothstep(1.0, 1.0 - 2 * px, r);
            float3 n = float3(p, sqrt(max(0.0, 1 - r * r)));
            float light = saturate(dot(n, normalize(float3(0.45, -0.62, 0.65))));
            float3 c = tone * (0.10 + 0.62 * light) + tone * 0.38 * pow(1 - n.z, 2.0);
            c += float3(1, 0.96, 0.9) * (0.85 * smoothstep(0.30, 0.08, length(p - float2(0.32, -0.36))) + 0.22 * smoothstep(0.12, 0.0, abs(r - 0.74)) * step(0.1, p.y));
            c += mix(tone, float3(1), 0.4) * power * 0.7;
            return float4(softClip(c), 1) * a;
        }
        if (kind < 4.5) {               // 樹頂的星：立體的五角星，外面是細光芒
            float flare = in.color.a, r = length(p) * seed;       // seed：半徑是星體的幾倍
            float2 q = p * seed;
            float angle = atan2(q.x, -q.y), sector = TAU / 5, turn = fract(angle / sector + 0.5) - 0.5;
            float2 s = r * float2(cos(turn * sector), abs(sin(turn * sector)));
            // 尖角 (1, 0) 到凹角的連線；兩側受光不同，看起來是立體的。
            float2 notch = 0.44 * float2(cos(sector * 0.5), sin(sector * 0.5)), e = normalize(notch - float2(1, 0));
            float body = smoothstep(px * seed * 0.7, -px * seed * 0.7, dot(s - float2(1, 0), float2(e.y, -e.x)));
            float side = turn > 0 ? 1.0 : -1.0;
            float3 facet = mix(tone, float3(1, 0.97, 0.88), 0.45 + 0.28 * side) * (0.74 + 0.20 * side + 0.35 * exp(-r * r * 3) + 0.25 * flare);
            // 光芒：八道，上下左右較長，越遠越細。
            float rays = 0;
            for (int i = 0; i < 4; i++) {
                float t = i * PI / 4; float2 u = float2(cos(t), sin(t));
                float along = abs(dot(q, u)), across = abs(dot(q, float2(-u.y, u.x)));
                float len = (i % 2 == 0 ? 1.0 : 0.52) * seed;
                rays += exp(-across * (3.4 + 9.0 * along / len)) * pow(saturate(1 - along / len), 2.4) * (i % 2 == 0 ? 1.0 : 0.7);
            }
            float glow = 1.25 / (1 + r * r * (1.3 - 0.35 * min(flare, 2.0))) * pow(saturate(1 - length(p)), 1.6);
            float3 c = tone * (rays * (0.16 + 0.85 * flare) + glow * (0.26 + 0.34 * flare));
            c += float3(1, 0.98, 0.93) * rays * rays * 0.35 * flare;
            float4 out = glowing(c);
            return float4(mix(out.rgb, softClip(facet), body), mix(out.a, 1.0, body));
        }
        if (kind < 5.5) {               // 繞著樹往下跑的光圈：正面一道細光，兩側與背面淡掉
            float r = length(p), d = abs(r - 0.86), front = smoothstep(-0.45, 0.55, p.y);
            float width = 0.010 + 0.05 * front;
            float c = exp(-d * d / (width * width)) + 0.32 * exp(-d * 9) * smoothstep(1.0, 0.92, r);
            return glowing(mix(tone, float3(1, 0.97, 0.90), 0.35 * exp(-d * 40)) * c * front * power);
        }
        // 四芒星閃：雪面的冰晶與吊飾的反光
        float2 q = abs(p);
        float cross = exp(-q.y * 16.0) * pow(saturate(1 - q.x), 2.5) + exp(-q.x * 16.0) * pow(saturate(1 - q.y), 2.5);
        float core = exp(-dot(p, p) * 36);
        return glowing(mix(tone, float3(1), 0.45 * core) * (cross * 0.8 + core * 1.3) * power);
    }

    // MARK: 合成：靜態場景 ＋ 燈光照亮雪與枝葉 ＋ 極光、光環、煙
    inline float3 aurora(float2 p, constant SnowView &V, float clock) {
        float3 sum = 0;
        int curtains = V.mood.x > 1.5 ? 3 : 2;
        for (int i = 0; i < curtains; i++) {
            float k = i, fold = 17 * sin(p.x * 0.0145 * (1 + 0.35 * k) + k * 2.3 + clock * 0.55) + 5 * sin(p.x * 0.047 + clock * 0.9 + k * 4.0);
            float h = 70 - 9 * k + fold - p.y;
            if (h < -8) continue;
            float x = p.x + 0.16 * h + 7 * sin(p.x * 0.05 + k + clock * 0.7);
            float broad = vnoise(float2(x * 0.055 + k * 9, clock * 0.5 + k)), fine = vnoise(float2(x * 0.42, clock * 1.1 + k * 5));
            float ray = broad * broad * (0.45 + 0.9 * fine);
            float body = smoothstep(-7.0, 5.0, h) * exp(-max(0.0, h) / (14 + 34 * broad));
            float hem = exp(-abs(h - 1.0) / 2.6) * 0.40;
            float3 c = mix(V.tones[0].rgb, V.tones[1].rgb, saturate(h / 26 + 0.25 * k));
            c = mix(c, V.tones[2].rgb, saturate(h / 58 - 0.15 + 0.2 * k));
            // 冷色的配色在下緣透一點極光本來的青綠。
            float cool = saturate((V.tones[1].b - V.tones[1].r) * 1.6) * V.tones[0].a;
            c = mix(c, float3(0.30, 1.0, 0.74), cool * 0.46 * exp(-max(0.0, h) / 13));
            sum += c * (body * 1.75 + hem * (0.5 + 1.2 * fine)) * ray * (1.0 - 0.22 * k);
        }
        return sum;
    }

    // 大鼓的光沿雪面往外擴的一圈，以及沿樹往下掃的一道；回傳照在雪與枝葉上的光量。
    inline float2 kick_light(float2 p, constant SnowView &V, constant GPUAudio &audio) {
        float ground = 0, tree = 0;
        float2 q = p - V.hero.xy;
        float r = length(q * float2(1, 3.6)), side = smoothstep(V.hero.w * 1.1, V.hero.w * 0.5, abs(q.x));
        for (int i = 0; i < 6; i++) {
            float4 k = audio.kicks[i];
            if (k.y <= 0 || k.x > 0.62) continue;
            float t = k.x + 0.035, force = k.y * k.y, front = 34 + 420 * t / (1 + 0.7 * t), d = r - front;
            float wide = d > 0 ? 20.0 : 42.0;
            ground += force * exp(-d * d / (wide * wide)) * pow(saturate(1 - k.x / 0.62), 1.5);
            float run = 1 - min(1.0, t / 0.44), y = -V.hero.z * (1 - 1.12 * (1 - run * run)), e = q.y - y;
            float tall = e > 0 ? 7.0 : 17.0;
            tree += force * exp(-e * e / (tall * tall)) * side * saturate(1 - k.x / 0.5);
        }
        return min(float2(ground * smoothstep(-34.0, -8.0, q.y), tree), 1.4) * V.mood.y;
    }

    inline float smoke(float2 p, float phase) {
        float up = -p.y;
        if (up < -1 || up > 46) return 0;
        float2 warp = float2(vnoise(float2(p.x * 0.05, up * 0.055 - phase)), vnoise(float2(p.x * 0.05 + 7, up * 0.055 - phase + 3))) - 0.5;
        float centre = 0.006 * up * up + warp.x * (3 + 0.42 * up);
        float wide = 1.3 + 0.15 * up;
        float d = (p.x - centre) / wide;
        float curl = 0.45 + 0.95 * vnoise(float2(p.x * 0.22 + warp.y * 5, up * 0.16 - phase * 2.2));
        return exp(-d * d) * curl * smoothstep(-1.0, 2.0, up) * pow(saturate(1 - up / 46), 1.5);
    }

    fragment float4 snow_composite_fragment(FullscreenOut in [[stage_in]], constant SnowView &V [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]],
                                            texture2d<float> scene [[texture(0)]], texture2d<float> matter [[texture(1)]],
                                            texture2d<float> soft [[texture(2)]], texture2d<float> pools [[texture(3)]]) {
        float2 p = scene_point(in.position.xy, V);
        float4 base = scene.read(uint2(in.position.xy)), m = matter.read(uint2(in.position.xy));
        float fade = vignette(p, V), cover = base.a * fade;
        // 張力：整片夜色再沉一點，只剩星星。
        float3 c = base.rgb * (1 - 0.34 * V.mood.z);
        float3 glow = soft.sample(linearZero, in.uv).rgb, pool = pools.sample(linearZero, in.uv).rgb;
        float open = saturate(1 - m.g * 5);
        if (V.drop.z > 0) {
            float reach = V.star.w < 0 ? 1e4 : V.star.w * 0.92;
            float gate = smoothstep(reach + 6, reach - 70, abs(p.x - V.star.x));
            float3 veil = aurora(p, V, audio.clock.x) * V.drop.z * gate;
            c += veil * open + veil * m.r * 0.10;
        }
        float3 lamp = 1 - exp(-(glow * 1.05 + pool * 1.25));
        c += lamp * m.r * (0.50 + 1.4 * c);
        c += glow * 0.20;
        if (audio.beat.x > 0 || V.mood.w > 0) {
            float2 beat = kick_light(p, V, audio);
            float near = smoothstep(0.55, 0.62, m.g);
            // 暖光照在藍色的雪上直接相加會變成粉紅，所以往被照亮的雪色混過去。
            float3 warm = mix(V.gold.rgb * float3(1.0, 0.80, 0.52), V.tones[0].rgb * 0.92, smoothstep(50.0, 210.0, abs(p.x - V.hero.x)));
            c = mix(c, warm * min(1.2, (luma(c) * 1.25 + 0.30) / max(0.2, luma(warm))), saturate(0.66 * beat.x * near * m.r * smoothstep(0.02, 0.22, luma(c))));
            c += m.r * beat.y * V.gold.rgb * float3(1, 0.84, 0.58) * 0.75 * smoothstep(0.84, 0.90, m.g);
        }
        if (V.mood.x > 1.5) {
            // 高畫質：新雪的細晶，被燈照到才閃。
            float2 cell = floor(p / float2(1.7, 1.2)), at = (cell + 0.5 + 0.5 * (hash22(cell) - 0.5)) * float2(1.7, 1.2);
            float pick = hash21(cell + 57.0), twinkle = mix(0.55, 0.5 + 0.5 * sin(audio.clock.x * floor(3 + 4 * pick) + pick * 400), V.mood.w);
            float grain = step(0.86, pick) * smoothstep(0.42, 0.10, length(p - at)) * twinkle * smoothstep(0.55, 0.62, m.g) * (1 - smoothstep(0.86, 0.90, m.g));
            c += (lamp * 0.9 + float3(0.10, 0.13, 0.20)) * grain * smoothstep(0.80, 0.90, m.r);
        }
        // 窗光：中心偏黃、邊緣偏橘。
        float pane = m.b;
        c = mix(c, mix(V.gold.rgb * float3(0.98, 0.72, 0.42), V.gold.rgb * float3(1.0, 0.95, 0.80), smoothstep(0.6, 1.0, pane)) * (0.22 + 0.86 * V.cabin.w), saturate(pane * 2) * 0.96);
        if (V.star.w >= 0) {
            // 爆點的光環：一圈細光掃過，經過的樹與雪被照亮。
            float d = length((p - V.star.xy) * float2(1, 1.18)) - V.star.w, power = V.drop.y * exp(-V.drop.x * 2.1) * smoothstep(12.0, 40.0, V.star.w);
            float shell = exp(-abs(d) / 1.5) + 0.42 * exp(-max(0.0, -d) / 20) * step(d, 0.0) * smoothstep(0.0, 26.0, V.star.w);
            float3 tint = mix(V.gold.rgb, V.tones[1].rgb, saturate(V.star.w / 210));
            c += tint * shell * power * (0.42 * open + 1.15 * m.r);
            // 星星迸開的長光芒，隨光環伸長、很快變淡。
            float2 q = p - V.star.xy; float r = length(q); float2 way = q / max(r, 0.01);
            float beam = pow(vnoise(way * 6.0 + 30), 3.0) * 1.9 + pow(vnoise(way * 19.0 + 90), 5.0) * 1.7;
            c += V.gold.rgb * beam * exp(-r / (26 + 0.55 * V.star.w)) * smoothstep(4.0, 16.0, r) * V.drop.y * exp(-V.drop.x * 5.5) * (0.85 * open + 0.55 * m.r);
        }
        float moving = smoke((p - V.cabin.xy) / V.cabin.z - float2(12, -38), V.drop.w * 0.5), still = V.air.x < 1 ? smoke((p - V.cabin.xy) / V.cabin.z - float2(12, -38), 1.7) : 0;
        float puff = mix(still, moving, V.air.x) * 0.95;
        c = mix(c, float3(0.34, 0.42, 0.62) + V.gold.rgb * 0.10, saturate(puff) * 0.62);
        // 邊緣的夜色往藍提一點：疊在淺色桌布上才不會是灰邊。
        c = mix(c, max(c, V.sky.rgb * float3(0.75, 1.0, 1.35)), smoothstep(1.0, 0.25, fade) * 0.45 * open * base.a);
        c = softClip(c) * fade;
        float peak = max(c.r, max(c.g, c.b));
        return dither(float4(c, max(cover * mix(0.93, 1.0, m.g), peak)), in.position.xy);
    }
    """
}
