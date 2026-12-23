import simd

/// 「軌道」的 uniform，與 MSL 的 `OrbitUniforms` 逐位元相同（全部是 float4）。
struct OrbitUniforms: BitwiseCopyable {
    /// `color` 是 `SpaceInk.tint`。
    var audio: GPUAudio
    /// 墨色低／中／高（光點、細線）；第一個的 w 是中性配色的程度。
    var ink0, ink1, ink2: SIMD4<Float>
    /// 行星夜面的顏色。
    var deep: SIMD4<Float>
    /// 行星圓心 x、y、半徑、地平線頂點 y（pt）。
    var planet: SIMD4<Float>
    /// 頻段的半張角（弧度）、光束最高長度（pt）、頻段數、每 pt 像素數。
    var span: SIMD4<Float>
    /// 太陽的方位角、日出量、預備量、尺寸單位（155 pt 高時為 1）。
    var sun: SIMD4<Float>
    /// 自轉角（弧度）、星空捲動、平滑低頻、平滑能量。
    var motion: SIMD4<Float>
    /// 衛星軌道的橢圓：中心、長短半徑。
    var orbit: SIMD4<Float>
    /// 軌道傾角的 cos、sin、衛星相位、尾跡長度（弧度）。
    var satellite: SIMD4<Float>
    /// 畫質（0 低、1 中、2 高）、是否縮圖、保留 ×2。
    var detail: SIMD4<Float>
    /// 兩顆流星：頭 xy、尾 xy；以及各自的亮度。
    var meteor0, meteor1: SIMD4<Float>
    var meteorLight: SIMD4<Float>
    /// 最近四次大鼓：經過秒數、強度、保留 ×2。
    var wave0, wave1, wave2, wave3: SIMD4<Float>
    /// 三個頻率刻度的文字中心與半寬半高（pt）；不畫文字時放在很遠的地方。
    var label0, label1, label2: SIMD4<Float>
    /// 爆點的巨大太陽：離地平線的高度、半徑（pt）、熱度、不透明度；以及光芒的亮度、經過秒數、種子、光束讓出的程度。平常全是 0。
    var star, rays: SIMD4<Float>
}

