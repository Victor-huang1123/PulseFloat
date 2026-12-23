import simd

/// 「星圖」的 uniform，與 MSL 的 `StarUniforms` 逐位元相同（全部是 float4）。
struct StarUniforms: BitwiseCopyable {
    /// `color` 是 `SpaceInk.tint`。
    var audio: GPUAudio
    /// 墨色低／中／高（星體、細線）；第一個的 w 是中性配色的程度。
    var ink0, ink1, ink2: SIMD4<Float>
    /// 尺寸單位（155 pt 高時為 1）、每 pt 像素數、是否縮圖、畫質（0…2）。
    var field: SIMD4<Float>
    /// 黃道：左邊界、寬度（pt）、寬、高（pt）。
    var spine: SIMD4<Float>
    /// 低音星的位置（pt）、大鼓前的引力收縮、大鼓位移。
    var well: SIMD4<Float>
    /// 六道重力波：波源 xy（pt）、經過秒數、強度。
    var wave0, wave1, wave2, wave3, wave4, wave5: SIMD4<Float>
    /// 三顆流星：頭 xy、尾 xy（pt）；以及各自的亮度。
    var meteor0, meteor1, meteor2: SIMD4<Float>
    var meteorLight: SIMD4<Float>
    /// 沿黃道八段的音量：照亮附近的雲氣。
    var zone0, zone1: SIMD4<Float>
    /// 頻率讀數：中心、半寬半高（pt）；沒有讀數時半寬是很大的負值。
    var note: SIMD4<Float>
    /// 希臘字母的中心（每格兩個，pt）；不用的放在很遠的地方。
    var letter0, letter1, letter2, letter3, letter4, letter5: SIMD4<Float>
    /// 爆點的星座圖形；平常全是 0。
    var figure = FigureUniforms()
}

/// 一顆星（instance）。
struct StarInstance: BitwiseCopyable {
    /// 位置（pt）、亮度、閃光。
    var place: SIMD4<Float>
    /// 配色位置、亂數、保留 ×2。
    var look: SIMD4<Float>
}

/// 一條連線（instance）。
struct LinkInstance: BitwiseCopyable {
    /// 兩端位置（pt）。
    var ends: SIMD4<Float>
    /// 光頭進度、尾端進度、透明度、亂數。
    var travel: SIMD4<Float>
    /// 兩端的配色位置、兩端留給星星的空隙（pt）。
    var look: SIMD4<Float>
}

/// 重力波的形狀；CPU（準星、標籤）與 shader 用同一組數字。
enum Ripple {
    /// 傳播速度與波長（以視窗高度為 1）。
    static let speed: Float = 2.7
    static let width: Float = 0.105
    static let life: Float = 1.6

    /// p 處被波推開的位移（pt）。
    static func displacement(_ p: SIMD2<Float>, source: SIMD2<Float>, age: Float, strength: Float, height: Float) -> SIMD2<Float> {
        let q = p - source, r = max(simd_length(q), 0.001), x = (speed * height * age - r) / (width * height)
        guard strength > 0, x > 0, x < 9 else { return .zero }
        let shape = sin(x * 1.45) * exp(-x * 0.52), far = r / (reach(strength) * height)
        let amplitude = strength * exp(-age - far * far) / (1 + r / (1.3 * height)) * height * 0.088 * simd_smoothstep(0, 0.10 * height, r)
        return q / r * (shape * amplitude)
    }

    /// 波能傳多遠（以視窗高度為 1）：重的大鼓橫越整片星空，貝斯的輕拍在低音星附近就平息。
    static func reach(_ strength: Float) -> Float { 0.40 + 3.2 * simd_smoothstep(0.25, 0.95, strength) }
}

