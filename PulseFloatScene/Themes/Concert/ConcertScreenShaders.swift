/// 會發光的面板：中央的 LED 牆（封面或圖形）、兩側的頻譜側屏與舞台前緣的燈條。
enum ConcertScreenShaders {
    static let source = """
    struct ScreenOut {
        float4 position [[position]];
        float2 uv;                 // 左上 (0,0) → 右下 (1,1)
        float2 origin [[flat]];    // 左上角的像素
        float2 size [[flat]];      // 像素尺寸
        int kind [[flat]];         // 0 牆、1 左、2 右、3 燈條
    };
    vertex ScreenOut concert_screen_vertex(uint id [[vertex_id]], uint i [[instance_id]], constant ConcertView &v [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]]) {
        float2 uv = float2(id & 1, id >> 1);
        float3 a, b;   // 左上、右下
        if (i == 0) { a = float3(-6.8, 7.62, 0); b = float3(6.8, 0.42, 0); }
        else if (i == 1) { a = float3(-11.9, 5.6, 1.2); b = float3(-7.9, 1.4, 0); }
        else if (i == 2) { a = float3(7.9, 5.6, 0); b = float3(11.9, 1.4, 1.2); }
        else { a = float3(-11, -0.03, 4); b = float3(11, -0.38, 4); }
        float3 s = stage_project(v, float3(mix(a.x, b.x, uv.x), mix(a.y, b.y, uv.y), mix(a.z, b.z, uv.x)));
        float3 lo = stage_project(v, a), hi = stage_project(v, b);
        ScreenOut out;
        // 牆對齊整數像素，LED 的格線才不會有摩爾紋。
        float k = v.frame.w;
        float2 offset = float2(0, v.frame.y);
        out.origin = round((lo.xy + offset) * k);
        out.size = max(1.0, round((hi.xy - lo.xy) * k));
        if (i == 0) s.xy = (out.origin + uv * out.size) / k - offset;
        out.position = stage_clip(v, audio, s.xy) * s.z;
        out.position.z = 0;
        out.uv = uv;
        out.kind = int(i);
        return out;
    }

    // 亮度讓位給色相：封面往配色靠一點，像真的被燈光師調過。
    inline float3 screen_grade(constant ConcertView &v, float3 c, float amount) {
        float l = luma(c);
        float3 ramp = l < 0.5 ? mix(v.tone[0].rgb * 0.12, v.tone[1].rgb * 0.8, l * 2) : mix(v.tone[1].rgb * 0.8, float3(1), l * 2 - 1);
        return mix(c, ramp, amount);
    }
    // 封面占滿牆的高度，兩側是它的倒影，越往外越模糊越暗。
    inline float3 screen_cover(texture2d<float> art, constant ConcertView &v, float2 w, float zoom) {
        float2 s = float2(w.x * 1.889, w.y) / zoom;
        float beyond = max(0.0, abs(w.x * 1.889) - 1);
        float2 uv = 1 - abs(fract((s + 1) * 0.25) * 2 - 1);
        float4 c = art.sample(mipClamp, uv, level(beyond > 0 ? min(4.5, 1.5 + beyond * 7) : max(0.0, log2(float(art.get_height()) / (72 * v.frame.w * zoom)))));
        return c.rgb * (beyond > 0 ? 0.5 * exp(-beyond * 1.1) + 0.1 : 1.0);
    }
    // 沒有封面時的動態圖形：由聲波捲成的圓、隨大鼓往外推的環、慢慢轉的光柵。
    inline float3 screen_graphics(constant ConcertView &v, constant GPUAudio &audio, device const float *signal, float2 w) {
        float2 s = float2(w.x * 1.889, w.y);
        float r = length(s), a = atan2(s.y, s.x);
        float turn = abs(a) / PI;
        float at = turn * 126.9;
        int k = int(at);
        float wave = mix(signal[64 + k], signal[65 + k], fract(at)) * v.mood.w;
        float level = signal[int(turn * 63)] * v.mood.w;
        float3 c = palette3(v.tone, saturate(0.5 + 0.5 * s.y)) * (0.10 + 0.05 * s.x * s.x);
        // 散場時光柵淡成均勻的底色：停下來的角度每次都不同，靜止的畫面不能看得出來。
        float rays = 0.5 + 0.5 * sin(a * 12 + v.cell.w) * v.mood.w;
        c += palette3(v.tone, turn) * smoothstep(0.3, 0.9, rays) * 0.2 * smoothstep(0.45, 1.6, r) * (0.4 + level);
        float disc = 0.52 + 0.13 * wave + 0.03 * level + 0.06 * v.cell.y;
        float fill = smoothstep(0.02, -0.02, r - disc);
        float slats = smoothstep(0.30, 0.42, abs(fract(s.y * 7 + 0.5) - 0.5) + 0.25 * saturate(0.4 - s.y));
        c = mix(c, mix(v.tone[2].rgb, v.tone[0].rgb, saturate(s.y + 0.5)) * (0.35 + 0.65 * slats), fill * 0.95);
        c += v.tone[3].rgb * 0.9 * exp(-pow((r - disc) * 26, 2.0));
        for (int i = 0; i < 6; i++) {
            float age = audio.kicks[i].x;
            if (audio.kicks[i].y < 0.3 || age > 1) continue;
            c += v.tone[i % 2 ? 0 : 2].rgb * audio.kicks[i].y * (1 - age) * exp(-pow((r - disc - 0.05 - age * 2.1) * 14, 2.0));
        }
        return c;
    }

    fragment float4 concert_screen_fragment(ScreenOut in [[stage_in]], constant ConcertView &v [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]],
                                            device const float *signal [[buffer(2)]], texture2d<float> art [[texture(0)]], texture2d<float> old [[texture(1)]]) {
        float show = v.mood.w, twinkle = audio.beat.w * v.mood.y;
        if (in.kind == 0) {
            float n = v.cell.x;
            float2 cell = floor((in.position.xy - in.origin) / n);
            float2 w = ((cell + 0.5) * n / in.size) * 2 - 1;
            // 大鼓的震動由中央往外掃過牆面。
            float r = length(w * float2(1.889, 1)), ring = 0;
            for (int i = 0; i < 6; i++) {
                float a = audio.kicks[i].x;
                if (audio.kicks[i].y > 0.25 && a < 0.7) ring += audio.kicks[i].y * (1 - a / 0.7) * exp(-pow((r - a * 3.4) * 5, 2.0));
            }
            ring *= min(1.3, v.mood.y);
            float2 bent = w * (1 - 0.05 * ring);
            float3 c = float3(0);
            if (v.wall.y < 1) c = v.wall.w > 0 ? screen_grade(v, screen_cover(old, v, bent, v.drop.w), 0.16) : screen_graphics(v, audio, signal, bent);
            if (v.wall.y > 0) {
                float3 next = v.wall.z > 0 ? screen_grade(v, screen_cover(art, v, bent, v.drop.w), 0.16) : screen_graphics(v, audio, signal, bent);
                // 換圖像螢幕切換：一格一格翻過去。
                float flip = v.wall.y >= 1 ? 1 : step(hash21(floor(cell * n / in.size.y * 14)) * 0.8 + 0.2 * r, v.wall.y * 1.25);
                c = mix(c, next, flip);
            }
            c *= 1 + 0.22 * ring;
            // 掃描的亮帶與聲波的線。
            float band = w.y - v.cell.z;
            c *= 1 + 0.10 * exp(-band * band * 30) * show;
            float at = (w.x * 0.5 + 0.5) * 126.99;
            int k = clamp(int(at), 0, 126);
            float y0 = signal[64 + k], y1 = signal[65 + k], grow = 0.26 * (1 - pow(abs(w.x), 3.0));
            float slope = (y1 - y0) * grow * 127 * in.size.y / in.size.x;
            float line = abs(w.y - 0.70 + mix(y0, y1, fract(at)) * grow) / sqrt(1 + slope * slope) * in.size.y * 0.5;
            float wide = max(0.7, 0.32 * v.frame.w);
            float bright = show * (1 - 0.9 * v.mood.z);
            c = mix(c, v.tone[3].rgb, (0.9 * smoothstep(wide + 0.8, wide - 0.4, line) + 0.28 * exp(-line / (wide * 3.5))) * bright);
            // 爆點：一圈光由中央推到牆邊。
            if (v.drop.y > 0) {
                float a = v.drop.x, d = r - 0.1 - a * 3.6;
                c += v.tone[2].rgb * v.drop.y * exp(-d * d * 22) * exp(-a * 2.2) * 1.2;
            }
            float hat = step(0.994, hash21(cell * 1.7 + floor(audio.clock.x * 24))) * twinkle * show;
            c += v.tone[3].rgb * hat * 0.55;
            if (n > 1.5) {
                float2 q = abs((in.position.xy - in.origin) / n - cell - 0.5) * 2;
                c *= mix(1.0, 1.16 - 0.75 * smoothstep(0.35, 1.05, length(q)), n < 2.5 ? 0.45 : 0.8);
            }
            float vignette = 1 - 0.18 * smoothstep(0.7, 1.3, length(w));
            return float4(stage_emit(saturate(c) * v.wall.x * vignette * 0.95), 0);
        }
        if (in.kind == 3) {
            // 前緣燈條：頻譜，加上大鼓由中央往兩端衝的光。
            float x = in.uv.x * 2 - 1, columns = 88, c0 = floor(in.uv.x * columns);
            float level = signal[int((c0 + 0.5) / columns * 63)] * show;
            float gap = smoothstep(0.02, 0.16, 0.5 - abs(fract(in.uv.x * columns) - 0.5) + fwidth(in.uv.x * columns) * 0.2);
            float run = 0;
            for (int i = 0; i < 6; i++) {
                float a = audio.kicks[i].x, front = 0.05 + a * 3.1;
                if (audio.kicks[i].y > 0) run += pow(audio.kicks[i].y, 1.4) * exp(-pow(max(0.0, abs(x) - front) * 26, 2.0)) * exp(-max(0.0, front - abs(x)) * 4.5) * saturate(1.5 - a * 2);
            }
            float up = smoothstep(0.02, 0.1, level + 0.12 - (1 - in.uv.y) * 0.9);
            float3 tone = palette3(v.tone, in.uv.x);
            float gate = 1 - smoothstep(0.35, 0.75, v.mood.z * (0.7 + 0.5 * abs(x)));
            float3 c = tone * (0.04 + (0.10 + 0.55 * level) * up) * gate + mix(tone, v.tone[3].rgb, 0.3) * run * v.mood.y * 0.75;
            return float4(stage_emit(saturate(c)) * gap * mix(0.25, 1.0, show), 0);
        }
        // 側屏：左邊低頻、右邊高頻，每邊 16 柱。
        float2 grid = float2(16, 20), g = in.uv * grid, id = floor(g), f = abs(fract(g) - 0.5);
        float2 aa = max(fwidth(g), 0.001);
        float2 inside = smoothstep(0.5, 0.5 - max(aa, 0.12), f + float2(0.09, 0.07));
        float at = ((in.kind == 2 ? 16 : 0) + id.x + 0.5) / 32;
        float value = signal[int(at * 63)] * show * (1 - 0.97 * smoothstep(0.05, 0.6, v.mood.z));
        float height = (grid.y - id.y - 0.5) / grid.y;
        float lit = smoothstep(-0.04, 0.02, value - height);
        float cap = exp(-pow((value - height) * 16, 2.0)) * step(0.04, value);
        float3 tone = palette3(v.tone, at * 0.75 + height * 0.25);
        float idle = 0.045 + 0.02 * hash21(id);
        float spark = step(0.965, hash21(id * 3.1 + floor(audio.clock.x * 20) + float(in.kind))) * twinkle * show;
        float3 c = tone * (idle + lit * (0.42 + 0.5 * height)) + mix(tone, v.tone[3].rgb, 0.6) * (cap * 0.8 + spark * 0.5);
        c *= 1 + 0.3 * v.cell.y;
        return float4(stage_emit(saturate(c)) * inside.x * inside.y, 0);
    }
    """
}
