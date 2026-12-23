import simd

/// 「軌道」的 uniform，與 MSL 的 `OrbitUniforms` 逐位元相同（全部是 float4）。
struct OrbitUniforms: BitwiseCopyable {
    var audio: GPUAudio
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
}

enum OrbitShaders {
    static let source = GPUShader("""
    struct OrbitUniforms {
        GPUAudio audio;
        float4 planet, span, sun, motion, orbit, satellite, detail;
        float4 meteor[2];
        float4 meteorLight;
        float4 wave[4];
    };

    inline float bell(float x) { return exp(-x * x); }
    inline float4 over(float4 dst, float4 src) { return src + dst * (1 - saturate(src.a)); }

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

    // 城市燈火：每格最多一盞；foot 是一個像素在 x（自轉方向）佔幾格，靠近地平線時改用平均亮度，不會閃爍。
    inline float lamps(float2 uv, float2 per, float foot, float keep, float radius) {
        float2 i = floor(uv), f = fract(uv);
        i = i - per * floor(i / per);
        float2 r = hash22(i + 3.1);
        float on = step(1 - keep, hash21(i + 11.7));
        float2 d = f - (0.28 + 0.44 * r);
        float wide = max(radius, foot * 0.62);
        float spot = exp(-d.x * d.x / (wide * wide) - d.y * d.y / (radius * radius)) * radius / wide;
        float mean = keep * radius * radius * 1.4;
        return mix(on * (0.35 + 0.65 * r.x) * spot, mean, smoothstep(0.16, 0.42, foot));
    }

    // 大鼓沿地平線跑的光與升起的激波。回傳 x 地平線上的光、y 激波亮度、z 激波把光束推開的量（pt）、w 地面波前。
    inline float4 shock(constant OrbitUniforms &u, float s, float alt, float width, float height, float lon) {
        float4 sum = 0;
        float unit = u.sun.w;
        for (int k = 0; k < 4; k++) {
            float4 w = u.wave[k];
            if (w.y <= 0) continue;
            float away = s - u.sun.x * u.planet.z, soft = width * 0.07;
            float far = (sqrt(away * away + soft * soft) - soft) / (width * 1.7);
            float t = w.x - far;
            if (t <= 0) continue;
            float hit = w.y * smoothstep(0.0, 0.018, t) * (1 - 0.35 * saturate(far * 2.2));
            sum.x += hit * exp(-t * 9.0);
            // 先快後慢地上升，越高越寬、越淡。
            float top = height * 0.56 * (1 - exp(-t * 2.4));
            float thick = unit * (1.0 + 7.0 * t);
            float x = (alt - top) / thick;
            float fade = hit * exp(-t * 3.7) * smoothstep(0.0, 0.05, t) * 1.25;
            sum.y += fade * (bell(x) + 0.22 * exp(min(x, 0.0) * 0.35) * step(x, 0.0));
            sum.z += fade * x * bell(x * 0.8) * 2.4;
            sum.w += hit * bell((lon - t * 0.62) / (0.012 + 0.03 * t)) * exp(-t * 2.2);
        }
        return sum;
    }

    inline float3 skyInk(constant OrbitUniforms &u) {
        return mix(float3(0.016, 0.024, 0.055), u.audio.color[1].rgb * 0.13 + u.audio.color[2].rgb * 0.03, 0.55);
    }

    // 天空：夜色、星星、流星、衛星（都在行星後面）。
    inline float4 sky(constant OrbitUniforms &u, float2 p, float alt, float s, float2 size) {
        float unit = u.sun.w, activity = u.audio.clock.z, time = u.audio.clock.x;
        bool small = u.detail.y > 0.5;
        float side = 1 - smoothstep(0.32, 0.50, abs(p.x / size.x - 0.5));
        // 夜空是貼在地平線上的橢圓穹頂，往上往外散掉，淺色桌布上才不會露出視窗的矩形。
        float2 dome = float2((p.x / size.x - 0.5) / 0.52, alt / (size.y * 0.66));
        float shade = saturate(1 - dot(dome, dome));
        float night = shade * shade * (0.40 + 0.30 * exp(-alt / (size.y * 0.24)));
        float4 c = float4(mix(skyInk(u) * 1.6, u.audio.color[1].rgb * 0.32 + u.audio.color[2].rgb * 0.06, 0.35 + 0.45 * exp(-alt / (size.y * 0.25))) * night, night);
        if (small) return c;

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
            float mag = layer == 0 ? 0.35 + 0.65 * hash21(i + 9.0) : 0.28;
            float twinkle = 1 + 0.35 * activity * sin(time * (2.0 + 3.0 * r.x) + r.y * TAU);
            float core = 0.42 + 0.30 * mag;
            float light = mag * twinkle * (exp(-d * d / (core * core)) + 0.10 * mag / (1 + d * d * 0.9) * (1 - smoothstep(3.0, 5.0, d)));
            float3 tint = mix(mix(u.audio.color[0].rgb, u.audio.color[2].rgb, r.y), float3(1), 0.62);
            light *= clear * side;
            c = over(c, float4(tint * light, light * 0.85));
        }
        for (int k = 0; k < 2; k++) {
            float light = u.meteorLight[k];
            if (light <= 0) continue;
            float2 head = u.meteor[k].xy, tail = u.meteor[k].zw, ba = tail - head, pa = p - head;
            float t = saturate(dot(pa, ba) / max(dot(ba, ba), 1e-4));
            float d = length(pa - ba * t) / unit;
            float w = mix(1.1, 0.3, t);
            float glow = light * (pow(1 - t, 1.8) * bell(d / w) + 0.35 * bell(length(pa) / (3.2 * unit)));
            c = over(c, float4(mix(u.audio.color[1].rgb, float3(1), 0.4 + 0.55 * (1 - t)) * glow * 1.7, saturate(glow)));
        }

        return c;
    }

    // 衛星：軌道虛線、越靠近頭越亮的尾跡、機體與太陽能板；在光束前面、行星後面。
    inline float4 satellite(constant OrbitUniforms &u, float2 p, float s, float2 size) {
        float unit = u.sun.w;
        float side = 1 - smoothstep(0.36, 0.49, abs(p.x / size.x - 0.5));
        float4 c = 0;
        float2 q = p - u.orbit.xy;
        q = float2(q.x * u.satellite.x + q.y * u.satellite.y, q.y * u.satellite.x - q.x * u.satellite.y);
        float2 k = q / u.orbit.zw;
        float f = length(k);
        float d = abs(f - 1) / max(length(q / (u.orbit.zw * u.orbit.zw)) / max(f, 1e-4), 1e-4);
        float angle = atan2(k.y, k.x), behind = u.satellite.z - angle;
        behind -= TAU * floor(behind / TAU);
        float dash = smoothstep(0.30, 0.42, abs(fract(angle * 26) - 0.5));
        float path = bell(d / 0.45) * dash * 0.16 * side;
        float tail = u.satellite.w > 0.004 ? exp(-behind / u.satellite.w) * bell(d / (0.42 + 0.5 * exp(-behind * 9))) : 0;
        float2 home = u.orbit.zw * float2(cos(u.satellite.z), sin(u.satellite.z)), rel = (q - home) / unit;
        float2 dir = normalize(u.orbit.zw * float2(-sin(u.satellite.z), cos(u.satellite.z)) + 1e-5);
        float2 body = float2(dot(rel, dir), dot(rel, float2(-dir.y, dir.x)));
        float hull = 1 - smoothstep(0.2, 0.9, sdBox(body, float2(1.5, 1.1), 0.6));
        float panel = 1 - smoothstep(0.0, 0.7, sdBox(float2(body.x, abs(body.y) - 4.0), float2(0.9, 2.0), 0.2));
        // 越靠近日出方向，板子反射的光越強。
        float glint = 0.7 + 1.3 * bell((s - u.sun.x * u.planet.z) / (size.x * 0.14)) * (0.5 + u.sun.y);
        float3 white = mix(u.audio.color[0].rgb, float3(1), 0.7);
        float shade = 0.38 * (1 - smoothstep(0.0, 1.6, min(sdBox(body, float2(1.5, 1.1), 0.6), sdBox(float2(body.x, abs(body.y) - 4.0), float2(0.9, 2.0), 0.2))));
        c = over(float4(white * (path + tail * 0.95), (path + tail) * 0.8), float4(skyInk(u) * shade, shade));
        c = over(c, float4(mix(u.audio.color[1].rgb, float3(1), 0.35) * panel * 0.85 * glint, panel * 0.95));
        c = over(c, float4(white * hull * 1.25 * glint, hull));
        return c;
    }

    // 大氣：貼著地平線的亮層、散射層、外層薄霾；往日出方向較亮較厚，低頻讓它變厚。
    inline float4 atmosphere(constant OrbitUniforms &u, float alt, float s, float2 size, float run, float side) {
        float unit = u.sun.w, bass = u.motion.z, sunS = u.sun.x * u.planet.z;
        float d = s - sunS;
        float day = 0.20 + 0.80 * exp(-d * d / (size.x * size.x * 0.13));
        float dawn = exp(-abs(d) / (size.x * 0.10));
        float swell = 1 + 1.15 * bass + 0.9 * run + 0.35 * dawn - 0.35 * u.sun.z;
        float h1 = unit * 1.9 * swell, h2 = unit * 8.0 * swell, h3 = unit * 26 * (1 + 0.5 * bass);
        float3 lo = mix(u.audio.color[0].rgb, float3(1), 0.35), mid = u.audio.color[1].rgb, hi = mix(u.audio.color[2].rgb, u.audio.color[1].rgb, 0.35);
        float a1 = exp(-alt / h1) * ((0.55 + 0.40 * bass + 0.5 * dawn) * day + 0.75 * run);
        float a2 = exp(-alt / h2) * ((0.42 + 0.25 * bass) * day + 0.30 * run);
        float a3 = exp(-alt / h3) * 0.17 * day;
        float3 rgb = lo * a1 + mid * a2 + hi * a3;
        float a = saturate(a1 * 0.95 + a2 * 1.15 + a3 * 1.3);
        return float4(rgb, a) * side;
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
            c = float4(hue * veil * 0.42, veil * 0.48);
        }

        float aa = 0.55 / u.span.w;
        float w0 = clamp(pitch * 0.17, 0.45, 1.15 * unit);
        for (int k = -1; k <= 1; k++) {
            int i = near + k;
            if (i < 0 || i >= count) continue;
            float4 b = bands[i];
            float L = b.x * maxLen;
            float dx = (x - float(i)) * pitch * spread;
            float3 hue = palette3(u.audio.color, n > 1 ? float(i) / (n - 1) : 0);
            // 光束背後的一點陰影：淺色配色在淺色桌布上靠它分得出來。
            float under = 0.34 * bell(dx / max(pitch * 0.42, 1.0)) * (1 - smoothstep(-1.0, 2.2, alt - L)) * smoothstep(0.5, 6.0, L);
            c = over(c, float4(skyInk(u) * under, under));
            if (L > 0.4) {
                float h = saturate(alt / L);
                float reach = 1 - smoothstep(-1.2, 0.8, alt - L);
                float tip = exp(-max(L - alt, 0.0) / (2.2 * unit + L * 0.07));
                // 光柱：底部亮、往上柔和衰減，頂端再亮起來。
                float body = 0.22 + 0.62 * pow(1 - h, 1.6) + 0.95 * tip + 1.1 * run * exp(-alt / (18 * unit));
                // 越往上越細、邊緣柔和，像光而不是棍子。
                float w = w0 * (1.45 - 0.55 * h), e = abs(dx) / w;
                float core = exp(-e * e * e) * reach;
                float skirt = bell(dx / (pitch * (0.34 + 0.24 * (1 - h)))) * reach * (0.10 + 0.24 * pow(1 - h, 1.2) + 0.28 * tip);
                float light = core * body + skirt * (1 - core * 0.7);
                // 光束從大氣的顏色長出來，往上才變成自己的顏色。
                float3 rgb = mix(mix(hue, u.audio.color[1].rgb, 0.16 + 0.42 * pow(1 - h, 1.5)), float3(1), 0.04 + 0.45 * tip + 0.25 * run * exp(-alt / (18 * unit)));
                c = over(c, float4(rgb * light, saturate(light * 1.15)));
                float2 q = float2(dx / (w0 * 1.08), (alt - L + 0.9 * unit) / (1.75 * unit));
                float bead = exp(-dot(q, q)) * smoothstep(1.0, 6.0, L / unit);
                c = over(c, float4(mix(hue, float3(1), 0.75) * bead * (1.08 + 0.5 * b.x), bead));
            }
            if (b.y > 0.015 && u.detail.y < 0.5) {
                float2 q = float2(dx, alt - b.y * maxLen - 3.6 * unit);
                float gap = smoothstep(0.004, 0.05, b.y - b.x);
                float rim = (1 - smoothstep(0.6, 2.2, length(q) / unit)) * 0.28 * gap;
                c = over(c, float4(skyInk(u) * rim, rim));
                float dot_ = (1 - smoothstep(-aa, aa, length(q) - 0.85 * unit)) * 0.9 * gap;
                c = over(c, float4(mix(hue, float3(1), 0.45) * dot_, dot_));
            }
        }
        return c;
    }

    // 行星表面：夜面、城市燈火、經緯網、地平線附近的大氣散射與光束的倒映。
    inline float4 surface(constant OrbitUniforms &u, const device float4 *bands, float2 q, float rr, float ang, float s, float2 size, float4 wave, float3 P,
                          float lat, float lon) {
        float unit = u.sun.w, R = u.planet.z, depth = max(R - rr, 0.0), scale = u.span.w;
        bool small = u.detail.y > 0.5;
        float nz = max(sqrt(max(1 - rr * rr / (R * R), 0.0)), 0.004);
        float d = s - u.sun.x * R;
        float day = 0.30 + 0.70 * exp(-d * d / (size.x * size.x * 0.16)), dawn = exp(-abs(d) / (size.x * 0.13));
        float3 lo = u.audio.color[0].rgb, mid = u.audio.color[1].rgb;
        float3 rgb = skyInk(u) * 0.75;

        float around = lon - u.motion.x;
        float footLon = 1 / (R * max(P.y > 0 ? length(float2(P.z, 0)) : 1.0, 0.004) * scale);
        if (!small) {
            // 自轉一圈 = 整數格，所有層都接得起來。
            const float K = 72;
            float2 g = float2(around / TAU * K, lat / TAU * K);
            float2 per = float2(K, 4096);
            int octaves = u.detail.x > 1.5 ? 5 : (u.detail.x > 0.5 ? 4 : 3);
            float land = pfbm(g * 2 + float2(0, 40), per * 2, octaves);
            float coast = smoothstep(0.44, 0.60, land);
            float dense = smoothstep(0.40, 0.78, pnoise(g * 6 + float2(0, 90), per * 6)) * coast;
            float footCell = footLon / TAU * K;
            // 大城的光芒由許多細碎的燈組成，沿著海岸與道路聚集。
            // 自轉方向被透視壓扁，格子在那個方向放大，靠近地平線仍看得到一盞一盞的燈。
            float town = lamps(g * float2(6, 13) + float2(0, 300), per * float2(6, 13), footCell * 6, 0.70 * dense + 0.03 * coast, 0.17) * 1.35;
            float dust = u.detail.x > 0.5 ? lamps(g * float2(11, 26) + float2(0, 900), per * float2(11, 26), footCell * 11, 0.85 * dense, 0.23) * 0.80 : 0;
            float hub = lamps(g * float2(3, 5) + float2(0, 700), per * float2(3, 5), footCell * 3, 0.34 * coast, 0.085) * 1.6;
            float haze = dense * dense * 0.055;
            float road = 0;
            if (u.detail.x > 0.5) {
                float ridge = 1 - abs(2 * pnoise(g * 5 + float2(0, 510), per * 5) - 1);
                road = pow(ridge, 18.0) * 0.20 * coast * (1 - smoothstep(0.03, 0.10, footCell * 5));
            }
            float mood = 0.62 + 0.38 * u.motion.w + 1.9 * wave.w;
            // 文字那一列的燈火調暗，小字才讀得清楚。
            float quiet = bell((q.y + u.planet.y - size.y + 18.5 * unit) / (7.5 * unit)) * (1 - smoothstep(0.21, 0.26, abs(q.x) / size.x));
            float lights = (town + dust + hub + haze + road) * mood * (1 - 0.72 * quiet);
            rgb += (coast - 0.5) * 0.020 * mid;
            rgb += mix(lo, float3(1), 0.25) * lights;
            // 經緯網：每 5°，靠近地平線時淡出以免糊成一片。
            const float step_ = PI / 36;
            float2 m = float2(around, lat) / step_;
            float2 l = abs(fract(m + 0.5) - 0.5) * step_ * R;
            float lineLat = 1 - smoothstep(0.25, 0.25 + 1.2 / scale, l.y);
            float lineLon = (1 - smoothstep(0.25, 0.25 + 1.2 / scale, l.x * max(nz, 0.02))) * smoothstep(0.05, 0.16, nz);
            rgb += mid * max(lineLat, lineLon) * (0.085 + 0.05 * u.motion.z + 0.30 * wave.w) * (0.35 + 0.65 * smoothstep(0.02, 0.12, nz));
        }

        // 大氣在盤面上的散射：視線穿過的大氣越斜越厚。
        float air = pow(0.075 / (nz + 0.045), 1.25);
        float swell = 1 + 0.9 * u.motion.z + 0.8 * wave.x;
        rgb += mix(mid, lo, saturate(air * 0.6 - 0.1)) * air * 0.30 * day * swell;
        rgb += mix(lo, float3(1), 0.4) * exp(-depth / (3.2 * unit * swell)) * dawn * (0.35 + 0.9 * u.sun.y);

        // 光束照在地表的倒映。
        int count = int(u.span.z + 0.5);
        if (count > 0) {
            float x = (ang / u.span.x * 0.5 + 0.5) * float(count) - 0.5;
            int i = int(floor(x + 0.5));
            if (i >= 0 && i < count) {
                float pitch = 2 * u.span.x * R / float(count);
                float L = bands[i].x;
                float dx = (x - float(i)) * pitch;
                float pool = L * exp(-depth / ((2.5 + 9 * L) * unit)) * (0.35 + 0.65 * bell(dx / (pitch * 0.33)));
                rgb += palette3(u.audio.color, (x + 0.5) / float(count)) * pool * 0.55;
            }
            // 刻度：刻在地平線內側，每 1/32 一短刻。
            if (!small) {
                float t = (ang / u.span.x * 0.5 + 0.5) * 32;
                float span32 = 2 * u.span.x * R / 32;
                float tx = abs(fract(t + 0.5) - 0.5) * span32;
                float inside = step(-0.01, t) * step(t, 32.01);
                float long_ = fmod(floor(t + 0.5), 8.0) < 0.5 ? 1.0 : 0.0;
                float tick = (1 - smoothstep(0.25, 0.25 + 1.2 / scale, tx)) * inside
                           * smoothstep(1.4, 2.2, depth / unit) * (1 - smoothstep(0.0, 0.8, depth / unit - (long_ > 0.5 ? 5.6 : 3.6)));
                rgb = mix(rgb, mix(lo, float3(1), 0.5), tick * (long_ > 0.5 ? 0.62 : 0.36));
            }
        }
        return float4(rgb, 1);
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
        float4 wave = shock(u, s, alt, size.x, size.y, lon);

        float4 c = 0;
        float d = s - u.sun.x * R;
        float3 hot = mix(u.audio.color[0].rgb, float3(1), 0.6);
        if (alt > -1.5 * unit) {
            float up = max(alt, 0.0);
            c = sky(u, p, up, s, size);
            // 日出方向的扇形微光。
            float2 fromSun = q - float2(sin(u.sun.x), -cos(u.sun.x)) * (R - 5 * unit);
            float fan = atan2(fromSun.x, -fromSun.y), reach = length(fromSun);
            float rays = vnoise(float2(fan * 9 + 3, u.audio.clock.x * 0.12)) * vnoise(float2(fan * 23 - 5, 4 - u.audio.clock.x * 0.09));
            float godray = rays * exp(-reach / (size.y * 0.24)) * (0.12 + 0.85 * u.sun.y) * side;
            c = over(c, float4(mix(u.audio.color[1].rgb, hot, 0.45) * godray, godray * 0.6));
            c = over(c, atmosphere(u, up, s, size, wave.x, side));
            c = over(c, beams(u, bands, ang, rr, alt, s, wave.x, wave.z));
            if (u.detail.y < 0.5) c = over(c, satellite(u, p, s, size));
            float shell = wave.y * side;
            c = over(c, float4(mix(u.audio.color[1].rgb, hot, 0.55) * shell * 0.85, saturate(shell * 0.62)));
            // 行星本體在兩側淡出的地方，天空的下緣也要跟著柔和結束。
            c *= smoothstep(-1.5, 0.3, alt / unit);
        }
        // 行星遮住地平線以下的一切（一個像素內過渡）。
        float ground = saturate(0.5 - alt * scale);
        if (ground > 0) {
            float4 g = surface(u, bands, q, min(rr, R), ang, s, size, wave, P, lat, lon);
            // 下緣往兩側收成透鏡形再淡出，不會留下一條筆直的切邊。
            float wing = p.x / size.x * 2 - 1;
            float body = 0.95 * (1 - smoothstep(0.80, 1.06, abs(wing))) * smoothstep(0.0, 17.0 * unit, size.y - p.y - 13 * unit * wing * wing);
            c = c * (1 - ground * body) + float4(g.rgb * body, body) * ground;
        }

        // 地平線的亮線：日出處最亮，鼓點的光從那裡往兩側跑。
        float dawn = exp(-abs(d) / (size.x * 0.085)), wide = exp(-d * d / (size.x * size.x * 0.13));
        float limb = bell((alt - 0.1) / (0.55 * unit + 0.35 * dawn * unit));
        float line = limb * (0.30 + 0.34 * wide + 0.95 * dawn * (0.35 + u.sun.y) + 0.22 * u.motion.z + 2.1 * wave.x) * side;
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
        c = over(c, float4(mix(u.audio.color[0].rgb, float3(1), 0.45 + 0.52 * saturate(disc * 1.4)) * light, saturate(light)));
        return c;
    }
    """)
}