enum ConstellationShaders {
    static let source = GPUShader(SpaceShaders.common + """
    struct FigureUniforms { float4 place, time, look; };
    struct StarUniforms {
        GPUAudio audio;
        float4 ink[3];
        float4 field, spine, well;
        float4 wave[6];
        float4 meteor[3];
        float4 meteorLight;
        float4 zone[2];
        float4 note;
        float4 letter[6];
        FigureUniforms figure;
    };
    struct StarInstance { float4 place, look; };
    struct LinkInstance { float4 ends, travel, look; };

    constant float RIPPLE_SPEED = 2.7;
    constant float RIPPLE_WIDTH = 0.105;

    inline float4 pigment(constant StarUniforms &u, float3 hue, float amount) { return pigment(hue, amount, u.ink[0].w); }

    // 重力波與引力井造成的位移（xy，pt）、波峰的亮度（z）與最前緣的細線（w）。
    inline float4 warp(constant StarUniforms &u, float2 p) {
        float h = u.spine.w;
        float4 sum = 0;
        for (int k = 0; k < 6; k++) {
            float4 w = u.wave[k];
            if (w.w <= 0) continue;
            float2 q = p - w.xy;
            float r = max(length(q), 0.001), x = (RIPPLE_SPEED * h * w.z - r) / (RIPPLE_WIDTH * h);
            if (x <= -1.5 || x >= 9) continue;
            float far = r / ((0.40 + 3.2 * smoothstep(0.25, 0.95, w.w)) * h);
            float fade = w.w * exp(-w.z - far * far), push = fade / (1 + r / (1.3 * h));
            // 先推開、再拉回、逐漸平息（ringdown）。
            float shape = x > 0 ? sin(x * 1.45) * exp(-x * 0.52) : 0;
            sum.xy += q / r * shape * push * h * 0.088 * smoothstep(0.0, 0.10 * h, r);
            // 四極輻射：波前在兩個方向較亮。
            float2 n = q / r;
            float glow = fade / (1 + r / (2.2 * h)) * (0.40 + 0.60 * n.x * n.x);
            sum.z += glow * (bell((x - 0.9) * 0.95) + 0.35 * bell((x - 3.2) * 0.8));
            sum.w += glow * (bell((x - 0.18) * 13.0) + 0.26 * bell((x - 0.75) * 2.0)) * smoothstep(0.05 * h, 0.22 * h, r);
        }
        float2 g = u.well.xy - p;
        float d = max(length(g), 0.001);
        sum.xy += g / d * u.well.z * h * 0.030 * exp(-d / (0.42 * h)) * smoothstep(0.0, 0.08 * h, d);
        return sum;
    }

    inline float spineY(float t) { return 0.5 + 0.17 * sin(5.0265 * t + 0.7) + 0.05 * sin(14.451 * t + 2.1); }
    inline float spineSlope(float t) { return 0.17 * 5.0265 * cos(5.0265 * t + 0.7) + 0.05 * 14.451 * cos(14.451 * t + 2.1); }

    // 沿黃道 t 處的音量 0…1。
    inline float loudness(constant StarUniforms &u, float t) {
        float x = saturate(t) * 7;
        int i = min(int(x), 6);
        return mix(u.zone[i >> 2][i & 3], u.zone[(i + 1) >> 2][(i + 1) & 3], smoothstep(0.0, 1.0, x - float(i)));
    }

    // 地圖的做法：線條在文字周圍斷開（x），雲氣也在附近慢慢變淡（y）。1 是照常，0 是完全讓開。
    inline float2 clearance(constant StarUniforms &u, float2 p) {
        float unit = u.field.x;
        float2 q = max(abs(p - u.note.xy) - u.note.zw, 0.0);
        float near = length(q);
        float2 open = float2(smoothstep(0.0, 3.0 * unit, near), smoothstep(-3.0 * unit, 13.0 * unit, near));
        for (int k = 0; k < 6; k++) {
            float2 a = p - u.letter[k].xy, b = p - u.letter[k].zw;
            float d = sqrt(min(dot(a, a), dot(b, b)));
            open *= float2(smoothstep(3.2 * unit, 6.0 * unit, d), 0.45 + 0.55 * smoothstep(0.0, 13.0 * unit, d));
        }
        return open;
    }

    // 梯度噪聲的 fbm（約 0.2…0.8）：比格點噪聲更像雲絮，沒有水平垂直的稜線。
    inline float gnoise(float2 p) {
        float2 i = floor(p), f = fract(p), w = f * f * f * (f * (f * 6 - 15) + 10);
        float2 a = hash22(i) * 2 - 1, b = hash22(i + float2(1, 0)) * 2 - 1, c = hash22(i + float2(0, 1)) * 2 - 1, d = hash22(i + 1) * 2 - 1;
        return mix(mix(dot(a, f), dot(b, f - float2(1, 0)), w.x), mix(dot(c, f - float2(0, 1)), dot(d, f - 1), w.x), w.y);
    }
    inline float clouds(float2 p, int octaves) {
        float sum = 0, amp = 0.62;
        for (int i = 0; i < octaves; i++) { sum += amp * gnoise(p); p = float2x2(1.62, 1.18, -1.18, 1.62) * p + 13.7; amp *= 0.52; }
        return 0.47 + sum;
    }

    // MARK: 星雲（低解析度）：沿黃道的銀河。只有光、沒有遮光的塵埃：暗帶是留白，雲緣朝光的一側亮起來，
    // 在深色桌布上是被照亮的雲氣，在淺色桌布上是邊緣較濃的水彩。
    fragment float4 nebula(FullscreenOut in [[stage_in]], constant StarUniforms &u [[buffer(0)]]) {
        float2 size = u.spine.zw, p = in.uv * size / size.y;
        float t = u.audio.clock.x * 0.022, along = (in.uv.x * size.x - u.spine.x) / u.spine.y;
        int fine = u.field.w > 1.5 ? 5 : (u.field.w > 0.5 ? 4 : 3);
        float2 drift = float2(t * 0.8, t * 0.15);
        float2 q = float2(clouds(p * 1.5 + drift + 3.1, 3), clouds(p * 1.5 - drift * 0.7 + 11.7, 3)) - 0.47;
        float band = in.uv.y - spineY(along) + q.y * 0.55;
        float core = bell(band / 0.22), wide = bell(band / 0.36);
        float2 at = p * 2.1 + q * 1.7 + drift;
        float n = clouds(at, fine);
        float cloud = smoothstep(0.20, 0.98, n + 0.16 * core - 0.03);
        float lane = smoothstep(0.46, 0.76, clouds(p * float2(2.0, 3.4) + q * 2.4 + 21.0 - drift * 0.5, fine)) * bell(band / 0.17);
        // 絲狀的雲絮：沿著另一層噪聲的稜線亮起來。
        float wisp = 1 - abs(2 * clouds(at * 1.5 + q * 1.2 + 40.0, fine) - 0.94);
        wisp = wisp * wisp * wisp;
        // 迎光面：往左上走一步密度就變稀的地方。
        float rim = saturate((clouds(at, 3) - clouds(at - float2(0.10, 0.17), 3)) * 6.0);
        // 邊界隨雲氣起伏：在碰到視窗邊緣之前就散掉。
        float2 e = min(in.uv, 1 - in.uv) * float2(size.x / size.y, 1);
        float ragged = (n - 0.45) * 0.42 + q.x * 0.30;
        float edge = smoothstep(0.03, 0.46, e.x + ragged) * smoothstep(0.02, 0.32, e.y + ragged * 0.7)
                   * smoothstep(0.0, 0.30, e.x) * smoothstep(0.0, 0.15, e.y);
        float lit = loudness(u, along);
        float gas = cloud * (0.10 + 0.90 * wide) * (1 - 0.94 * lane) * (0.42 + 0.80 * wisp + 0.55 * rim);
        float amount = 1 - exp(-gas * (0.31 + 0.15 * core + 0.17 * lit));
        // 核心偏向配色的低端、外圍偏向高端，邊緣帶一點相鄰的顏色。
        float3 hue = palette3(u.audio.color, saturate(along * 0.86 + 0.10 + q.x * 0.9 - 0.16 * core + 0.20 * (1 - wide)));
        return pigment(u, hue, amount * edge * (1 - 0.30 * u.ink[0].w));
    }

    // MARK: 背景：星雲、視差星塵、被重力波照亮的座標網、黃道、波前、流星
    fragment float4 sky_back(FullscreenOut in [[stage_in]], constant StarUniforms &u [[buffer(0)]], texture2d<float> cloud [[texture(0)]]) {
        float2 size = u.spine.zw, p = in.uv * size;
        float unit = u.field.x, scale = u.field.y, h = size.y, time = u.audio.clock.x, activity = u.audio.clock.z;
        bool small = u.field.z > 0.5;
        float4 w = warp(u, p);
        float2 s = p - w.xy;                       // 背景上被推到 p 的那一點
        float crest = min(w.z, 1.6);
        float2 edgeP = min(p, size - p);
        float edge = smoothstep(0.0, 0.17 * h, edgeP.x) * smoothstep(0.0, 0.12 * h, edgeP.y);

        float4 c = cloud.sample(linearClamp, s / size);
        float2 toWell = p - u.well.xy;
        c = saturate(c * (1 + 0.35 * min(crest, 1.0) + 0.22 * u.well.w * exp(-dot(toWell, toWell) / (0.16 * h * h))));
        if (small) return c;
        float2 room = clearance(u, p);
        float open = room.x;
        c *= 0.25 + 0.75 * room.y;
        // 爆點：張力時雲氣往中央收，圖形出現時退到後面；爆開的瞬間中央亮一下。
        float hush = u.figure.look.y, T = u.figure.time.z;
        if (hush > 0) {
            open = mix(open, 1.0, hush);
            float2 q = p - 0.5 * size;
            float core = exp(-dot(q, q) / (0.20 * h * h));
            c *= mix(1.0, 0.18 + 1.0 * core, T) * (1 - 0.62 * saturate(u.figure.time.y));
            float t = u.figure.time.x, flash = 1.3 * u.figure.look.x * exp(-t * 7.0) + 0.42 * T * T;
            c = over(c, pigment(u, mix(u.audio.color[0].rgb, float3(1), 0.25), flash * exp(-length(q) / ((0.13 + 0.8 * t * u.figure.look.x) * h))));
        }

        // 三層視差裡較遠的兩層：越近的越大、漂得越快。
        for (int layer = 0; layer < 2; layer++) {
            float cell = (layer == 0 ? 8.5 : 21.0) * unit, depth = layer == 0 ? 0.35 : 1.0;
            float2 q = (s + float2(time * 0.85, 5 * sin(time * 0.06)) * depth * unit) / cell + float(layer) * 37.0;
            float2 i = floor(q), f = fract(q);
            float3 r = hash31(i.x * 71.7 + i.y * 157.3 + float(layer) * 311.0);
            float keep = layer == 0 ? 0.34 : 0.55;
            if (r.z > keep) continue;
            float d = length(f - 0.2 - 0.6 * r.xy) * cell / unit;
            float m = r.z / keep, mag = layer == 0 ? 0.20 + 0.26 * m * m : 0.30 + 0.55 * m * m * m;
            float twinkle = 1 + 0.40 * activity * sin(time * (1.5 + 3.5 * r.x) + r.y * TAU);
            float sigma = layer == 0 ? 0.42 : 0.50 + 0.18 * m;
            float light = mag * twinkle * exp(-d * d / (sigma * sigma)) * (1 + 1.8 * crest) * edge;
            c = over(c, pigment(u, mix(palette3(u.audio.color, r.y), float3(1), 0.12), light));
        }

        // 天球座標網：平常是很淡的細線，重力波經過時才顯形、彎曲。
        float3 chart = mix(u.audio.color[1].rgb, u.ink[1].rgb, 0.6);
        float2 pole = float2(0.60 * size.x, -2.1 * h), g = s - pole;
        float ring = length(g) / (0.235 * h), ray = atan2(g.x, g.y) / 0.098;
        float lw = 0.30 * unit;
        float dr = abs(fract(ring) - 0.5) * 0.235 * h, da = abs(fract(ray) - 0.5) * 0.098 * length(g);
        float px = 0.6 / scale;
        float grid = max(1 - smoothstep(lw - px, lw + px, dr), 1 - smoothstep(lw - px, lw + px, da));
        c = over(c, pigment(u, chart, grid * (0.10 + 0.62 * crest) * edge * open));

        // 黃道：虛線加上十倍頻刻度。
        float along = (s.x - u.spine.x) / u.spine.y;
        if (along > -0.04 && along < 1.04) {
            float slope = spineSlope(along) * h / u.spine.y;
            float d = abs(s.y - spineY(along) * h) / sqrt(1 + slope * slope);
            float dash = smoothstep(0.24, 0.30, abs(fract(s.x / (5.2 * unit)) - 0.5));
            float ends = smoothstep(-0.04, 0.04, along) * (1 - smoothstep(0.96, 1.04, along));
            float path = (1 - smoothstep(0.35 * unit - px, 0.35 * unit + px, d)) * dash * ends;
            float tick = 0;
            const float marks[5] = { 0.1104, 0.3377, 0.5585, 0.7793, 0.9543 };
            for (int k = 0; k < 5; k++) {
                float x = abs(along - marks[k]) * u.spine.y;
                tick = max(tick, (1 - smoothstep(0.35 * unit - px, 0.35 * unit + px, x)) * (1 - smoothstep(2.6 * unit, 3.4 * unit, d)));
            }
            float light = max(path * (0.34 + 0.12 * u.audio.bands.x), tick * 0.50) * (1 + 1.2 * crest) * edge * open;
            c = over(c, pigment(u, palette3(u.ink, along), light));
        }

        // 波前本身：一道很薄的光。
        c = over(c, pigment(u, mix(chart, u.audio.color[0].rgb, 0.5), min(w.w, 1.2) * 0.80 * edge));

        for (int k = 0; k < 3; k++) {
            float light = u.meteorLight[k];
            if (light <= 0) continue;
            float2 head = u.meteor[k].xy, tail = u.meteor[k].zw, ba = tail - head, pa = p - head;
            float t = saturate(dot(pa, ba) / max(dot(ba, ba), 1e-4));
            float d = length(pa - ba * t) / unit;
            float glow = light * (pow(1 - t, 1.7) * bell(d / mix(0.95, 0.3, t)) + 0.40 * bell(length(pa) / (2.6 * unit)));
            float heart = light * pow(1 - t, 6.0) * bell(d / 0.45);
            float4 streak = pigment(u, mix(palette3(u.ink, 0.5 + 0.5 * t), float3(1), 0.12 + 0.70 * heart), glow * 1.5 * edge);
            c = over(c, float4(streak.rgb * (1 + 1.6 * heart), streak.a));
        }
        return c;
    }

    // MARK: 連線：一束光從一顆星走到另一顆星，之後留下細線
    struct LinkOut {
        float4 position [[position]];
        float2 at;                    // x 沿線距離（pt）、y 離線距離（pt）
        float crest;
        uint id [[flat]];
        float span [[flat]];
    };
    vertex LinkOut link_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device LinkInstance *links [[buffer(1)]],
                               constant StarUniforms &u [[buffer(0)]]) {
        const device LinkInstance &l = links[iid];
        float2 a = l.ends.xy, b = l.ends.zw, d = b - a;
        float span = max(length(d), 0.01), t = float(vid / 2) / 18.0, side = float(vid & 1) * 2 - 1, half_ = 5.0 * u.field.x;
        float2 dir = d / span, p = a + d * t;
        float4 w0 = warp(u, p), w1 = warp(u, p + dir * 1.5);
        float2 q = p + w0.xy, tangent = normalize(dir * 1.5 + w1.xy - w0.xy);
        q += float2(-tangent.y, tangent.x) * side * half_;
        LinkOut out;
        out.position = float4(q / u.spine.zw * float2(2, -2) + float2(-1, 1), 0, 1);
        out.at = float2(t * span, side * half_);
        out.crest = w0.z;
        out.id = iid;
        out.span = span;
        return out;
    }
    fragment float4 link_fragment(LinkOut in [[stage_in]], const device LinkInstance *links [[buffer(1)]], constant StarUniforms &u [[buffer(0)]]) {
        const device LinkInstance &l = links[in.id];
        float unit = u.field.x, x = in.at.x, y = abs(in.at.y) / unit, head = l.travel.x * in.span, tail = l.travel.y * in.span;
        float gap = u.field.z > 0.5 ? 1.0 : smoothstep(l.look.z, l.look.z + 2.5 * unit, x) * smoothstep(l.look.w, l.look.w + 2.5 * unit, in.span - x);
        float drawn = smoothstep(0.0, 1.5, head - x) * smoothstep(-1.5, 6.0, x - tail);
        float t = saturate(x / in.span);
        float line = bell(y / 0.46);
        // 光頭：正在前進時明亮，抵達後留在線上慢慢暗下來。
        float moving = 1 - smoothstep(0.96, 1.12, l.travel.x);
        float back = max(head - x, 0.0) / unit;
        float comet = moving * exp(-back / 7.0) * (1.6 * bell(y / 0.62) + 0.35 * bell(y / 2.2));
        // 連上之後，微弱的脈光沿線流動。
        float flow = fract(x / (90.0 * unit) - u.audio.clock.x * 0.75 + l.travel.w);
        float pulse = (1 - moving) * u.audio.clock.z * exp(-(1 - flow) * 9.0) * 0.55;
        float light = (line * (0.70 + pulse + 0.7 * in.crest) + comet) * drawn * gap * l.travel.z;
        light *= clearance(u, in.position.xy / u.field.y).x;
        float tone = mix(l.look.x, l.look.y, t);
        float4 c = pigment(u, mix(mix(palette3(u.ink, tone), palette3(u.audio.color, tone), 0.5), float3(1), 0.45 * saturate(comet - 0.3)), light);
        return float4(c.rgb * (1 + 0.9 * saturate(comet)), c.a);
    }

    // MARK: 星星：像印在星圖上的實心圓點，亮星中央有一點白熱、外圍有柔和的暈；最亮的才有星芒
    struct StarOut {
        float4 position [[position]];
        float2 p;                     // 離中心的距離（單位 pt）
        float4 look [[flat]];         // 亮度、閃光、配色位置、亂數
        float radius [[flat]];
    };
    vertex StarOut star_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device StarInstance *stars [[buffer(1)]],
                               constant StarUniforms &u [[buffer(0)]]) {
        const device StarInstance &star = stars[iid];
        float4 w = warp(u, star.place.xy);
        // 讀數底下的星星暗下來，數字才讀得清楚。
        float2 under = abs(star.place.xy + w.xy - u.note.xy) - u.note.zw;
        float open = 0.25 + 0.75 * smoothstep(-1.0, 2.0, max(under.x, under.y) / u.field.x);
        float flash = (star.place.w + 0.35 * min(w.z, 1.2)) * open, light = star.place.z * open + 0.30 * flash;
        float radius = 5.0 + 25.0 * saturate(light) + 12.0 * star.place.w;
        float2 corner = float2(vid & 1, vid >> 1) * 2 - 1;
        StarOut out;
        out.p = corner * radius;
        float2 q = star.place.xy + w.xy + corner * radius * u.field.x;
        out.position = float4(q / u.spine.zw * float2(2, -2) + float2(-1, 1), 0, 1);
        out.look = float4(light, flash, star.look.x, star.look.y);
        out.radius = radius;
        return out;
    }
    fragment float4 star_fragment(StarOut in [[stage_in]], constant StarUniforms &u [[buffer(0)]]) {
        float light = in.look.x, flash = in.look.y, gray = u.ink[0].w;
        float2 p = in.p;
        float r = length(p), rim = 1 - smoothstep(0.55, 1.0, r / in.radius), px = 0.5 / (u.field.y * u.field.x);
        // 色溫：每顆星在配色上略偏冷或偏暖。
        float tone = saturate(in.look.z + (in.look.w - 0.5) * 0.26);
        float3 hue = palette3(u.audio.color, tone), ink = palette3(u.ink, tone);
        float body = max(0.62 + 1.15 * light, px * 1.6);
        float spread = 2.0 + 3.8 * light;
        float quiet = u.field.z > 0.5 ? 0.45 : 1.0;    // 縮圖裡的星很密，光暈收斂一點
        float halo = quiet * light * 0.80 * pow(1 + r * r / (spread * spread), -1.5) * rim;
        // 星芒：望遠鏡支架的十字繞射，長度隨亮度。
        float strong = saturate((light - 0.42) / 0.55) + 0.7 * flash;
        float spike = 0;
        if (strong > 0.01) {
            float reach = 2.0 + 6.2 * min(strong, 1.4);
            float2 q = abs(p);
            spike = exp(-q.x / reach) * bell(q.y / 0.42) + exp(-q.y / (reach * 0.82)) * bell(q.x / 0.42);
            float2 k = abs(float2(p.x + p.y, p.x - p.y)) * 0.7071;
            spike += 0.30 * (exp(-k.x / (reach * 0.40)) * bell(k.y / 0.38) + exp(-k.y / (reach * 0.40)) * bell(k.x / 0.38));
            spike *= quiet * min(strong, 1.2) * 0.62 * rim;
        }
        float disc = (1 - smoothstep(body - 0.30 - px, body + 0.30 + px, r)) * min(1.0, 0.62 + 0.9 * light);
        // 亮星只有芯過曝，超過 1 的部分交給光暈：深色桌布上會發亮，紙上仍是實心的彩色圓點。
        float heart = bell(r / (body * (0.62 - 0.12 * gray))), hot = heart * smoothstep(0.55, 1.15, light + 0.4 * flash);
        float4 c = pigment(u, hue, halo);
        c = over(c, pigment(u, mix(ink, hue, 0.5), spike));
        // 中性配色的星體在紙上是石墨點：外圈壓暗，芯仍是白的。
        float3 glow = mix(ink * mix(1.0, 0.36, gray), float3(1), hot * 0.80);
        c = over(c, float4(glow * (1 + (2.1 * light + 1.1 * flash) * heart) * disc, disc));
        return c;
    }
    """ + FigureShaders.source)
}
