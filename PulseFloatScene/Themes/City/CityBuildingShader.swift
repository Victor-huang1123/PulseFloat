/// 大樓：每棟一個四邊形，窗戶、屋頂、邊光都在 fragment 裡依像素格畫出來（對齊實際像素，不會有摩爾紋）。
enum CityBuildingShader {
    static let source = """
    constant int ROOF_FLAT = 0, ROOF_SETBACK = 1, ROOF_SPIRE = 2, ROOF_SLANT = 3, ROOF_ANTENNA = 4, ROOF_CROWN = 5, ROOF_LANDMARK = 6, ROOF_QUAY = 7;

    struct CityTower {
        float4 box;    // 中心 x、半寬、高度、層（0 遠…2 近）
        float4 look;   // 屋頂、立面、種子、轉角
        float4 state;  // 音量、峰值、頻率位置
    };
    struct TowerOut {
        float4 position [[position]];
        float4 rect [[flat]];         // 左、右、底（px）、高（px）
        float4 look [[flat]];
        float4 state [[flat]];        // 音量、峰值、頻率位置、層
        float3 glow;                  // 爆炸打在這個角上的光
    };

    vertex TowerOut city_tower_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant CityTower *towers [[buffer(0)]],
                                      constant CityView &view [[buffer(1)]]) {
        constant CityTower &b = towers[iid];
        float px = view.frame.z, ground = round(view.water.x * px);
        float left = round((b.box.x - b.box.y) * px), right = max(left + 1, round((b.box.x + b.box.y) * px)), high = max(1.0, round(b.box.z * px));
        float extra = (int(b.look.x) == ROOF_ANTENNA || int(b.look.x) == ROOF_SPIRE ? b.box.z * 0.24 + 3 : 1) * px;
        float2 uv = float2(vid & 1, vid >> 1);
        float2 pixel = float2(mix(left - 1, right + 1, uv.x), mix(ground, ground - high - extra, uv.y));
        TowerOut out;
        out.position = float4(pixel / (view.frame.xy * px) * float2(2, -2) + float2(-1, 1), 0, 1);
        out.rect = float4(left, right, ground, high);
        out.look = b.look;
        out.state = float4(b.state.xyz, b.box.w);
        float2 at = pixel / px;
        float3 glow = 0;
        for (int i = 0; i < CITY_LIGHTS; i++) {
            float2 d = at - view.lights[i].xy;
            glow += view.lightColors[i].rgb * view.lights[i].z / (1 + dot(d, d) / 900.0);
        }
        out.glow = glow;
        return out;
    }

    // 台北 101 式的塔身：收分的基座、八節外擴的斗、皇冠與尖塔。h 是 0…1 的高度，回傳半寬（相對於基座）。
    inline float landmark_half(float h) {
        if (h < 0.20) return mix(0.92, 0.66, h / 0.20);
        if (h < 0.70) { float f = fract((h - 0.20) / 0.0625); return 0.60 + 0.20 * f; }
        if (h < 0.745) return 0.50;
        if (h < 0.79) return 0.36;
        if (h < 0.82) return 0.20;
        return mix(0.11, 0.03, (h - 0.82) / 0.18);
    }

    template <bool staged> inline float4 landmark(TowerOut in, constant CityView &view) {
        float px = view.frame.z, half0 = (in.rect.y - in.rect.x) * 0.5;
        float2 p = float2(in.position.x - (in.rect.x + in.rect.y) * 0.5, in.rect.z - in.position.y);
        float h = p.y / in.rect.w, hw = max(0.6, landmark_half(h) * half0);
        float cover = saturate(hw - abs(p.x) + 0.5) * step(h, 1.0);
        if (cover <= 0) return 0;
        float across = p.x / hw, round3 = 1 - 0.45 * across * across;
        float3 accent = view.tone[2].rgb, tint = mix(view.tone[1].rgb, view.tone[2].rgb, saturate(h * 1.1));
        float3 c = mix(view.body.rgb * 1.25, view.haze.rgb, 0.12 + 0.20 * exp(-h * 6)) * (0.7 + 0.5 * round3);
        float seg = (h - 0.20) / 0.0625, f = fract(seg), lit = 0;
        if (h < 0.70) {
            // 燈光由下往上亮到音量；分節的簷口是一圈 LED。
            float unit = h < 0.20 ? h / 0.70 : (0.20 + (floor(seg) + 0.35 + 0.3 * f) * 0.0625) / 0.70;
            float meter = smoothstep(unit - 0.05, unit + 0.03, view.level.y);
            float column = fmod(floor(p.x + 512), max(2.0, round(1.5 * px))) < 1 ? 0.35 : 1.0;
            column *= fmod(floor(p.y), max(3.0, round(1.7 * px))) < 1 ? 0.55 : 1.0;
            float eave = h >= 0.20 ? smoothstep(0.76, 0.92, f) : 0.0;
            float body = h >= 0.20 ? 0.30 + 0.45 * f : 0.34;
            lit = (body * column * (0.16 + 0.70 * meter) + eave * (0.42 + 0.85 * meter)) * round3;
            c *= h >= 0.20 ? 0.72 + 0.5 * f : 1.0;
        } else if (h < 0.82) {
            // 皇冠：一層層的平台，簷口亮、牆面暗，大鼓打下時整座點亮。
            float tier = fract((h - 0.70) / 0.0225);
            lit = (0.22 + 0.34 * smoothstep(0.55, 0.9, tier) + 0.85 * view.level.z) * round3;
            tint = mix(accent, float3(1), 0.12 + 0.2 * view.level.z);
        } else {
            lit = 0.30 + 1.0 * view.level.z * (1 - 0.6 * (h - 0.82) / 0.18);
            tint = mix(accent, float3(1), 0.25);
        }
        if (staged) {
            // 張力：塔身暗下來，光收進皇冠。爆點：亮帶由下往上衝過塔身，整座塔燒到尾聲。
            float hush = view.calm.x;
            lit *= h < 0.70 ? 1 - 0.62 * hush : 1 + 0.25 * hush;
            if (h >= 0.70) lit += 0.85 * hush * round3;
            if (view.drop.y > 0) {
                float t = view.drop.x + 0.05 - h * DROP_CLIMB;
                float heat = view.drop.y * smoothstep(0.0, 0.03, t) * (0.9 * exp(-max(t, 0.0) / 0.14) + 0.75 * (1 - smoothstep(0.7, 2.0, view.drop.x)));
                lit += heat * round3 * (h < 0.70 ? 0.55 + 0.45 * f : 0.9);
                tint = mix(tint, mix(view.warm.rgb, float3(1), 0.25), saturate(heat) * 0.7);
            }
        }
        // 沒有音樂時整座塔維持平日的點燈。
        c += tint * lit * (1 + 0.55 * (1 - view.level.x));
        float rim = smoothstep(1.8, 0.4, hw - abs(p.x));
        c += in.glow * (0.10 + 0.75 * rim);
        return float4(c, 1) * cover;
    }

    // 河岸：一道深色的堤防與一排路燈。
    template <bool staged> inline float4 quay(TowerOut in, constant CityView &view) {
        float px = view.frame.z;
        float2 p = float2(in.position.x / px, (in.rect.z - in.position.y) / px);
        float bank = step(p.y, 1.3);
        float gap = 8.5, id = floor(p.x / gap), x = (fract(p.x / gap) - 0.5) * gap;
        float r = max(0.55, 0.75 / px);
        float lamp = exp(-(x * x + (p.y - 2.3) * (p.y - 2.3)) / (r * r)) * (0.65 + 0.35 * hash11(id + 4.0));
        if (staged) lamp *= (1 - 0.72 * city_dark(view, p.x, 0.5)) * (1 + 0.6 * city_lift(view, p.x, 0));
        float3 c = view.body.rgb * 0.75 * bank + view.warm.rgb * lamp * 1.15;
        return float4(c, max(bank, saturate(lamp * 1.1)));
    }

    // staged：張力或爆點。分成兩支，平常的畫面與成本才完全不變。
    template <bool staged> inline float4 tower_color(TowerOut in, constant CityView &view) {
        int roof = int(in.look.x), facade = int(in.look.y);
        float px = view.frame.z, seed = in.look.z, layer = in.state.w;
        float4 result;
        if (roof == ROOF_LANDMARK) {
            result = landmark<staged>(in, view);
        } else if (roof == ROOF_QUAY) {
            result = quay<staged>(in, view);
        } else {
            float half0 = (in.rect.y - in.rect.x) * 0.5, tall = in.rect.w;
            float2 p = float2(in.position.x - (in.rect.x + in.rect.y) * 0.5, in.rect.z - in.position.y);
            float hw = half0, top = tall, slope = 1;
            if (roof == ROOF_SETBACK || roof == ROOF_SPIRE) {
                float low = floor(tall * (0.62 + 0.16 * fract(seed * 5.1))), mid = floor(mix(low, tall, 0.62));
                hw = p.y > mid ? ceil(half0 * 0.44) : p.y > low ? ceil(half0 * 0.72) : half0;
                top = p.y > mid ? tall : p.y > low ? mid : low;
            } else if (roof == ROOF_SLANT) {
                float lean = fract(seed * 3.7) > 0.5 ? 1.0 : -1.0;
                top = tall - (p.x * lean + half0) * 0.55;
                slope = 1.14;
            }
            bool body = p.y <= tall + 0.5;
            float cover = body ? saturate(hw - abs(p.x) + 0.5) * saturate((top - p.y) / slope + 0.5) : 0.0;
            float3 lamp = 0;
            // 桅桿與航空警示燈。
            if (roof == ROOF_ANTENNA || roof == ROOF_SPIRE) {
                float mast = tall * 0.20 + 1.5 * px, offset = roof == ROOF_SPIRE ? 0.0 : floor(half0 * (fract(seed * 9.1) - 0.5));
                float thick = max(0.5, 0.26 * px * (1 - 0.6 * saturate((p.y - tall) / mast)));
                float dx = abs(p.x - offset);
                if (p.y > tall - 2 && p.y < tall + mast) cover = max(cover, saturate(thick - dx + 0.5) * 0.9);
                float2 tip = float2(dx, p.y - tall - mast);
                float beat = 0.55 + 0.35 * sin(view.beat.w * 1.9 + seed * 40) + 0.9 * view.beat.y * step(0.5, hash11(seed * 91 + view.beat.z * 17));
                float spot = exp(-dot(tip, tip) / max(0.8, 0.30 * px * px));
                lamp = float3(1.0, 0.16, 0.10) * spot * beat * (layer > 0.5 ? 1.0 : 0.6);
            }
            if (cover <= 0 && lamp.r < 0.01) discard_fragment();

            float h = p.y / px, across = p.x / half0;
            float face = across < in.look.w ? 1.0 : 0.62;
            float depth = layer < 0.5 ? 0.52 : layer < 1.5 ? 0.24 : 0.05;
            float3 c = mix(view.body.rgb, view.haze.rgb, saturate(depth + 0.22 * exp(-h / 16))) * mix(1.0, face, 1 - 0.6 * depth);
            c += view.warm.rgb * 0.07 * exp(-h / 5);

            // 窗格以整數 px 為單位；樓面太小時（縮圖）改用平均亮度。
            float grid = view.level.w;
            float2 cell = float2(facade == 1 ? 2 : facade == 2 ? 5 : 3, facade == 1 ? 5 : facade == 2 ? 3 : 4) * grid;
            if (layer < 0.5) cell = max(float2(2), cell - grid);
            cell = max(float2(2), round(cell));
            float margin = max(1.0, round(0.5 * px));
            float2 q = float2(p.x + hw - margin, top - p.y - margin - 1);
            float2 id = floor(q / cell), in_cell = q - id * cell;
            float2 key = float2(id.x, floor(p.y / cell.y)) + seed * 517.0 + layer * 31.0;
            float pane = step(in_cell.x, cell.x - 1.1) * step(in_cell.y, cell.y - (facade == 2 ? 1.1 : 1.6)) * step(0.0, q.x) * step(q.x, 2 * hw - 2 * margin) * step(0.0, q.y);
            if (px < 0.9) { pane = 0.42; }
            float3 dice = float3(hash21(key), hash21(key + 57.3), hash21(key + 113.9));
            float row = p.y / tall, level = in.state.x;
            // 音量的上緣有一點參差，像真的有人在開關燈。
            float meter = smoothstep(-0.05, 0.05, level - row + (dice.z - 0.5) * 0.09) * step(0.001, level);
            float crest = exp(-pow((level - row) * tall / (cell.y * 1.4), 2.0)) * step(0.01, level);
            float occupied = step(dice.x, facade == 3 ? 0.62 : 0.86);
            float3 program = palette3(view.tone, saturate(in.state.z * 0.86 + 0.10 * (dice.y - 0.5) + 0.08));
            program = mix(program, dice.y < 0.55 ? view.warm.rgb : view.cool.rgb, dice.y < 0.20 || dice.y > 0.90 ? 0.80 : 0.10);
            float3 light = program * meter * occupied * (0.34 + 0.72 * dice.z * dice.z + 0.18 * hash11(id.y + seed * 77) + 0.55 * crest);
            // 一直有人在家的窗；少數在換班。
            float shift = dice.z > 0.93 ? floor(view.beat.w * 0.25 + dice.y * 9) : 0.0;
            float home = step(hash21(key + 7.7 + shift), facade == 3 ? 0.38 : facade == 1 ? 0.18 : 0.28);
            light = max(light, home * (dice.y < 0.68 ? view.warm.rgb : view.cool.rgb) * (0.34 + 0.62 * dice.z * dice.z) * (1.45 - 0.95 * view.level.x));
            float glint = step(1 - 0.035 * view.water.w, hash21(key + view.beat.z * 211.0)) * view.beat.y;
            light += mix(view.cool.rgb, float3(1), 0.4) * glint * 1.1;
            // 帷幕亮起的樓面本身也泛著光，遠看是一整段光柱。
            float3 wash = palette3(view.tone, in.state.z) * meter * (0.08 + 0.18 * crest) * (layer < 0.5 ? 0.6 : 1.0);
            if (staged) {
                // 一間一間關燈；屋頂的峰值燈不關，黑暗裡仍看得到音樂。
                float center = (in.rect.x + in.rect.y) * 0.5 / px, dark = city_dark(view, center, seed), lift = city_lift(view, center, row);
                float off = smoothstep(dice.y * 0.75, dice.y * 0.75 + 0.25, dark);
                light *= 1 - 0.95 * off;
                wash *= 1 - 0.90 * dark;
                c *= 1 - 0.30 * dark;
                light += mix(program, view.warm.rgb, 0.45) * lift * (0.30 + 0.85 * dice.z) * step(dice.x, 0.93);
                wash += palette3(view.tone, in.state.z) * lift * 0.10;
            }
            light *= pane * mix(1.0, face, 0.45) * (layer < 0.5 ? 0.62 : layer < 1.5 ? 0.88 : 1.0);

            float roofline = top - p.y, side = hw - abs(p.x);
            float edge = saturate(1.4 - roofline / slope) * step(-0.5, roofline);
            // 樓頂的燈是峰值；爆炸的光沿著屋頂與樓緣勾邊。
            float lampOn = (roof == ROOF_CROWN ? 0.26 : 0.05) + (roof == ROOF_CROWN ? 0.9 : 0.42) * in.state.y * in.state.y;
            light += palette3(view.tone, in.state.z) * edge * lampOn * (layer < 0.5 ? 0.6 : 1.0);
            c += in.glow * (0.07 + 0.95 * edge + 0.40 * saturate(1.5 - side)) * (layer < 0.5 ? 0.7 : 1.0);
            c += light + wash;
            float3 lit = c * cover + lamp;
            result = float4(lit, max(cover * 0.95, max(lit.r, max(lit.g, lit.b))));
        }
        result.rgb = softClip(result.rgb);
        result.a = saturate(max(result.a, max(result.r, max(result.g, result.b))));
        // 天際線在視窗兩側沉進夜色。
        float x = in.position.x / px, far = min(x, view.frame.x - x);
        return result * smoothstep(1.0, min(26.0, view.frame.x * 0.12), far);
    }

    fragment float4 city_tower_fragment(TowerOut in [[stage_in]], constant CityView &view [[buffer(1)]]) { return tower_color<false>(in, view); }
    fragment float4 city_tower_staged(TowerOut in [[stage_in]], constant CityView &view [[buffer(1)]]) { return tower_color<true>(in, view); }
    """
}
