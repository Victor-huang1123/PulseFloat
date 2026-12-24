/// 只畫一次的底圖：四層山稜與岸草的高度、遠岸的小村與單線鐵路。
enum LanternBakeShaders {
    static let source = """
    constant float LANTERN_SPAN = 5.0;       // 底圖橫跨幾個畫面高
    constant float LANTERN_TOWN = 0.15625;   // 小村底圖的高
    // 底圖的 u；比底圖還寬的畫面接著鏡射，不會拉成橫條。
    inline float lantern_across(float x) { return 1.0 - abs(1.0 - fmod(abs(x / LANTERN_SPAN + 0.5), 2.0)); }

    // 第 0 列：四層山稜（由遠到近，離岸邊的高度）；第 1 列：近岸的草。
    fragment float4 lantern_heights(FullscreenOut in [[stage_in]], constant float &vanish [[buffer(0)]]) {
        float x = (in.uv.x - 0.5) * LANTERN_SPAN, d = x - vanish;
        if (in.uv.y > 0.5) {
            float tuft = vnoise(float2(x * 9.0, 3.0)), blade = abs(fract(x * 62.0 + vnoise(float2(x * 30.0, 9.0)) * 2.0) - 0.5) * 2.0;
            float low = 0.012 + 0.010 * vnoise(float2(x * 2.3, 1.0));
            return float4(low + 0.020 * tuft * tuft * (0.35 + 0.65 * blade * hash11(floor(x * 62.0) + 5.0)), 0, 0, 1);
        }
        float4 h;
        for (int i = 0; i < 4; i++) {
            float k = float(i), scale = 1.5 + 0.55 * k;
            float valley = 1.0 - exp(-abs(d) * (1.35 + 0.35 * k));      // 山谷朝遠處敞開
            float n = fbm(float2(x * scale + 13.7 * k, 2.0 + 5.0 * k), 6);
            float lean = 0.5 + 0.5 * tanh(d * (i % 2 == 0 ? 2.5 : -2.5)); // 左右兩側的山交錯伸進來
            float peak = float4(0.27, 0.33, 0.38, 0.30)[i], base = float4(0.115, 0.060, 0.020, 0.005)[i];
            h[i] = base + peak * valley * (0.45 + 0.55 * lean) * (0.35 + 1.15 * n);
        }
        // 最近的兩層看得到一棵一棵的樹梢。
        float tree = abs(fract(x * 44.0) - 0.5) * 2.0, wood = abs(fract(x * 71.0 + 0.3) - 0.5) * 2.0;
        h.w += 0.013 * (1.0 - tree) * hash11(floor(x * 44.0)) + 0.006 * vnoise(float2(x * 90.0, 4.0));
        h.z += 0.007 * (1.0 - wood) * hash11(floor(x * 71.0 + 0.3) + 9.0);
        return h;
    }

    inline float lantern_box(float2 p, float2 a, float2 b, float s) {
        float2 e = smoothstep(a - s, a + s, p) * smoothstep(b + s, b - s, p);
        return e.x * e.y;
    }
    // r 建物的輪廓、g 窗光、b 每扇窗的亂數（熄燈的先後）、a 屋頂與鐵軌的受光邊。
    fragment float4 lantern_town(FullscreenOut in [[stage_in]], constant float &vanish [[buffer(0)]]) {
        float2 p = float2((in.uv.x - 0.5) * LANTERN_SPAN, (1.0 - in.uv.y) * LANTERN_TOWN);
        const float s = 0.0009, plot = 0.062;
        float body = 0, light = 0, seed = 0, rim = 0;
        // 路基、鐵軌與電線桿。
        float bed = 0.017 + 0.0012 * vnoise(float2(p.x * 50.0, 1.0));
        body = smoothstep(s, -s, p.y - bed);
        rim = smoothstep(s, 0.0, abs(p.y - bed)) * 0.7;
        float pole = p.x / 0.155, at = (fract(pole) - 0.5) * 0.155;
        body = max(body, lantern_box(float2(at, p.y), float2(-0.0011, 0.0), float2(0.0011, 0.074), s));
        body = max(body, lantern_box(float2(at, p.y), float2(-0.007, 0.066), float2(0.007, 0.0675), s));
        float swing = abs(fract(pole + 0.5) - 0.5) * 2.0, sag = 0.057 + 0.009 * swing * swing;
        body = max(body, 0.45 * smoothstep(0.0011, 0.0002, abs(p.y - sag)));
        for (int k = -1; k <= 1; k++) {
            float id = floor(p.x / plot) + float(k), away = abs(id * plot - vanish);
            float3 r = hash31(id + 57.0), q = hash31(id * 3.0 + 11.0);
            if (r.x > 0.30 + 0.62 * smoothstep(0.40, 0.62, vnoise(float2(id * 0.21, 8.0))) - 0.2 * smoothstep(0.7, 1.3, away)) continue;
            float cx = (id + 0.5 + (r.y - 0.5) * 0.4) * plot, half_ = 0.019 + 0.014 * r.z, tall = 0.030 + 0.030 * q.x;
            float2 l = p - float2(cx, bed);
            float eave = tall, roof = eave + (q.y > 0.35 ? (half_ + 0.004 - abs(l.x)) * 0.62 : 0.006);
            float wall = lantern_box(l, float2(-half_, -0.01), float2(half_, eave), s);
            float cover = smoothstep(s, -s, l.y - roof) * smoothstep(s, -s, abs(l.x) - half_ - 0.004) * smoothstep(-s, s, l.y - eave);
            float house = max(wall, cover);
            float edge = cover * smoothstep(0.0032, 0.0, roof - l.y);
            // 窗：每層兩到四扇。
            float columns = floor(2.0 + 2.99 * q.z), rows = tall > 0.043 ? 2.0 : 1.0;
            float2 g = float2((l.x / half_ * 0.5 + 0.5) * columns, l.y / eave * rows), c = fract(g) - 0.5, w = floor(g);
            float2 cell = float2(half_ * 2.0 / columns, eave / rows);
            float pane = smoothstep(s, -s, sdBox(c * cell, min(cell * 0.30, float2(0.0052, 0.0075)), 0.0004)) * wall;
            pane *= 1.0 - 0.6 * smoothstep(0.0008, 0.0002, abs(c.x * cell.x));
            float pick = hash21(float2(w.x + id * 7.0, w.y + 3.0));
            if (house > 0.5) { light = pane * step(0.42, pick) * (0.25 + 0.85 * fract(pick * 7.3)); seed = fract(pick * 13.7 + r.y); rim = edge; }
            body = max(body, house);
        }
        // 月台的一盞燈。
        float2 lamp = p - float2(vanish - 0.21, bed);
        body = max(body, lantern_box(lamp, float2(-0.0009, 0), float2(0.0009, 0.040), s));
        float bulb = smoothstep(0.0045, 0.0015, length(lamp - float2(0, 0.041)));
        if (bulb > 0.0) { light = max(light, bulb * 1.3); seed = 0.98; body = max(body, bulb); }
        return float4(body, light, seed, rim);
    }
    """
}
