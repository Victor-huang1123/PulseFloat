import simd

/// 「星圖」的 uniform，與 MSL 的 `StarUniforms` 逐位元相同（全部是 float4）。
struct StarUniforms: BitwiseCopyable {
    var audio: GPUAudio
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
        let shape = sin(x * 1.45) * exp(-x * 0.52)
        let amplitude = strength * exp(-age * 1.0) / (1 + r / (1.3 * height)) * height * 0.088 * simd_smoothstep(0, 0.10 * height, r)
        return q / r * (shape * amplitude)
    }
}

enum ConstellationShaders {
    static let source = GPUShader("""
    struct StarUniforms {
        GPUAudio audio;
        float4 field, spine, well;
        float4 wave[6];
        float4 meteor[3];
        float4 meteorLight;
    };
    struct StarInstance { float4 place, look; };
    struct LinkInstance { float4 ends, travel, look; };

    constant float RIPPLE_SPEED = 2.7;
    constant float RIPPLE_WIDTH = 0.105;

    inline float bell(float x) { return exp(-x * x); }
    inline float4 over(float4 dst, float4 src) { return src + dst * (1 - saturate(src.a)); }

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
            float fall = w.w * exp(-w.z * 1.0) / (1 + r / (1.3 * h));
            // 先推開、再拉回、逐漸平息（ringdown）。
            float shape = x > 0 ? sin(x * 1.45) * exp(-x * 0.52) : 0;
            sum.xy += q / r * shape * fall * h * 0.088 * smoothstep(0.0, 0.10 * h, r);
            // 四極輻射：波前在兩個方向較亮。
            float2 n = q / r;
            float lobes = 0.72 + 0.28 * (n.x * n.x - n.y * n.y);
            sum.z += fall * lobes * (bell((x - 0.9) * 0.95) + 0.35 * bell((x - 3.2) * 0.8));
            sum.w += fall * lobes * (bell((x - 0.25) * 6.0) + 0.35 * bell((x - 0.8) * 2.0)) * smoothstep(0.05 * h, 0.25 * h, r);
        }
        float2 g = u.well.xy - p;
        float d = max(length(g), 0.001);
        sum.xy += g / d * u.well.z * h * 0.030 * exp(-d / (0.42 * h)) * smoothstep(0.0, 0.08 * h, d);
        return sum;
    }

    inline float spineY(float t) { return 0.5 + 0.17 * sin(5.0265 * t + 0.7) + 0.05 * sin(14.451 * t + 2.1); }
    inline float spineSlope(float t) { return 0.17 * 5.0265 * cos(5.0265 * t + 0.7) + 0.05 * 14.451 * cos(14.451 * t + 2.1); }

    inline float3 inkColor(constant StarUniforms &u) {
        return mix(float3(0.018, 0.026, 0.060), u.audio.color[1].rgb * 0.17 + u.audio.color[2].rgb * 0.05, 0.6);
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

    // MARK: 星雲（低解析度）：沿黃道的銀河，有發光的雲氣與暗塵帶；帶 alpha，淺色桌布上像水墨。
    fragment float4 nebula(FullscreenOut in [[stage_in]], constant StarUniforms &u [[buffer(0)]]) {
        float2 size = u.spine.zw, p = in.uv * size / size.y;
        float t = u.audio.clock.x * 0.022, along = (in.uv.x * size.x - u.spine.x) / u.spine.y;
        float quality = u.field.w;
        int fine = quality > 1.5 ? 5 : (quality > 0.5 ? 4 : 3);
        float2 drift = float2(t * 0.8, t * 0.15);
        float2 q = float2(clouds(p * 1.5 + drift + 3.1, 3), clouds(p * 1.5 - drift * 0.7 + 11.7, 3)) - 0.47;
        float band = in.uv.y - spineY(along) + q.y * 0.55;
        float core = bell(band / 0.24), wide = bell(band / 0.36);
        float n = clouds(p * 2.1 + q * 1.7 + drift, fine);
        float cloud = smoothstep(0.24, 0.88, n + 0.16 * core - 0.05) * 1.25;
        float lane = smoothstep(0.46, 0.76, clouds(p * float2(2.0, 3.4) + q * 2.4 + 21.0 - drift * 0.5, fine)) * bell(band / 0.17);
        // 邊界隨雲氣起伏：在碰到視窗邊緣之前就散掉。
        float2 e = min(in.uv, 1 - in.uv) * float2(size.x / size.y, 1);
        float ragged = (n - 0.45) * 0.42 + q.x * 0.30;
        float edge = smoothstep(0.03, 0.46, e.x + ragged) * smoothstep(0.02, 0.32, e.y + ragged * 0.7)
                   * smoothstep(0.0, 0.30, e.x) * smoothstep(0.0, 0.15, e.y);
        float gas = cloud * (0.18 + 0.82 * wide) * (1 - 0.85 * lane);
        float3 hue = palette3(u.audio.color, saturate(along * 0.9 + 0.05 + q.x * 0.9));
        hue = mix(hue, palette3(u.audio.color, saturate(1 - along)), 0.18);
        float glow = gas * (0.115 + 0.045 * u.audio.tone.x * u.audio.clock.z + 0.060 * core);
        float a = saturate(0.14 * wide + 0.40 * cloud * wide + 0.34 * lane) * 0.88 * edge;
        return float4(inkColor(u) * a + hue * glow * edge, a);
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
        float lit = 1 + 0.55 * min(crest, 1.0) + 0.35 * u.well.w * exp(-dot(toWell, toWell) / (0.16 * h * h));
        c.rgb *= lit;
        if (small) return c;

        // 三層視差裡較遠的兩層：越近的越大、漂得越快。
        for (int layer = 0; layer < 2; layer++) {
            float cell = (layer == 0 ? 8.5 : 21.0) * unit, depth = layer == 0 ? 0.35 : 1.0;
            float2 q = (s + float2(time * 0.85, 5 * sin(time * 0.06)) * depth * unit) / cell + float(layer) * 37.0;
            float2 i = floor(q), f = fract(q);
            float3 r = hash31(i.x * 71.7 + i.y * 157.3 + float(layer) * 311.0);
            float keep = layer == 0 ? 0.34 : 0.55;
            if (r.z > keep) continue;
            float d = length(f - 0.2 - 0.6 * r.xy) * cell / unit;
            float m = r.z / keep, mag = layer == 0 ? 0.16 + 0.22 * m * m : 0.24 + 0.50 * m * m * m;
            float twinkle = 1 + 0.40 * activity * sin(time * (1.5 + 3.5 * r.x) + r.y * TAU);
            float sigma = layer == 0 ? 0.42 : 0.50 + 0.18 * m;
            float light = mag * twinkle * (exp(-d * d / (sigma * sigma)) + (layer == 0 ? 0.0 : 0.09 / (1 + d * d) * (1 - smoothstep(2.5, 4.5, d))));
            light *= (1 + 1.8 * crest) * edge;
            float3 tint = mix(palette3(u.audio.color, r.y), float3(1), 0.55);
            c = over(c, float4(tint * light, light * 0.9));
        }

        // 天球座標網：平常幾乎看不見，重力波經過時才顯形、彎曲。
        float2 pole = float2(0.60 * size.x, -2.1 * h), g = s - pole;
        float ring = length(g) / (0.235 * h), ray = atan2(g.x, g.y) / 0.098;
        float lw = 0.30 * unit;
        float dr = abs(fract(ring) - 0.5) * 0.235 * h, da = abs(fract(ray) - 0.5) * 0.098 * length(g);
        float px = 0.6 / scale;
        float grid = max(1 - smoothstep(lw - px, lw + px, dr), 1 - smoothstep(lw - px, lw + px, da));
        float gridLight = grid * (0.050 + 0.62 * crest) * edge;
        c = over(c, float4(mix(u.audio.color[1].rgb, float3(1), 0.25) * gridLight, gridLight * 0.9));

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
            float light = max(path * (0.30 + 0.12 * u.audio.bands.x), tick * 0.42) * (1 + 1.2 * crest) * edge;
            c = over(c, float4(mix(palette3(u.audio.color, along), float3(1), 0.25) * light, light));
        }

        // 波前本身：一道很薄的光。
        float front = min(w.w, 1.4) * edge;
        c = over(c, float4(mix(u.audio.color[1].rgb, u.audio.color[0].rgb, 0.5) * front * 0.42, front * 0.36));

        for (int k = 0; k < 3; k++) {
            float light = u.meteorLight[k];
            if (light <= 0) continue;
            float2 head = u.meteor[k].xy, tail = u.meteor[k].zw, ba = tail - head, pa = p - head;
            float t = saturate(dot(pa, ba) / max(dot(ba, ba), 1e-4));
            float d = length(pa - ba * t) / unit;
            float glow = light * (pow(1 - t, 1.7) * bell(d / mix(1.0, 0.3, t)) + 0.40 * bell(length(pa) / (3.0 * unit)));
            c = over(c, float4(mix(palette3(u.audio.color, 0.5 + 0.5 * t), float3(1), 0.35 + 0.6 * (1 - t)) * glow * 1.8, saturate(glow)) * edge);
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
        float gap = smoothstep(l.look.z, l.look.z + 2.5 * unit, x) * smoothstep(l.look.w, l.look.w + 2.5 * unit, in.span - x);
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
        float light = (line * (0.62 + pulse + 0.7 * in.crest) + comet) * drawn * gap * l.travel.z;
        float3 tint = mix(palette3(u.audio.color, mix(l.look.x, l.look.y, t)), float3(1), 0.22 + 0.45 * saturate(comet));
        float shade = bell(y / 1.3) * 0.16 * drawn * gap * saturate(l.travel.z * 1.4);
        return over(float4(inkColor(u) * shade, shade), float4(tint * light, saturate(light)));
    }

    // MARK: 星星：緊實的核心、柔和的暈、一圈很淡的繞射環；最亮的才有星芒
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
        float flash = star.place.w + 0.35 * min(w.z, 1.2), light = star.place.z + 0.30 * flash;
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
        float light = in.look.x, flash = in.look.y;
        float2 p = in.p;
        float r = length(p), rim = 1 - smoothstep(0.55, 1.0, r / in.radius);
        // 色溫：每顆星在配色上略偏冷或偏暖。
        float3 hue = palette3(u.audio.color, saturate(in.look.z + (in.look.w - 0.5) * 0.26));
        float sigma = 0.66 + 1.05 * light, px = 0.5 / (u.field.y * u.field.x);
        sigma = max(sigma, px * 1.3);
        float core = exp(-r * r / (sigma * sigma));
        float spread = 1.5 + 3.4 * light;
        float halo = light * (0.68 * pow(1 + r * r / (spread * spread), -1.45) + 0.10 * bell((r - 3.0 * sigma) / 0.55)) * rim;
        // 星芒：望遠鏡支架的十字繞射，長度隨亮度；沿長度往外帶一點色散。
        float strong = saturate((light - 0.42) / 0.55) + 0.7 * flash;
        float spike = 0;
        if (strong > 0.01) {
            float reach = 2.0 + 6.2 * min(strong, 1.4);
            float2 q = abs(p);
            spike = exp(-q.x / reach) * bell(q.y / 0.42) + exp(-q.y / (reach * 0.82)) * bell(q.x / 0.42);
            float2 k = abs(float2(p.x + p.y, p.x - p.y)) * 0.7071;
            spike += 0.30 * (exp(-k.x / (reach * 0.40)) * bell(k.y / 0.38) + exp(-k.y / (reach * 0.40)) * bell(k.x / 0.38));
            spike *= min(strong, 1.2) * 0.62 * rim;
        }
        float3 white = mix(hue, float3(1), 0.62 + 0.25 * saturate(light));
        float3 fringe = mix(hue, palette3(u.audio.color, saturate(in.look.z + 0.30)), saturate(r / 16.0));
        float power = core * (0.42 + 1.35 * light + 0.5 * flash);
        float4 c = float4(0);
        float shade = 0.34 * exp(-r * r / (sigma * sigma * 5.5));
        c = float4(inkColor(u) * shade, shade);
        c = over(c, float4(hue * halo, saturate(halo * 0.9)));
        c = over(c, float4(mix(fringe, float3(1), 0.35) * spike, saturate(spike * 0.85)));
        c = over(c, float4(white * power, saturate(core * (0.60 + 0.9 * light + 0.4 * flash))));
        return c;
    }
    """)
}
