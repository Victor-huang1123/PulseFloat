/// 浮世繪的 MSL（自動接在 `GPUShaders.common` 後面）：共用結構與海浪；天空、船、白沫與和紙在 `UkiyoSceneShaders`。
enum UkiyoShaders {
    static let source = GPUShader(sea + "\n" + UkiyoSceneShaders.scene)

    private static let sea = """
    // 與 Swift 的 UkiyoView 相同；長度單位是畫面高度的 1/155，y 向下。
    struct UkView {
        float4 frame;   // 寬、高、每單位像素數、畫質 0…2
        float4 sea;     // 海平面 y、手繪格數、有音樂 0…1、高頻包絡
        float4 mood;    // 退潮、跳動力度、天色加深、套印誤差
        float4 drop;    // 秒數、強度、種子、縮圖
        float4 ink[10]; // 紙、墨線、深、中、淺、赭、朱、白沫、天頂、天際
    };
    struct UkHorn { float4 p[8]; float4 look; float4 size; };
    struct UkFinger { float4 root; float4 form; };

    constant float UK_SHEET = 2.4, UK_PICTURE = 6.6;

    inline float4 uk_place(float2 p, constant UkView &v) { return float4(p.x / v.frame.x * 2 - 1, 1 - p.y / v.frame.y * 2, 0, 1); }
    // 畫框內 1、框外 0；邊緣像手刻的版一樣微微不直。
    inline float uk_picture(float2 p, constant UkView &v) {
        float wobble = (vnoise(p * 0.09) - 0.5) * 0.5;
        return saturate(0.5 - sdBox(p - v.frame.xy * 0.5, v.frame.xy * 0.5 - UK_PICTURE + wobble, 1.2) * v.frame.z);
    }
    // 不管縮放多少，墨線至少要有將近一個像素。
    inline float uk_line(float w, constant UkView &v) { return max(w, 0.85 / v.frame.z); }

    // 控制點的 Catmull–Rom 曲線；side 1 是浪背、−1 是浪腹。
    inline float2 uk_point(device const UkHorn &h, int i, bool back) { float4 q = h.p[clamp(i, 0, 7)]; return back ? q.xy : q.zw; }
    inline float2 uk_curve(device const UkHorn &h, float s, float side, thread float2 &tangent) {
        bool back = side > 0;
        float x = saturate(s) * 7; int i = min(int(x), 6); float f = x - i;
        float2 a = uk_point(h, i, back), b = uk_point(h, i + 1, back);
        float2 m0 = (b - (i > 0 ? uk_point(h, i - 1, back) : a)) * 0.5, m1 = ((i < 6 ? uk_point(h, i + 2, back) : b) - a) * 0.5;
        float f2 = f * f, f3 = f2 * f;
        tangent = (6 * f2 - 6 * f) * (a - b) + (3 * f2 - 4 * f + 1) * m0 + (3 * f2 - 2 * f) * m1;
        return (2 * f3 - 3 * f2 + 1) * a + (f3 - 2 * f2 + f) * m0 + (3 * f2 - 2 * f3) * b + (f3 - f2) * m1;
    }

    struct UkSeaOut {
        float4 position [[position]];
        float2 p;                      // 畫面座標（單位）
        float2 st;                     // 浪身：由底到尖（負值是浪底以下幾個單位）、由腹到背；墨線與爪：走到哪裡、哪一側
        float4 look [[flat]];
        float2 size [[flat]];          // 是否能蓋出畫框、浪高
        int part [[flat]];
    };

    vertex UkSeaOut ukiyo_horn_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant UkView &v [[buffer(0)]],
                                      device const float4 *mesh [[buffer(1)]], device const UkHorn *horns [[buffer(2)]], device const UkFinger *fingers [[buffer(3)]]) {
        float4 m = mesh[vid];
        device const UkHorn &h = horns[iid];
        UkSeaOut out;
        out.part = int(m.x + 0.5);
        out.look = h.look;
        out.size = float2(h.size.z, h.p[0].y - h.p[6].y);
        out.st = m.yz;
        float2 p, tangent;
        if (out.part == 0) {
            float2 other;
            p = mix(uk_curve(h, max(m.y, 0.0), -1, tangent), uk_curve(h, max(m.y, 0.0), 1, other), m.z);
            if (m.y < 0) { p.y += h.size.w; out.st.x = -h.size.w; }
            // 色版比墨線偏一點點。
            p += float2(0.8, -0.55) * v.mood.w;
        } else if (out.part == 1) {
            p = uk_curve(h, m.y, m.z, tangent);
            float2 n = normalize(float2(-tangent.y, tangent.x) + float2(0, 1e-5));
            // 有沒有音樂只決定混合的份量，不能乘進格數：收尾時每一幀都會換一張線稿。
            float2 at = float2(m.y * 9 + h.look.w * 40, m.z * 3);
            float press = 0.55 + 0.75 * mix(vnoise(at), vnoise(at + float2(0, floor(v.sea.y / 2) * 3.1)), v.sea.z);
            p += n * m.w * 0.5 * uk_line(h.size.y, v) * press * smoothstep(0.0, 0.22, m.y);
            out.st = float2(m.y, m.w);
        } else {
            // 浪爪：由切線往外張開一個角度，再往前勾。open 越大越長、勾得越開。
            device const UkFinger &f = fingers[int(m.y)];
            float side = f.root.y, open = saturate(h.look.z * 1.5 - f.form.z * 0.8), q = m.z, scale = h.size.x;
            float2 base = uk_curve(h, f.root.x, side, tangent);
            float2 e1 = normalize(tangent + float2(1e-5, 0)), e2 = float2(e1.y, -e1.x) * side;
            float grow = scale * smoothstep(0.0, 0.7, open), length = f.root.w * grow * (0.55 + 0.45 * open);
            float a0 = f.root.z + (1 - open) * 0.5, hook = f.form.y * (1.25 - 0.25 * open);
            a0 += 0.06 * sin(v.sea.y * 2.1 + f.form.w * 40) * v.sea.z;
            float2 c0 = -e2 * f.form.x * grow * 0.35;
            float2 c1 = c0 + (cos(a0) * e1 + sin(a0) * e2) * length * 0.5;
            float a1 = a0 + hook * 0.45, a2 = a0 + hook;
            float2 c2 = c1 + (cos(a1) * e1 + sin(a1) * e2) * length * 0.42;
            float2 c3 = c2 + (cos(a2) * e1 + sin(a2) * e2) * length * 0.42;
            float r = 1 - q;
            float2 along = 3 * (r * r * (c1 - c0) + 2 * r * q * (c2 - c1) + q * q * (c3 - c2));
            float2 centre = base + r * r * r * c0 + 3 * r * r * q * c1 + 3 * r * q * q * c2 + q * q * q * c3;
            float2 dir = normalize(along + e1 * 1e-4), n = float2(-dir.y, dir.x);
            float wide = 0.5 * f.form.x * grow * (0.80 * pow(r, 0.62) + 0.30 * sin(q * PI) * r + 0.10 * r);
            float line = uk_line(h.size.y * 0.72, v) * smoothstep(0.04, 0.4, open);
            if (out.part == 2) { wide += line * (0.85 + 0.4 * f.form.w); centre += dir * line * 1.6 * smoothstep(0.75, 1.0, q); }
            if (out.part == 4) {
                // 爪的內側一道淡色的陰影線，兩端收尖。
                centre += n * side * wide * 0.36;
                wide = min(wide * 0.42, scale * 0.055) * sin(saturate(q * 1.25) * PI);
            }
            p = centre + n * m.w * wide;
            out.st = float2(q, m.w);
        }
        out.p = p;
        out.position = uk_place(p, v);
        return out;
    }

    // 兩端收尖的條紋：x 橫過浪身（一格一條），s 沿著浪身。回傳覆蓋率。
    inline float uk_streak(float x, float s, float seed, float wide, float reach) {
        float cell = floor(x), h = hash11(cell * 7.13 + seed * 91.7), g = hash11(cell * 3.71 + seed * 57.3);
        float from = h * 0.42 + 0.015, to = from + reach * (0.55 + 0.6 * g);
        float taper = saturate((s - from) * 4.5) * saturate((to - s) * 3.2);
        float w = wide * (0.55 + 0.75 * g) * pow(taper, 0.7), aa = max(fwidth(x), 1e-4);
        float d = abs(fract(x) - 0.5 - (h - 0.5) * 0.3) - w;
        return saturate(0.5 - d / aa) * (1 - smoothstep(0.45, 0.9, aa)) * step(0.001, w);
    }

    fragment float4 ukiyo_horn_fragment(UkSeaOut in [[stage_in]], constant UkView &v [[buffer(0)]]) {
        float inside = in.size.x > 0.5 ? 1 : uk_picture(in.p, v);
        float3 key = v.ink[1].rgb, foamInk = v.ink[7].rgb;
        if (in.part == 1 || in.part == 2) return float4(key, 1) * inside;
        if (in.part == 3) return float4(foamInk, 1) * inside;
        if (in.part == 4) return float4(mix(v.ink[3].rgb, v.ink[4].rgb, 0.45), 1) * inside;

        float row = in.look.x, s = in.st.x, t = in.st.y, seed = in.look.w, foam = in.look.y;
        bool great = row > 3.5;
        float quality = v.frame.w;
        // 每一列一塊底色：越遠越淡。
        float3 deep = v.ink[2].rgb, mid = v.ink[3].rgb, pale = v.ink[4].rgb;
        float3 c = row < 0.5 ? mix(mid, pale, 0.62) : row < 1.5 ? mix(mid, pale, 0.18) : row < 2.5 ? mid : row < 3.5 ? mix(deep, mid, 0.25) : mix(deep, mid, 0.62);
        float body = max(s, 0.0);
        if (s < 0) {
            // 浪底以下：平塗的水，疊上順著海面起伏的長線。
            float level = -s / 4.6 + 0.30 * sin(in.p.x * 0.055 + row * 2.1) + 0.12 * sin(in.p.x * 0.13 + row) + 0.35, line = floor(level);
            float u = (in.p.x + hash11(line + row * 9) * 80) / (34 + 16 * hash11(line * 3 + row)), piece = floor(u), g = hash11(piece * 3.3 + line * 17 + row);
            float w = 0.15 * sin(saturate((fract(u) - 0.05 - 0.25 * g) / 0.7) * PI);
            c = mix(c, deep, smoothstep(0.0, 26.0, -s) * 0.55);
            c = mix(c, g > 0.62 ? foamInk : g > 0.34 ? pale : deep, saturate(0.5 + (w - abs(fract(level) - 0.5)) / max(fwidth(level), 1e-4)) * step(0.015, w));
            return float4(c, 1) * inside;
        }
        float bend = t + 0.045 * sin(body * 7 + seed * 30) + 0.008 * mix(sin(body * 31), sin(body * 31 + v.sea.y * 1.85), v.sea.z);
        float n = great ? 11 : row < 0.5 ? 3 : row < 1.5 ? 4 : 5.5;
        if (row > 0.5) {
            // 深色的寬條、淺色的細條交錯，順著浪身往浪尖收攏。
            float x = bend * n + seed * 13;
            float tall = great ? 1 : smoothstep(5.0, 26.0, in.size.y);
            c = mix(c, deep, uk_streak(x, body, seed, 0.30, 1.25));
            c = mix(c, pale, uk_streak(x + 0.52, body, seed + 0.3, 0.06 + 0.07 * tall, 0.95));
            c = mix(c, foamInk, uk_streak(x + 0.30, body, seed + 0.7, great ? 0.075 : 0.05, 0.8) * tall);
            if (quality > 0.5) c = mix(c, key, uk_streak(x * 2.0 + 0.2, body, seed + 0.5, 0.045, 0.8) * 0.85 * tall);
            // 高畫質：再刻一層髮絲般的細線。
            if (quality > 1.5) {
                c = mix(c, deep, uk_streak(x * 3.0 + 0.4, body, seed + 0.9, 0.10, 0.45) * 0.8 * tall);
                c = mix(c, pale, uk_streak(x * 3.7 + 0.1, body, seed + 0.2, 0.055, 0.35) * 0.7 * tall);
            }
        } else {
            c = mix(c, mid, uk_streak(bend * n + seed * 5, body, seed, 0.14, 1.1));
        }
        // 高頻打擊：浪面上閃過幾道細白線。
        c = mix(c, foamInk, uk_streak(bend * n * 1.7 + floor(v.sea.y) * 0.31, body, seed + 0.11 * floor(v.sea.y), 0.10, 0.5) * step(0.02, v.sea.w) * saturate(v.sea.w * 1.6));

        // 浪尖的白沫往下淌，邊緣是一格一格的圓齒，外面勾一道墨線。
        if (row > 0.5) {
            float teeth = great ? 12 : 6, x = t * teeth + seed * 7, cell = floor(x), k = abs(fract(x) - 0.5) * 2;
            float drip = 0.05 + 0.13 * hash11(cell + seed * 33);
            float edge = 1.02 - foam * ((great ? 0.10 : 0.16) + (great ? 0.30 : 0.24) * smoothstep(0.62, 1.0, t) + (great ? 0.10 : 0.12) * smoothstep(0.30, 0.0, t));
            float f = s - (edge - drip * foam * (1 - k * k)), aa = max(length(float2(dfdx(f), dfdy(f))), 1e-4);
            float w = uk_line(0.62, v) * v.frame.z;
            c = mix(c, key, saturate(0.5 + w - abs(f / aa + w)));
            c = mix(c, foamInk, saturate(0.5 + f / aa));
            // 白沫裡再一道淡色的同形線。
            if (quality > 0.5) c = mix(c, mix(mid, pale, 0.6), saturate(0.5 + 0.45 * w - abs((f - 0.045) / aa)) * smoothstep(0.25, 0.75, k));
        }
        return float4(c, 1) * inside;
    }
    """
}
