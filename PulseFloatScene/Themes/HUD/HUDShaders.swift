/// 儀表主圖的 MSL：前景是熾熱的頻譜燈絲與掃描線填色，後面是往深處退去的頻譜歷史。
/// 每個像素由前往後算一次，近的曲面遮住遠的線（隱藏線消除），桌布仍然透得過來。
enum HUDShaders {
    static let source = GPUShader("""
    struct Plot {
        float4 view;     // 寬高 pt、每 pt 像素數、效果強度
        float4 area;     // x0、x1、基線 y、振幅（pt）
        float4 depth;    // 基線到地平線的高度、透視係數、列數、捲動相位 0…1
        float4 ring;     // 最新一列的索引、欄數、頻段數、歷史列總數
        float4 tone;     // 細節尺度（縮圖較小，最大 1）、保留、線寬、掃描線間距（px，0 為關閉）
        float4 color[3]; // 配色（sRGB）；color[0].w 為 1 時用平滑內插
        float4 deep;     // 暗部（燻黑玻璃）
        float4 marks[2]; // 主要頻率刻度的位置 0…1（最多 8 個，負值略過）
    };
    // 資料列：0…列總數−1 歷史、接著是即時、峰值、熱度。
    inline float row(const device float *data, constant Plot &u, float r, float x) {
        float columns = u.ring.y, c = saturate(x) * (columns - 1);
        uint base = uint(r) * uint(columns), last = uint(columns) - 1, i = uint(c), j = min(i + 1, last);
        float t = c - float(i), b = data[base + i], d = data[base + j];
        if (u.color[0].w < 0.5) return mix(b, d, t);
        // 大視窗裡一欄超過好幾個像素：用三次 B-spline，曲線才沒有折角。
        float a = data[base + (i > 0 ? i - 1 : 0)], e = data[base + min(j + 1, last)], q = 1 - t;
        return (q * q * q * a + (3 * t * t * t - 6 * t * t + 4) * b + (3 * q * q * q - 6 * q * q + 4) * d + t * t * t * e) / 6;
    }
    // 曲線在這一點的（帶號距離、高度值）；正距離在曲線下方。
    inline float2 curveAt(const device float *data, constant Plot &u, float r, float x, float width, float amp, float baseY, float y) {
        float h = 0.9 / width, v = row(data, u, r, x), before = row(data, u, r, x - h), after = row(data, u, r, x + h);
        float slope = (after - before) / (2 * h) * amp / width, top = baseY - max(v, max(before, after)) * amp, low = baseY - min(v, min(before, after)) * amp;
        float d = (y - (baseY - v * amp)) / sqrt(1 + slope * slope), outside = max(max(top - y, y - low), 0.0);
        // 陡坡旁的一階距離會低估：超出附近曲線的上下範圍時改用垂直距離。
        return float2(d < 0 ? min(d, -outside) : max(d, outside), v);
    }
    // 到前景曲線的真正距離（附近六小段取最小）：一階近似在尖峰上方會拖出直條狀的假影。
    inline float liveDistance(const device float *data, constant Plot &u, float r, float2 p) {
        const float gap = 1.6;
        float width = u.area.y - u.area.x, best = 1e6;
        float2 last = float2(0);
        for (int i = -3; i <= 3; i++) {
            float x = clamp(p.x + float(i) * gap, u.area.x, u.area.y);
            float2 q = float2(x, u.area.z - row(data, u, r, (x - u.area.x) / width) * u.area.w);
            if (i > -3) best = min(best, sdSegment(p, last, q));
            last = q;
        }
        return best;
    }
    inline float stroke(float d, float halfWidth, float px) { return smoothstep(halfWidth + 0.5 * px, halfWidth - 0.5 * px, abs(d)) * saturate(halfWidth * 2 / px); }
    // 中間明度：深色與淺色桌布都看得到的線色。
    inline float3 middle(float3 c, float target) {
        float l = max(luma(c), 0.02);
        float3 s = l > target ? c * (target / l) : mix(c, float3(1), (target - l) / (1.001 - l));
        return saturate(mix(float3(luma(s)), s, 1.35));
    }

    // 近白色的配色端（冰川、單色）換成同一組配色的中間色：光暈與填色才有顏色，淺色桌布上也不會糊成一片白。
    inline float3 rich(float3 c, constant float4 *color) { return mix(c, mix(color[1].rgb, color[2].rgb, 0.30), 0.85 * smoothstep(0.45, 0.80, min(c.r, min(c.g, c.b)))); }

    // 填色底層的有色玻璃：中間明度、加深飽和度，疊在米白或灰色桌布上仍看得出配色。
    inline float3 stained(float3 c) {
        // 沒有色相可用的配色（單色、石墨）改用更深的煙燻色撐出對比。
        float chroma = max(c.r, max(c.g, c.b)) - min(c.r, min(c.g, c.b));
        float3 m = middle(c, mix(0.24, 0.40, smoothstep(0.05, 0.22, chroma)));
        return saturate(mix(float3(luma(m)), m, mix(1.1, 1.9, smoothstep(0.05, 0.22, chroma))));
    }

    struct Layers { float3 rgb; float a; float3 light; float cover; };
    inline void under(thread Layers &l, float3 c, float a) { l.rgb += (1 - l.a) * c * a; l.a += (1 - l.a) * a; }

    inline Layers plot(float2 p, float2 pixel, constant Plot &u, const device float *data) {
        Layers out = { float3(0), 0, float3(0), 0 };
        float px = 1 / u.view.z, width = u.area.y - u.area.x, baseY = u.area.z, amp = u.area.w;
        float x = (p.x - u.area.x) / width;
        float live = u.ring.w;
        float ends = smoothstep(-0.002, 0.020, x) * smoothstep(1.002, 0.980, x);
        float3 tint = palette3(u.color, x), deepTint = rich(tint, u.color);
        float seen = 1, fine = u.tone.x * u.tone.x;

        if (ends > 0) {
            float2 c = float2(liveDistance(data, u, live, p), row(data, u, live, x));
            float heat = row(data, u, live + 2, x), hw = u.tone.z * (0.5 + 0.30 * heat);
            float body = saturate(c.y * 6);
            // 燈絲：白熱的芯、帶色的外鞘、讓它在淺色桌布上浮出來的暗暈
            float core = stroke(c.x, hw, px) * ends;
            float3 hot = mix(mix(tint, deepTint, 0.45), float3(1), 0.40 + 0.52 * heat);
            under(out, hot, core);
            float sheath = exp(-c.x * c.x / ((3.2 + 5 * heat) * fine)) * ends;
            under(out, deepTint, sheath * (0.34 + 0.24 * heat) * (0.35 + 0.65 * body));
            out.light += deepTint * (core * (0.50 + 0.60 * body + 1.5 * heat) + sheath * 0.35 * heat);

            // 峰值：每個頻段一小段虛線
            float2 k = curveAt(data, u, live + 1, x, width, amp, baseY, p.y + 2.2);
            float cell = abs(fract(x * u.ring.z) - 0.5), cw = width / max(u.ring.z, 1.0);
            float dash = smoothstep(0.30 + 0.5 * px / cw, 0.30 - 0.5 * px / cw, cell);
            float peak = stroke(k.x, 0.55, px) * dash * ends * smoothstep(0.012, 0.03, k.y) * smoothstep(1.0, 3.5, (k.y - c.y) * amp);
            under(out, mix(tint, float3(1), 0.30), peak * 0.80);

            float drop = p.y - (baseY - c.y * amp);
            if (drop > 0 && p.y < baseY) {
                // 填色：燻黑玻璃打底，貼著曲線最亮，往下淡出；細掃描線照著像素對齊
                float g = exp(-drop / max(amp * 0.30, 1.0)), floorGlow = exp(-(baseY - p.y) / 7.0);
                float line = u.tone.w > 0 ? step(fmod(floor(pixel.x), u.tone.w), 0.5) : 0.4;
                float alpha = (0.36 + 0.30 * g) * ends * saturate(drop * 0.6);
                under(out, mix(stained(deepTint), deepTint, 0.55 * g), alpha);
                under(out, mix(deepTint, float3(1), 0.25 * g), line * (0.07 + 0.32 * g + 0.10 * floorGlow) * ends * saturate(drop * 0.5));
                out.light += deepTint * g * line * 0.10 * body;
                seen = mix(1.0, 0.06, ends);
            }
            under(out, mix(u.deep.rgb, deepTint, 0.22), exp(-c.x * c.x / (8.0 * fine)) * 0.50 * ends * seen);
        }

        // 往深處退去的歷史（由近到遠）
        float rows = u.depth.z, scale = u.depth.y, rise = u.depth.x, horizon = baseY - rise;
        float floorS = (p.y - horizon) / rise, floorZ = floorS > 0 ? (1 / floorS - 1) / scale : 1e3;
        float grid = seen, lastLine = 1e3, halo = max(1.3, 2.4 * px);
        for (float k = 0; k < rows; k += 1) {
            float z = k + u.depth.w, s = 1 / (1 + z * scale);
            if (z < floorZ) grid = seen;
            if (seen < 0.07) break; // 被前景填色蓋住的部分不用再算
            float hx = 0.5 + (x - 0.5) / s;
            if (hx < -0.01 || hx > 1.01) continue;
            float edge = smoothstep(-0.004, 0.03, hx) * smoothstep(1.004, 0.97, hx);
            // 這一列的曲線到不了這個高度就跳過：大視窗時省下大半的取樣。
            float by = horizon + rise * s, r = u.ring.x - k;
            if (p.y > by + 2 || p.y < by - amp * s - 2) { lastLine = 1e3; continue; }
            r += r < 0 ? u.ring.w : 0;
            float2 c = curveAt(data, u, r, hx, width * s, amp * s, by, p.y);
            float far = z / rows, fade = pow(1 - far, 1.15) * smoothstep(0.0, 0.9, z);
            // 光暈線：後面的線靠近前一條時讓開，交錯處看得出前後，陡坡與縮圖裡也不會糊成一片。
            float apart = smoothstep(0.35 * halo, 1.25 * halo, abs(c.x - lastLine));
            lastLine = c.x;
            float a = stroke(c.x, 0.42 + 0.20 * (1 - far), px) * edge * fade * seen * apart;
            // 縮圖裡只留貼著地板的部分：隆起的歷史線擠在幾個像素內只會變成髒污。
            a *= mix(1.0, smoothstep(0.55, 0.95, u.tone.x), saturate(c.y * 8));
            float3 color = mix(middle(palette3(u.color, hx), 0.52), u.deep.rgb * 0.5 + 0.25, far * 0.35);
            under(out, color, a * (0.42 + 0.52 * saturate(c.y * 1.6)));
            out.light += palette3(u.color, hx) * a * c.y * 0.20;
            if (p.y > by - c.y * amp * s && p.y < by) {
                under(out, mix(u.deep.rgb, color, 0.3), 0.07 * edge * fade * seen);
                seen *= mix(1.0, 0.42, edge * (1 - far * 0.5));
            }
        }
        // 透視地板：主要頻率往消失點收斂
        if (floorS > 0 && floorS < 1 && floorZ < rows) {
            float hx = 0.5 + (x - 0.5) / floorS, line = 0;
            for (int i = 0; i < 8; i++) {
                float m = u.marks[i / 4][i % 4];
                if (m >= 0) line = max(line, stroke((hx - m) * width * floorS, 0.40, px));
            }
            under(out, middle(palette3(u.color, hx), 0.50), line * 0.55 * pow(1 - floorZ / rows, 1.2) * grid);
        }
        out.cover = out.a;
        return out;
    }

    fragment float4 plot_fragment(FullscreenOut in [[stage_in]], constant Plot &u [[buffer(0)]], const device float *data [[buffer(1)]]) {
        Layers l = plot(in.uv * u.view.xy, in.position.xy, u, data);
        return dither(float4(l.rgb, l.a), in.position.xy);
    }
    fragment float4 plot_glow_fragment(FullscreenOut in [[stage_in]], constant Plot &u [[buffer(0)]], const device float *data [[buffer(1)]]) {
        Layers l = plot(in.uv * u.view.xy, in.position.xy, u, data);
        return float4(l.light * u.view.w, l.cover);
    }
    """ + HUDStage.shader)
}