enum OrbitShaders {
    static let source = GPUShader(SpaceShaders.common + """
    struct OrbitUniforms {
        GPUAudio audio;
        float4 ink[3];
        float4 deep;
        float4 planet, span, sun, motion, orbit, satellite, detail;
        float4 meteor[2];
        float4 meteorLight;
        float4 wave[4];
        float4 label[3];
        float4 star, rays;
    };

    inline float4 pigment(constant OrbitUniforms &u, float3 hue, float amount) { return pigment(hue, amount, u.ink[0].w); }

    // 週期 per 的格點噪聲：自轉一圈後紋理接得起來。
    inline float pnoise(float2 p, float2 per) {
        float2 i = floor(p), f = fract(p);
        f = f * f * (3 - 2 * f);
        float2 a = i - per * floor(i / per), b = a + 1;
        b = select(b, float2(0), b >= per);
        return mix(mix(hash21(a), hash21(float2(b.x, a.y)), f.x), mix(hash21(float2(a.x, b.y)), hash21(b), f.x), f.y);
    }
    inline float pfbm(float2 p, float2 per, int octaves) {
        float sum = 0, amp = 0.5;
        for (int i = 0; i < octaves; i++) { sum += amp * pnoise(p, per); p = p * 2 + 7; per *= 2; amp *= 0.5; }
        return sum;
    }

    // 城市燈火：每格最多一盞，在畫面上是圓的小光點。cell 是一格在畫面上的大小（pt；x 是自轉方向，靠近地平線時被壓扁），
    // 壓到畫不出一盞一盞時改用平均亮度，轉動時才不會閃爍。
    inline float lamps(float2 uv, float2 per, float2 cell, float keep, float sigma) {
        float2 i = floor(uv), f = fract(uv);
        i = i - per * floor(i / per);
        float2 r = hash22(i + 3.1), room = saturate(1 - 2.4 * sigma / cell);
        float2 d = (f - 0.5 - (r - 0.5) * room) * cell;
        float spot = step(1 - keep, hash21(i + 11.7)) * (0.35 + 0.65 * r.x) * exp(-dot(d, d) / (sigma * sigma));
        float mean = keep * 0.68 * PI * sigma * sigma / (cell.x * cell.y);
        return mix(min(mean, 0.4), spot, smoothstep(1.6, 3.2, cell.x / sigma));
    }

    // 大鼓：光從日出處沿地平線往兩側跑（x），身後升起一道激波（y）、把光束推開（z，pt），地面也有一圈波前往觀者擴散（w）。
    // 激波像紋影攝影那樣是一亮一暗的一對線（暗的一條是 shade），不論背後是夜空、白紙還是光束都看得到。
    inline float4 shock(constant OrbitUniforms &u, float s, float alt, float width, float height, float lon, thread float &shade) {
        float4 sum = 0;
        float unit = u.sun.w;
        shade = 0;
        for (int k = 0; k < 4; k++) {
            float4 w = u.wave[k];
            if (w.y <= 0) continue;
            float away = s - u.sun.x * u.planet.z, soft = width * 0.05;
            float far = (sqrt(away * away + soft * soft) - soft) / width;
            // 輕的一下只亮在日出處附近，重的才跑完整條地平線。
            float hit = w.y * (1 - smoothstep(0.5, 1.0, far / (0.18 + 1.2 * smoothstep(0.25, 0.75, w.y))));
            float t = w.x - far / 2.2;
            if (t <= 0 || hit <= 0) continue;
            hit *= smoothstep(0.0, 0.014, t);
            sum.x += hit * exp(-t * 10.0);
            sum.w += hit * bell((lon - t * 0.62) / (0.012 + 0.03 * t)) * exp(-t * 2.4);
            // 激波只屬於重拍：先快後慢地上升，越高越寬、越淡，下一拍之前就散掉。
            float heavy = hit * smoothstep(0.35, 0.75, w.y);
            float x = (alt - height * 0.50 * (1 - exp(-t * 3.0))) / (unit * (0.85 + 3.6 * t));
            float fade = heavy * exp(-t * 5.6) * smoothstep(0.0, 0.04, t) * 1.5;
            sum.y += fade * (bell(x) + 0.10 * exp(min(x, 0.0) * 0.6) * step(x, 0.0));
            shade += fade * bell((x + 2.0) * 0.8);
            sum.z += fade * x * bell(x * 0.8) * 2.6;
        }
        return sum;
    }

    // 天空：星星與流星（都在行星後面）。沒有底色，淺色桌布上就是乾淨的紙。
    inline float4 sky(constant OrbitUniforms &u, float2 p, float alt, float2 size) {
        float unit = u.sun.w, activity = u.audio.clock.z, time = u.audio.clock.x;
        float side = 1 - smoothstep(0.32, 0.50, abs(p.x / size.x - 0.5));
        float4 c = 0;
        // 兩層視差星空，隨自轉慢慢升起。
        float clear = 1 - exp(-alt / (12 * unit));
        for (int layer = 0; layer < 2; layer++) {
            float cell = layer == 0 ? 26 : 14, per = 2912 / cell;
            float2 q = float2(p.x / unit, p.y / unit + u.motion.y * (layer == 0 ? 1.0 : 0.5)) / cell;
            float2 i = floor(q), f = fract(q);
            i.y = i.y - per * floor(i.y / per);
            float3 r = hash31(i.x * 57.3 + i.y * 131.9 + float(layer) * 777.0);
            if (r.z > (layer == 0 ? 0.62 : 0.40)) continue;
            float d = length(f - 0.2 - 0.6 * r.xy) * cell * unit;
            float mag = layer == 0 ? 0.40 + 0.60 * hash21(i + 9.0) : 0.32;
            float twinkle = 1 + 0.35 * activity * sin(time * (2.0 + 3.0 * r.x) + r.y * TAU);
            float core = 0.42 + 0.30 * mag;
            float light = mag * twinkle * (exp(-d * d / (core * core)) + 0.10 * mag / (1 + d * d * 0.9) * (1 - smoothstep(3.0, 5.0, d)));
            c = over(c, pigment(u, mix(palette3(u.audio.color, r.y), float3(1), 0.15), light * clear * side));
        }
        for (int k = 0; k < 2; k++) {
            float light = u.meteorLight[k];
            if (light <= 0) continue;
            float2 head = u.meteor[k].xy, tail = u.meteor[k].zw, ba = tail - head, pa = p - head;
            float t = saturate(dot(pa, ba) / max(dot(ba, ba), 1e-4));
            float d = length(pa - ba * t) / unit;
            float glow = light * (pow(1 - t, 1.8) * bell(d / mix(1.0, 0.3, t)) + 0.35 * bell(length(pa) / (2.8 * unit)));
            float heart = light * pow(1 - t, 6.0) * bell(d / 0.45);
            float4 streak = pigment(u, mix(u.audio.color[1].rgb, float3(1), 0.12 + 0.70 * heart), glow * 1.5);
            c = over(c, float4(streak.rgb * (1 + 1.6 * heart), streak.a));
        }
        return c;
    }

    // 衛星：軌道虛線、越靠近頭越亮的尾跡、機體與太陽能板；在光束前面、行星後面。
    inline float4 satellite(constant OrbitUniforms &u, float2 p, float s, float2 size) {
        float unit = u.sun.w;
        float side = 1 - smoothstep(0.36, 0.49, abs(p.x / size.x - 0.5));
        float2 q = p - u.orbit.xy;
        q = float2(q.x * u.satellite.x + q.y * u.satellite.y, q.y * u.satellite.x - q.x * u.satellite.y);
        float2 k = q / u.orbit.zw;
        float f = length(k);
        float d = abs(f - 1) / max(length(q / (u.orbit.zw * u.orbit.zw)) / max(f, 1e-4), 1e-4);
        float angle = atan2(k.y, k.x), behind = u.satellite.z - angle;
        behind -= TAU * floor(behind / TAU);
        float dash = smoothstep(0.30, 0.42, abs(fract(angle * 26) - 0.5));
        float path = bell(d / 0.45) * dash * 0.30 * side;
        float tail = u.satellite.w > 0.004 ? exp(-behind / u.satellite.w) * bell(d / (0.42 + 0.5 * exp(-behind * 9))) : 0;
        float2 home = u.orbit.zw * float2(cos(u.satellite.z), sin(u.satellite.z)), rel = (q - home) / unit;
        float2 dir = normalize(u.orbit.zw * float2(-sin(u.satellite.z), cos(u.satellite.z)) + 1e-5);
        float2 body = float2(dot(rel, dir), dot(rel, float2(-dir.y, dir.x)));
        float2 at = float2(body.x, abs(body.y) - 3.7);
        float hullD = sdBox(body, float2(1.25, 0.95), 0.6), panelD = sdBox(at, float2(0.8, 1.9), 0.15);
        float hull = 1 - smoothstep(0.1, 0.8, hullD), panel = 1 - smoothstep(0.0, 0.6, panelD);
        // 越靠近日出方向，板子反射的光越強。
        float glint = 0.85 + 0.5 * bell((s - u.sun.x * u.planet.z) / (size.x * 0.14)) * (0.5 + u.sun.y);
        float3 metal = mix(u.audio.color[0].rgb, float3(1), 0.45), cells = mix(u.audio.color[1].rgb, u.ink[1].rgb, 0.4) * mix(1.0, 0.6, u.ink[0].w);
        cells *= 0.80 + 0.20 * smoothstep(0.10, 0.30, abs(fract(at.y * 0.79) - 0.5));
        // 機體外緣一圈深色，淺色桌布上輪廓才清楚。
        float edge = 0.80 * (1 - smoothstep(0.0, 1.2, min(hullD, panelD)));
        float4 c = pigment(u, u.ink[1].rgb, max(path, tail * 0.95));
        c = over(c, float4(u.deep.rgb * 1.6 * edge, edge));
        c = over(c, float4(cells * panel * glint, panel));
        c = over(c, float4(metal * hull * glint, hull));
        return c;
    }

    // 大氣：貼著地平線的亮層、散射層、外層薄霾，加上高處一道很薄的氣輝；往日出方向較亮較厚，低頻讓它變厚。
    // alpha 跟著最亮通道走，所以離開地平線就乾淨地散掉，不會在桌布上留下灰色的穹頂。
    inline float4 atmosphere(constant OrbitUniforms &u, float alt, float s, float2 size, float run, float side) {
        float unit = u.sun.w, bass = u.motion.z, d = s - u.sun.x * u.planet.z;
        float day = 0.24 + 0.76 * exp(-d * d / (size.x * size.x * 0.13));
        float dawn = exp(-abs(d) / (size.x * 0.10));
        float swell = 1 + 0.7 * bass + 0.7 * run + 0.35 * dawn - 0.35 * u.sun.z;
        float h1 = unit * 1.8 * swell, h2 = unit * 6.0 * swell, h3 = unit * 22 * (1 + 0.4 * bass);
        float a1 = exp(-alt / h1) * ((0.55 + 0.40 * bass + 0.5 * dawn) * day + 0.75 * run);
        float a2 = exp(-alt / h2) * ((0.50 + 0.12 * bass) * day + 0.25 * run);
        float a3 = exp(-alt / h3) * 0.16 * day;
        float veil = bell((alt - 10.5 * unit) / (1.5 * unit)) * (0.10 + 0.10 * u.audio.bands.z) * day;
        float3 rgb = mix(u.audio.color[0].rgb, float3(1), 0.34) * a1 + u.audio.color[1].rgb * a2 + mix(u.audio.color[2].rgb, u.audio.color[1].rgb, 0.35) * a3
                   + u.audio.color[0].rgb * veil;
        // 用指數飽和取代硬切：濃度慢慢到頂，貼著地平線的地方才超過 1 交給光暈。
        float m = max(max(rgb.r, max(rgb.g, rgb.b)), 1e-4), a = 1 - exp(-1.35 * m);
        // 中性配色全是白的，壓低一點才看得出太陽在哪裡。
        return float4(rgb / m * a * (1 + 0.6 * a * a * a) * (1 - 0.32 * u.ink[0].w), saturate(a * (1 + 0.2 * u.ink[0].w))) * side;
    }

    // 頻譜：極光簾幕、光束、亮頂與峰值光點。
    inline float4 beams(constant OrbitUniforms &u, const device float4 *bands, float ang, float rr, float alt, float s, float run, float push) {
        int count = int(u.span.z + 0.5);
        if (count < 1 || alt < 0 || alt > u.span.y * 1.25) return 0;
        float unit = u.sun.w, R = u.planet.z, maxLen = u.span.y, time = u.audio.clock.x;
        float n = float(count), pitch = 2 * u.span.x * R / n;
        float spread = rr / R;
        float x = (ang / u.span.x * 0.5 + 0.5) * n - 0.5 + push * unit / max(pitch, 0.1) * 0.55;
        if (x < -3 || x > n + 2) return 0;
        int near = int(floor(x + 0.5));
        float3 tint = palette3(u.audio.color, (x + 0.5) / n);
        float gray = u.ink[0].w;
        float4 c = 0;

        // 簾幕：相鄰頻段平滑後的高度，加上慢慢飄動的縱向條紋。
        float level = 0, weight = 0;
        int base = int(floor(x));
        for (int k = -2; k <= 3; k++) {
            int i = base + k;
            float g = bell((x - float(i)) / 1.7);
            weight += g;
            if (i >= 0 && i < count) level += g * bands[i].x;
        }
        level /= max(weight, 1e-4);
        float top = level * maxLen * 1.12;
        if (top > 0.5) {
            float h = alt / top;
            float streak = 0.42 + 0.58 * vnoise(float2(s / unit * 0.16 + time * 0.35, time * 0.22 + h * 0.6))
                         + 0.30 * vnoise(float2(s / unit * 0.55 - time * 0.5, time * 0.31));
            float veil = pow(saturate(1 - h), 1.35) * streak * saturate(top / (8 * unit));
            float3 hue = mix(tint, palette3(u.audio.color, saturate((x + 0.5) / n + 0.28 * h)), 0.7);
            c = pigment(u, hue, veil * (0.36 + 0.24 * pow(saturate(1 - h), 4.0)));
        }

        float aa = 0.55 / u.span.w;
        float w0 = clamp(pitch * 0.17, 0.45, 1.15 * unit);
        for (int k = -1; k <= 1; k++) {
            int i = near + k;
            if (i < 0 || i >= count) continue;
            float4 b = bands[i];
            float L = b.x * maxLen;
            float dx = (x - float(i)) * pitch * spread;
            float tone = n > 1 ? float(i) / (n - 1) : 0;
            float3 ink = palette3(u.ink, tone), hue = mix(palette3(u.audio.color, tone), ink, 0.45);
            // 中性配色沒有色相可以分辨：每根光束的右側壓一道細細的暗邊，在紙上像凸版印刷。
            float under = 0.70 * gray * bell((dx - 1.25 * w0) / w0) * (1 - smoothstep(-1.5, 0.8, alt - L)) * smoothstep(0.5, 6.0, L);
            c = over(c, float4(u.deep.rgb * under, under));
            if (L > 0.4) {
                float h = saturate(alt / L);
                float reach = 1 - smoothstep(-1.2 * unit, 0.5 * unit, alt - L), glow = 1 - smoothstep(-8.0 * unit, 1.0 * unit, alt - L);
                float tip = exp(-max(L - alt, 0.0) / (2.2 * unit + L * 0.07));
                // 光柱：底部亮、往上柔和衰減，頂端再亮起來。
                float lit = run * exp(-alt / (18 * unit));
                float body = 0.24 + 0.60 * pow(1 - h, 1.6) + 0.95 * tip + 1.1 * lit;
                // 越往上越細、邊緣柔和，像光而不是棍子。
                float w = w0 * (1.30 - 0.40 * h), e = abs(dx) / w;
                float core = exp(-e * e * e) * reach;
                float2 q = float2(dx / (w0 * 1.08), (alt - L + 0.9 * unit) / (1.75 * unit));
                float r2 = dot(q, q), ready = smoothstep(1.0, 6.0, L / unit);
                float skirt = bell(dx / (pitch * 0.38)) * glow * (0.10 + 0.24 * pow(1 - h, 1.2)) + 0.28 * ready * exp(-0.16 * r2);
                float light = core * body + skirt * (1 - core * 0.7);
                // 光束從大氣的顏色長出來（根部最淡），往上才變成自己的顏色。
                float3 rgb = mix(mix(hue, u.audio.color[1].rgb, 0.16 + 0.42 * pow(1 - h, 1.5)), float3(1), 0.16 * tip + 0.22 * lit);
                rgb = mix(rgb, mix(u.audio.color[0].rgb, float3(1), 0.34), 0.75 * exp(-alt / (5.0 * unit)));
                c = over(c, float4(rgb * light, saturate(light)));
                // 亮頂：飽和的光珠，超過 1 的亮度交給光暈；淺色桌布上看到的是有顏色的珠子。
                float bead = exp(-r2 * r2) * ready;
                c = over(c, float4(mix(ink * mix(1.0, 0.8, gray), float3(1), 0.10 + 0.14 * exp(-r2 * 2.0)) * bead * (1.0 + 0.35 * b.x), bead));
            }
            if (b.y > 0.015 && u.detail.y < 0.5) {
                float2 q = float2(dx, alt - b.y * maxLen - 3.6 * unit);
                float gap = smoothstep(0.004, 0.05, b.y - b.x);
                float dot_ = (1 - smoothstep(-aa, aa, length(q) - 0.85 * unit)) * 0.9 * gap;
                c = over(c, float4(mix(ink, float3(1), 0.10) * mix(1.0, 0.58, gray) * dot_, dot_));
            }
        }
        return c;
    }

    // 行星表面：深色的夜面、晨昏帶、雲、城市燈火、經緯網、光束的倒映與頻率刻度。
    inline float4 surface(constant OrbitUniforms &u, const device float4 *bands, float2 p, float2 q, float rr, float ang, float s, float2 size, float4 wave,
                          float lat, float lon) {
        float unit = u.sun.w, R = u.planet.z, depth = max(R - rr, 0.0), scale = u.span.w;
        bool small = u.detail.y > 0.5;
        float nz = max(sqrt(max(1 - rr * rr / (R * R), 0.0)), 0.004);
        float d = s - u.sun.x * R;
        float3 lo = u.audio.color[0].rgb, mid = u.audio.color[1].rgb, rich = mix(u.ink[1].rgb, mid, 0.5);

        // 晨昏：太陽在地平線後面，離日出處越遠、越往盤面裡走，太陽沉得越低。大鼓讓太陽升起，晨昏線就往觀者掃過來。
        float sunk = depth / (0.082 * size.y) + 7.5 * d * d / (size.x * size.x);
        float dusk = exp(-sunk / (0.55 + 1.0 * u.sun.y)) * (1 + 0.35 * u.motion.z);
        float3 rgb = u.deep.rgb * (0.55 + 0.75 * exp(-depth / (16 * unit)));
        rgb += rich * dusk * 0.42 + lo * pow(saturate(dusk), 3.0) * 0.34;

        // 文字附近的燈火與格線讓開；hush 是標籤底下要壓暗多少。
        float quiet = 1, hush = 0;
        for (int k = 0; k < 3; k++) {
            float2 e = max(abs(p - u.label[k].xy) - u.label[k].zw, 0.0);
            quiet *= smoothstep(0.0, 6.0 * unit, length(e));
            hush = max(hush, bell(length(e) / (6.0 * unit)));
        }
        if (!small) {
            // 自轉一圈 = 整數格，所有層都接得起來。
            const float K = 72;
            float around = lon - u.motion.x, ground = R * TAU / K;
            float2 g = float2(around / TAU * K, lat / TAU * K), per = float2(K, 4096), cell = float2(ground * nz, ground);
            int octaves = u.detail.x > 1.5 ? 5 : (u.detail.x > 0.5 ? 4 : 3);
            float land = pfbm(g * 2 + float2(0, 40), per * 2, octaves);
            float coast = smoothstep(0.44, 0.60, land);
            float dense = smoothstep(0.40, 0.78, pnoise(g * 6 + float2(0, 90), per * 6)) * coast;
            // 雲：被陸地的噪聲扭成絲帶；夜面只有微光，晨昏帶裡被照亮。
            float cloud = smoothstep(0.46, 0.78, pfbm(g * float2(3, 2) + float2(1.6 * land, 200 + 2.2 * land), per * float2(3, 2), octaves));
            rgb *= 1 - 0.28 * coast;
            rgb += mix(rich, lo, 0.5) * cloud * (0.055 + 0.30 * dusk);
            // 大城的光芒由許多細碎的燈組成，沿著海岸聚集；天亮的地方與大氣最厚的盤面邊緣看不到燈。
            float town = lamps(g * float2(6, 13) + float2(0, 300), per * float2(6, 13), cell / float2(6, 13), 0.70 * dense + 0.03 * coast, max(0.50 * unit, 0.55 / scale));
            float dust = u.detail.x > 0.5 ? lamps(g * float2(11, 26) + float2(0, 900), per * float2(11, 26), cell / float2(11, 26), 0.85 * dense, max(0.34 * unit, 0.45 / scale)) * 0.75 : 0;
            float hub = lamps(g * float2(3, 5) + float2(0, 700), per * float2(3, 5), cell / float2(3, 5), 0.34 * coast, 0.72 * unit) * 1.5;
            float night = (1 - smoothstep(0.12, 0.55, dusk)) * smoothstep(0.04, 0.15, nz);
            float lights = (town + dust + hub + dense * dense * 0.05) * (0.62 + 0.38 * u.motion.w + 1.9 * wave.w) * night * quiet;
            rgb += mix(lo, float3(1), 0.35) * lights * (1 - 0.5 * cloud);
            // 經緯網：每 5°，靠近地平線時淡出以免糊成一片。
            const float step_ = PI / 36;
            float2 l = abs(fract(float2(around, lat) / step_ + 0.5) - 0.5) * step_ * R;
            float lineLat = 1 - smoothstep(0.25, 0.25 + 1.2 / scale, l.y);
            float lineLon = (1 - smoothstep(0.25, 0.25 + 1.2 / scale, l.x * max(nz, 0.02))) * smoothstep(0.05, 0.16, nz);
            rgb += rich * max(lineLat, lineLon) * (0.10 + 0.05 * u.motion.z + 0.34 * wave.w) * (0.35 + 0.65 * smoothstep(0.02, 0.12, nz)) * quiet;
        }

        // 大氣在盤面上的散射：視線穿過的大氣越斜越厚。
        float day = 0.30 + 0.70 * exp(-d * d / (size.x * size.x * 0.16)), dawn = exp(-abs(d) / (size.x * 0.13));
        float air = pow(0.075 / (nz + 0.045), 1.25) * (1 - 0.32 * u.ink[0].w);
        float swell = 1 + 0.9 * u.motion.z + 0.8 * wave.x;
        rgb += mix(mid, lo, saturate(air * 0.6 - 0.1)) * air * 0.30 * day * swell;
        rgb += mix(lo, float3(1), 0.4) * exp(-depth / (3.2 * unit * swell)) * dawn * (0.35 + 0.9 * u.sun.y);
        // 中性配色沒有色相，幾層光加起來只會是一片白：柔和地封頂，太陽與地平線才分得出來。
        rgb = mix(rgb, 0.72 * (1 - exp(-rgb / 0.72)), u.ink[0].w);
        // 標籤是淺色的字：重拍時底下的光再強也留一塊柔和的暗處。
        rgb = mix(rgb, min(rgb, u.deep.rgb * 1.5), 0.75 * hush);

        int count = int(u.span.z + 0.5);
        if (count > 0) {
            // 光束照在地表的倒映。
            float x = (ang / u.span.x * 0.5 + 0.5) * float(count) - 0.5;
            int i = int(floor(x + 0.5));
            if (i >= 0 && i < count) {
                float pitch = 2 * u.span.x * R / float(count);
                float L = bands[i].x;
                float dx = (x - float(i)) * pitch;
                float pool = L * exp(-depth / ((2 + 6 * L) * unit)) * (0.35 + 0.65 * bell(dx / (pitch * 0.33)));
                rgb += palette3(u.audio.color, (x + 0.5) / float(count)) * pool * 0.55;
            }
            // 頻率刻度：刻在地平線內側的對數尺，十倍頻是長刻。
            float t = ang / u.span.x * 0.5 + 0.5;
            if (!small && t > -0.01 && t < 1.01) {
                float hertz = 30 * exp(t * 6.27914), decade = pow(10.0, floor(log10(hertz) + 0.001));
                float unit_ = max(1.0, round(hertz / decade)) * decade;
                float tx = abs(log(hertz / unit_)) / 6.27914 * 2 * u.span.x * R;
                float major = unit_ / decade > 9.5 || unit_ / decade < 1.5 ? 1.0 : 0.0;
                float tick = (1 - smoothstep(0.25 + 0.15 * major, 0.25 + 0.15 * major + 1.2 / scale, tx)) * smoothstep(1.4, 2.2, depth / unit)
                           * (1 - smoothstep(0.0, 0.8, depth / unit - (3.4 + 3.2 * major)));
                rgb = mix(rgb, mix(lo, float3(1), 0.55), tick * (0.42 + 0.48 * major));
            }
        }
        return float4(rgb, 1);
    }

    // 爆點的太陽：張力時是地平線上脹大的暗紅火球，爆發後變成白熱、射出光芒。畫在大氣與光束後面。
    inline float4 giant(constant OrbitUniforms &u, float2 p) {
        float2 dir = float2(sin(u.sun.x), -cos(u.sun.x)), q = p - (u.planet.xy + dir * (u.planet.z + u.star.x));
        float r = max(u.star.y, 0.05), d = length(q), x = d / r, heat = u.star.z, gray = u.ink[0].w, unit = u.sun.w;
        float mu = sqrt(max(1 - x * x, 0.0));
        float3 lo = u.audio.color[0].rgb;
        float3 rim = mix(float3(0.86, 0.13, 0.09), float3(0.45), gray), core = mix(float3(1.0, 0.55, 0.22), float3(0.80), gray);
        float2 cells = q / r * 3.2 + float2(u.audio.clock.x * 0.30, 3);
        float boil = fbm(cells + 1.6 * vnoise(cells * 0.8 + 9.0), 4) * 1.07;
        float3 ember = mix(rim, core, saturate(mu * 0.9 + 0.35 * (boil - 0.5))) * (0.80 + 0.40 * boil);
        // 剛炸開時是金色的火球，翻騰的米粒組織看得見，再冷卻回配色。
        float gold = (1 - smoothstep(0.5, 1.6, u.rays.y)) * (1 - gray);
        float3 warm = mix(lo, float3(1.0, 0.52, 0.20), gold), pale = mix(mix(lo, float3(1), 0.7), float3(1.0, 0.92, 0.70), gold);
        float3 hot = mix(warm, pale, saturate(0.10 + 0.95 * mu * mu + 1.1 * (boil - 0.55))) * (1.02 + 0.45 * mu * mu);
        float disc = 1 - smoothstep(r - 0.8, r + 0.5, d);
        float halo = exp(-max(d - r, 0.0) / (r * mix(0.55, 0.9, heat) + unit)) * mix(0.62, 0.80, heat);
        float angle = atan2(q.x, -q.y), t = u.rays.y;
        float beam = pow(vnoise(float2(angle * 5.5 + u.rays.z * 40, 2 + t * 0.35)), 2.2) + 0.7 * pow(vnoise(float2(angle * 17 - t * 0.3, u.rays.z * 17)), 3.0);
        float ray = u.rays.x * beam * exp(-max(d - r, 0.0) / (u.audio.view.y / u.audio.view.z * 0.42)) * 1.15;
        float3 glow = mix(mix(rim, core, 0.35), mix(mix(u.audio.color[1].rgb, float3(0.95, 0.30, 0.12), 0.8 * gold), warm, exp(-max(d - r, 0.0) / (1.6 * r))), heat);
        float4 c = pigment(glow, 0.88 * (1 - exp(-1.05 * (max(halo, 0.0) + ray))), gray);
        return over(c, float4(mix(ember, hot, heat), 1) * disc) * u.star.w;
    }

    fragment float4 orbit_scene(FullscreenOut in [[stage_in]], constant OrbitUniforms &u [[buffer(0)]], const device float4 *bands [[buffer(1)]]) {
        float2 size = u.audio.view.xy / u.audio.view.z;
        float2 p = in.uv * size, q = p - u.planet.xy;
        float R = u.planet.z, rr = length(q), alt = rr - R, unit = u.sun.w, scale = u.span.w;
        float ang = atan2(q.x, -q.y), s = ang * R;
        float side = 1 - smoothstep(0.33, 0.495, abs(p.x / size.x - 0.5));

        // 傾斜的自轉軸：地面從地平線後面升起、斜斜地流向觀者。
        float3 N = float3(q.x, -q.y, sqrt(max(R * R - rr * rr, 0.0))) / R;
        const float ct = 0.9681, st = 0.2505;
        float3 P = float3(N.x * ct + N.y * st, N.y * ct - N.x * st, N.z);
        float lat = asin(clamp(P.x, -1.0, 1.0)), lon = atan2(P.z, P.y);
        float shade;
        float4 wave = shock(u, s, alt, size.x, size.y, lon, shade);

        float4 c = 0;
        float d = s - u.sun.x * R;
        if (alt > -1.5 * unit) {
            float up = max(alt, 0.0);
            if (u.detail.y < 0.5) c = sky(u, p, up, size);
            // 日出方向的扇形微光。
            float2 fromSun = q - float2(sin(u.sun.x), -cos(u.sun.x)) * (R - 5 * unit);
            float fan = atan2(fromSun.x, -fromSun.y), reach = length(fromSun);
            float rays = vnoise(float2(fan * 9 + 3, u.audio.clock.x * 0.12)) * vnoise(float2(fan * 23 - 5, 4 - u.audio.clock.x * 0.09));
            float godray = rays * exp(-reach / (size.y * 0.24)) * (0.12 + 0.85 * u.sun.y) * side;
            c = over(c, pigment(u, mix(u.audio.color[1].rgb, u.audio.color[0].rgb, 0.5), godray));
            c = over(c, atmosphere(u, up, s, size, wave.x, side));
            float4 rods = beams(u, bands, ang, rr, alt, s, wave.x, wave.z);
            c = over(c, rods);
            // 爆點：天空與光束讓一步，巨大的太陽在它們後面，光束只留下淡淡的剪影。
            if (u.star.w > 0) {
                float4 blaze = giant(u, p) * side;
                c = over(c * (1 - u.rays.w), blaze);
                c = over(c, rods * 0.30 * saturate(blaze.a));
            }
            if (u.detail.y < 0.5) c = over(c, satellite(u, p, s, size));
            float shell = wave.y * side;
            c = over(c, pigment(u, mix(u.ink[1].rgb, u.ink[2].rgb, 0.4), shade * side * 0.60));
            c = over(c, float4(mix(u.audio.color[1].rgb, float3(1), 0.10 + 0.30 * saturate(shell)) * shell, saturate(shell)));
            // 行星本體在兩側淡出的地方，天空的下緣也要跟著柔和結束。
            c *= smoothstep(-1.5, 0.3, alt / unit);
        }
        // 行星遮住地平線以下的一切（一個像素內過渡）。
        float ground = saturate(0.5 - alt * scale);
        if (ground > 0) {
            float4 g = surface(u, bands, p, q, min(rr, R), ang, s, size, wave, lat, lon);
            // 下緣往兩側收成透鏡形再淡出，不會留下一條筆直的切邊。
            float wing = p.x / size.x * 2 - 1;
            float body = 0.96 * (1 - smoothstep(0.80, 1.06, abs(wing))) * smoothstep(0.0, 11.0 * unit, size.y - p.y - 7 * unit * wing * wing);
            c = c * (1 - ground * body) + float4(g.rgb * body, body) * ground;
        }

        // 地平線的亮線：日出處最亮，鼓點的光從那裡往兩側跑。
        float dawn = exp(-abs(d) / (size.x * 0.085)), wide = exp(-d * d / (size.x * size.x * 0.13));
        float limb = bell((alt - 0.1) / (0.55 * unit + 0.35 * dawn * unit));
        float line = limb * (0.30 + 0.34 * wide + 0.95 * dawn * (0.35 + u.sun.y) + 0.22 * u.motion.z + 2.1 * wave.x) * side * (1 - 0.32 * u.ink[0].w);
        c = over(c, float4(mix(mix(u.audio.color[1].rgb, u.audio.color[0].rgb, 0.6), float3(1), saturate(0.25 + 0.55 * dawn + 0.4 * wave.x)) * line, saturate(line)));

        // 太陽：被行星遮住大半，鼓點讓它探出頭；沿地平線有一道細長的眩光。
        float rise = u.sun.y;
        float2 sunP = float2(d, alt - (-2.2 + 3.6 * rise) * unit) / unit;
        float cut = smoothstep(-1.2, 0.4, alt / unit);
        float r2 = dot(sunP, sunP);
        float disc = exp(-r2 / (4.0 + 10 * rise)) * (0.8 + 2.8 * rise) * cut;
        float corona = rise * 0.9 / pow(1 + r2 / 70, 1.6) * mix(0.35, 1.0, cut);
        float flare = rise * exp(-abs(d) / (34 * unit)) * bell(alt / (0.8 * unit)) * 1.1;
        float light = disc + corona + flare;
        // 爆點的大太陽出來時，平常的小太陽讓位。
        if (u.star.w > 0) light *= 1 - 0.85 * u.star.w;
        c = over(c, float4(mix(u.audio.color[0].rgb, float3(1), 0.15 + 0.82 * saturate(disc * 1.4)) * light, saturate(light)));
        return c;
    }
    """ + OrbitDropShaders.source)
}
