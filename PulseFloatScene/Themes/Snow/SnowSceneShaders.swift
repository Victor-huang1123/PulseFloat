/// 雪夜烘焙用的 MSL：冷杉的枝條、雪坡、天空與小木屋。接在 `SnowShaders.shared` 後面。
extension SnowShaders {
    static let bake = """
    // MARK: 冷杉：每根枝條一個四邊形，先畫背面、再由下往上畫正面，自然互相遮蔽
    struct BranchOut {
        float4 position [[position]];
        float2 uv;                  // x 0 樹幹…1 枝梢、y −1…1（正的在上側）
        float4 look [[flat]];       // 種子、正面 1／背面 0、枝條朝側面的程度、細節密度
        float4 more [[flat]];       // 法線 x、樹上的高度 0…1、樹幹 1、抗鋸齒寬度
    };

    // tile：NDC 的左、下、寬、高；tree：輪數、每輪枝數、半寬（以高為 1）、種子
    vertex BranchOut snow_branch_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                        constant float4 &tile [[buffer(0)]], constant float4 &tree [[buffer(1)]]) {
        int rows = int(tree.x), around = int(tree.y), all = rows * around;
        bool front = int(iid) > all;
        int k = front ? int(iid) - all - 1 : int(iid);
        float2 corner = float2(vid & 1, vid >> 1);
        BranchOut out;
        out.position = float4(0, 0, -2, 1);
        float2 p;
        if (int(iid) == all) {
            p = float2((corner.x - 0.5) * 0.045 * (1.15 - corner.y), corner.y * 0.9);
            out.uv = corner * 2 - 1; out.look = float4(tree.w, 0, 0, 0); out.more = float4(0.5, 0, 1, 0.1);
        } else {
            int row = k / around, spoke = k - row * around;
            float3 h = hash31(float(k) * 1.37 + tree.w * 91.0);
            float t = (row + 0.7 * h.x) / rows;
            float angle = TAU * (spoke + 0.7 * h.y + 0.5 * (row % 2)) / around + tree.w * 9;
            float2 dir = float2(cos(angle), sin(angle));
            if ((dir.y > 0) != front) return out;
            // 分層：每一層下緣的枝條最長，輪廓才有階梯。
            float tier = fract(t * 7.0 + tree.w), top = 1 - t;
            float radius = tree.z * (0.05 + 0.95 * pow(top, 0.92)) * mix(1.06, 0.74, tier) * (0.86 + 0.26 * h.z);
            float2 a = float2(0, 0.085 + 0.88 * t);
            float2 b = a + float2(dir.x * radius, -radius * (0.30 + 0.16 * h.x + 0.24 * dir.y));
            float2 axis = b - a;
            float size = max(length(axis), radius * 0.5);
            axis = normalize(axis);
            float2 up = float2(-axis.y, axis.x) * (axis.x >= 0 ? 1.0 : -1.0);
            float wide = radius * mix(0.52, 0.34, abs(dir.x)) + 0.006;
            p = a + axis * size * corner.x + up * wide * (corner.y * 2 - 1);
            out.uv = float2(corner.x, corner.y * 2 - 1);
            out.look = float4(h.z * 37 + spoke, front, abs(axis.x), max(4.0, size * 62.0));
            out.more = float4(dir.x * 0.5 + 0.5, t, 0, 0.0035 / wide);
        }
        out.position = float4(tile.xy + float2(p.x / (tree.z * 1.25) * 0.5 + 0.5, p.y) * tile.zw, 0, 1);
        return out;
    }

    // 輸出：r 明暗、g 積雪、b 法線 x、a 覆蓋率（premultiplied）
    fragment float4 snow_branch_fragment(BranchOut in [[stage_in]]) {
        float u = in.uv.x;
        if (in.more.z > 0.5) {
            float round = sqrt(max(0.0, 1 - u * u));
            return float4(0.22 + 0.3 * round, 0, 0.5, 1) * smoothstep(1.0, 0.8, abs(u));
        }
        float seed = in.look.x, v = in.uv.y - 0.34 * sin(PI * min(1.0, u * 1.08));
        float body = smoothstep(-0.04, 0.22, u) * pow(saturate(1 - u), 0.6);
        float lump = vnoise(float2(u * 6.0 + seed, seed * 1.7));
        // 小枝斜斜指向枝梢，邊緣再加一層細針葉。
        float along = u * in.look.w - abs(v) * in.look.w * 0.24;
        float twig = abs(fract(along * 0.34 + seed) - 0.5) * 2;
        float needle = abs(fract(along * 1.35 + seed * 3 + v) - 0.5) * 2;
        float edge = body * (v < 0 ? 0.60 : 0.42) * (0.42 + 0.44 * twig + 0.24 * needle);
        float aa = in.more.w + fwidth(v);
        float green = smoothstep(aa, -aa, abs(v) - edge);
        // 積雪：在上側，輪廓比針葉圓潤，厚薄不一。
        float upness = mix((0.42 - u) * 1.5, v / max(0.08, body * 0.42), in.look.z);
        float cover = smoothstep(0.20, 0.42, lump + 0.16 * upness) * smoothstep(0.05, 0.2, u) * smoothstep(1.0, 0.86, u);
        float pile = body * (0.30 + 0.26 * lump);
        float snow = cover * smoothstep(-0.55, 0.05, upness) * smoothstep(aa, -aa, abs(v - 0.03) - pile);
        float a = max(green, snow);
        float shade = mix(0.24, 0.92, smoothstep(0.0, 0.95, u)) * (0.62 + 0.38 * needle) * (0.72 + 0.28 * twig);
        shade *= mix(0.42, 1.0, in.look.y);
        float white = (0.66 + 0.34 * saturate(upness)) * mix(0.55, 1.0, in.look.y) * mix(0.72, 1.0, u);
        return float4(mix(shade, white, snow), snow, in.more.x, 1) * a;
    }

    // MARK: 場景（兩張目標：顏色；材質 r 受光、g 深度、b 自發光的窗）
    struct SceneOut { float4 color [[color(0)]]; float4 matter [[color(1)]]; };
    inline SceneOut scene_out(float3 color, float light, float depth, float window, float a) {
        SceneOut out;
        out.color = float4(color, 1) * a;
        out.matter = float4(light, depth, window, 1) * a;
        return out;
    }

    inline float3 moon_snow(float light) { return mix(float3(0.070, 0.120, 0.290), float3(0.56, 0.70, 0.96), light); }

    // 雪坡：一條稜線以下全部是雪；細緻的風紋與起伏用高度場的左右斜率打光（月光從右上來）。
    inline float drift_height(float2 p, float seed) {
        float2 q = p + float2(0, 5.0 * sin(p.x * 0.031 + seed));
        return 1.5 * vnoise(q * float2(0.020, 0.075) + seed) + 0.34 * vnoise(q * float2(0.055, 0.19) + seed * 2) + 0.055 * vnoise(q * float2(0.17, 0.85) + seed);
    }

    inline SceneOut ground(float2 p, constant SnowView &V, int layer, float px) {
        float q = p.x / V.frame.x;
        float below = p.y - snow_line(layer, q) - 1.2 * (vnoise(float2(p.x * 0.09, layer * 9.0)) - 0.5);
        float a = smoothstep(-px, px, below);
        if (a <= 0) return scene_out(0, 0, 0, 0, 0);
        float seed = layer * 13.7;
        float slope = (drift_height(p + float2(1.6, -0.5), seed) - drift_height(p - float2(1.6, -0.5), seed));
        float crest = exp(-below / (3.0 + 2.0 * layer));
        float light = 0.36 + 1.7 * slope + 0.26 * crest - 0.004 * below;
        // 樹冠與屋子底下的陰影。
        float2 h = (p - float2(V.hero.x - 4, V.hero.y + 1)) / float2(V.hero.w * 1.15, 8);
        float2 c = (p - V.cabin.xy - float2(2, 1)) / float2(38, 5);
        light -= 0.20 * exp(-dot(h, h)) + 0.20 * exp(-dot(c, c));
        light = saturate(light) * (0.52 + 0.12 * layer);
        float3 color = mix(moon_snow(light), V.sky.rgb, 0.42 - 0.14 * layer);
        float depth = 0.30 + 0.18 * layer;
        // 最前面的雪在底部以柔和不規則的邊緣結束。
        float rim = 150.0 - 4.0 * vnoise(float2(p.x * 0.045, 3.1)) - 2.0 * vnoise(float2(p.x * 0.16, 8.0));
        a *= 1 - smoothstep(-5.0, 2.5, p.y - rim);
        return scene_out(color, 0.75 + 0.25 * light, depth, 0, a);
    }

    inline SceneOut sky(float2 p, constant SnowView &V) {
        float t = saturate(p.y / 104);
        float3 c = mix(float3(0.022, 0.041, 0.118), V.sky.rgb, pow(t, 1.5));
        // 月亮：遠山後面一輪帶暈的淡月。
        float2 m = p - float2(V.frame.x * 0.835, 50);
        float r = length(m);
        c += float3(0.30, 0.42, 0.66) * (0.42 * exp(-r / 15) + 0.24 * exp(-r / 52));
        float disc = smoothstep(7.4, 6.8, r) * (0.97 - 0.42 * smoothstep(0.35, 0.65, fbm(p * 0.21 + 4, 3)));
        c = mix(c, float3(0.86, 0.91, 1.0) * 0.86, disc * 0.85);
        // 星星：格子裡最多一顆，越高越多。
        float2 cell = floor(p / 9.0), at = hash22(cell + 7.0);
        float s = hash21(cell + 31.0), d = length(p - (cell + 0.15 + 0.7 * at) * 9.0);
        float bright = smoothstep(0.60, 1.0, s) * smoothstep(80.0, 26.0, p.y) * (1 - disc);
        c += float3(0.80, 0.88, 1.0) * bright * (0.75 * smoothstep(0.62, 0.12, d) + 0.10 * exp(-d * 1.1));
        // 兩道遠山，頂上有雪光。
        float x = p.x / V.frame.x;
        for (int i = 0; i < 2; i++) {
            float ridge = 92 + 3 * i - (34 - 8 * i) * (1 - 1.7 * abs(fbm(float2(x * (3.0 + 1.6 * i) + i * 5.3 + 1.2, 1.7 + i), 5) - 0.47));
            float below = p.y - ridge;
            float tint = exp(-max(0.0, below) / 9) * smoothstep(0.30, 0.75, vnoise(float2(p.x * 0.26 - below * 0.30, below * 0.16 + i * 4)));
            float3 rock = mix(V.sky.rgb * (0.78 - 0.12 * i), float3(0.46, 0.60, 0.88), 0.55 * tint);
            c = mix(c, rock, smoothstep(-0.4, 0.6, below) * 0.85);
        }
        // 天空只到雪坡後面，底部讓給雪地自己的邊緣。
        return scene_out(c, 0.08, 0, 0, 1 - smoothstep(122.0, 134.0, p.y));
    }

    // MARK: 小木屋（四分之三側面：左邊山牆、右邊長牆，屋頂壓著厚雪）
    inline float facet(float2 p, float2 a, float2 b, float2 c, float2 d) {   // 順時針（y 向下）的凸四邊形，內部為負
        float2 pts[4] = { a, b, c, d };
        float m = -1e5;
        for (int i = 0; i < 4; i++) {
            float2 e = normalize(pts[(i + 1) & 3] - pts[i]);
            m = max(m, dot(p - pts[i], float2(e.y, -e.x)));
        }
        return m;
    }

    inline SceneOut cabin(float2 world, constant SnowView &V, float px) {
        float2 p = (world - V.cabin.xy) / V.cabin.z;
        float e = px / V.cabin.z;
        float3 color = 0; float a = 0, light = 0.5, window = 0;
        #define PAINT(d, col, li) { float k = smoothstep(e, -e, (d)); color = mix(color, col, k); light = mix(light, li, k); window *= 1 - k; a = max(a, k); }
        float log = abs(fract(p.y / 2.4) - 0.5) * 2, grain = vnoise(float2(p.x * 0.8, floor(p.y / 2.4) * 7));
        float3 wood = float3(0.100, 0.075, 0.085) * (0.55 + 0.75 * log) * (0.75 + 0.5 * grain);
        // 煙囪
        PAINT(facet(p, float2(9.4, -36), float2(14.6, -36), float2(14.6, -22), float2(9.4, -22)), float3(0.115, 0.095, 0.125) * (0.7 + 0.5 * step(0.35, fract(p.y / 1.7))), 0.35);
        PAINT(sdBox(p - float2(12, -36.6), float2(3.3, 1.3), 1.2), moon_snow(0.72), 1.0);
        // 牆
        PAINT(facet(p, float2(-5, -15), float2(25, -14), float2(25, 0.5), float2(-5, 2.5)), wood * 1.15, 0.45);
        float gable = max(facet(p, float2(-25, -40), float2(-5, -40), float2(-5, 2.5), float2(-25, 0.5)), max(-(p.x + 15) * 0.80 - (p.y + 28.5) * 0.60, (p.x + 15) * 0.80 - (p.y + 28.5) * 0.60));
        PAINT(gable, wood * 0.82, 0.45);
        PAINT(sdBox(p - float2(-4.9, -6), float2(0.7, 8.6), 0.3), wood * 1.7, 0.5);
        // 屋頂的雪：前後兩片加上圓厚的雪簷。
        float bump = 0.55 * vnoise(float2(p.x * 0.33, 2.0));
        float slab = facet(p, float2(-15.6, -30.5 - bump), float2(17.5, -30 - bump), float2(29, -12.4), float2(-2.4, -12.2)) - 0.9;
        float3 white = moon_snow(saturate(0.62 + 0.012 * (p.x - 4) + 0.16 * (fbm(p * 0.13 + 3, 3) - 0.45) - 0.016 * (p.y + 20)));
        float under = facet(p, float2(-14, -28), float2(18, -28), float2(28.4, -10.2), float2(-1.8, -9.8));
        PAINT(under, float3(0.045, 0.045, 0.085), 0.3);
        PAINT(slab, white, 0.95);
        float eave = abs(dot(p - float2(-15, -30.2), float2(-0.80, -0.60))) - 1.5;       // 左側斜簷的厚度
        eave = max(max(eave, p.y + 12.0 - 1.2 * vnoise(float2(p.x, 5))), max(p.x + 14.6, -31.5 - p.y));
        PAINT(eave, moon_snow(0.46), 0.95);
        // 冰柱
        float tip = 1.6 + 3.2 * hash11(floor((p.x + 40) / 1.9)), cx = abs(fract((p.x + 40) / 1.9) - 0.5) * 1.9, dy = p.y + 11.4;
        float ice = max(cx - 0.42 * (1 - dy / tip), max(-dy, max(dy - tip, max(-(p.x + 1.0), p.x - 27))));
        PAINT(ice, float3(0.42, 0.56, 0.84), 0.9);
        // 門與窗：窗框、十字窗櫺，玻璃自發光。
        PAINT(facet(p, float2(-18.6, -10), float2(-11.8, -10), float2(-11.8, 1.6), float2(-18.6, 1.0)), float3(0.16, 0.075, 0.060), 0.5);
        float wreath = abs(length(p - float2(-15.2, -6.6)) - 1.7) - 0.62;
        PAINT(wreath, float3(0.060, 0.17, 0.115), 0.6);
        float3 at[3] = { float3(3.6, -6.4, 1), float3(16.0, -6.6, 1), float3(-15.0, -16.8, 0.72) };
        for (int i = 0; i < 3; i++) {
            float2 w = p - at[i].xy; float s = at[i].z;
            PAINT(sdBox(w, float2(4.5, 4.2) * s, 0.3), float3(0.17, 0.115, 0.10), 0.5);
            float2 g = abs(w);
            float glass = max(sdBox(w, float2(3.7, 3.4) * s, 0.2), 0.34 - min(g.x, abs(w.y + 0.5 * s)));
            float k = smoothstep(e, -e, glass);
            window = mix(window, 0.62 + 0.38 * exp(-dot(w - float2(0, 1.0), w - float2(0, 1.0)) / 9), k);
            PAINT(sdBox(w - float2(0, 4.3 * s), float2(4.9 * s, 0.75), 0.7), moon_snow(0.55), 1.0);
        }
        #undef PAINT
        // 牆腳被雪埋住一點。
        float buried = p.y + 0.4 - 1.6 * vnoise(float2(p.x * 0.24, 9));
        a *= 1 - smoothstep(-0.4, 1.4, buried);
        return scene_out(color, light, 0.66, window, a);
    }

    fragment SceneOut snow_scene_fragment(FullscreenOut in [[stage_in]], constant SnowView &V [[buffer(0)]], constant int &layer [[buffer(1)]]) {
        float2 p = scene_point(in.position.xy, V);
        float px = 0.6 / V.frame.w;
        SceneOut out;
        if (layer < 0) out = sky(p, V);
        else if (layer == 9) out = cabin(p, V, px);
        else out = ground(p, V, layer, px);
        return out;
    }

    // MARK: 把烘焙好的冷杉種進場景
    struct Fir { float4 place, look; };
    struct FirOut { float4 position [[position]]; float2 uv; float4 look [[flat]]; };
    // sheet：格數、半寬（以高為 1）、—、—
    vertex FirOut snow_fir_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant Fir *firs [[buffer(0)]],
                                  constant SnowView &V [[buffer(1)]], constant float4 &sheet [[buffer(2)]]) {
        Fir f = firs[iid];
        float2 c = float2(vid & 1, vid >> 1);
        float half_width = f.place.z * sheet.y * 1.25 * f.look.z;
        float2 p = float2(f.place.x + (c.x * 2 - 1) * half_width * f.look.y, f.place.y - f.place.z * c.y);
        FirOut out;
        out.position = scene_position(p, V);
        out.uv = float2((c.x * 0.98 + 0.01 + f.look.x) / sheet.x, 1 - c.y);
        out.look = float4(f.place.w, f.look.y, f.look.w, 0);
        return out;
    }
    fragment SceneOut snow_fir_fragment(FirOut in [[stage_in]], constant SnowView &V [[buffer(0)]], texture2d<float> art [[texture(0)]]) {
        float4 s = art.sample(mipClamp, in.uv, bias(-0.5));
        if (s.a < 0.004) discard_fragment();
        float3 m = s.rgb / s.a;
        float layer = in.look.x, side = (m.b - 0.5) * in.look.y;
        float moon = saturate(0.55 + 0.75 * side);
        float3 needles = mix(float3(0.020, 0.052, 0.078), float3(0.085, 0.185, 0.190), m.r * moon) * (0.75 + 0.5 * m.r);
        float3 snow = moon_snow(saturate(m.r * (0.34 + 0.44 * moon)));
        float3 color = mix(needles, snow, m.g);
        // 空氣透視：越遠越融進夜霧。
        float haze = layer < 0.5 ? 0.70 : layer < 1.5 ? 0.42 : layer < 2.5 ? 0.16 : 0.0;
        color = mix(color, V.sky.rgb * (1.02 - 0.05 * layer), haze);
        float depth = layer > 3.5 ? 0.92 : 0.24 + 0.19 * layer;
        float foot = smoothstep(1.0, 0.955, in.uv.y);
        return scene_out(color, mix(0.30 + 0.35 * m.r, 0.95, m.g) * (1 - 0.6 * haze), depth, 0, s.a * foot);
    }
    """
}
