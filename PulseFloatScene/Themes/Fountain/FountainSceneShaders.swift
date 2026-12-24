/// 最後的合成：深色石緣的水池、鏡射的倒影、漣漪，再疊上空中的水與霧。
enum FountainSceneShaders {
    static let source = """

    fragment float4 fountain_half_fragment(FullscreenOut in [[stage_in]], texture2d<float> water [[texture(0)]]) {
        float2 t = 0.5 / float2(water.get_width(), water.get_height());
        return (water.sample(linearClamp, in.uv + t * float2(-1, -1)) + water.sample(linearClamp, in.uv + t * float2(1, -1))
              + water.sample(linearClamp, in.uv + t * float2(-1, 1)) + water.sample(linearClamp, in.uv + t)) * 0.25;
    }

    inline float3 fountainLamp(constant FountainView &v, const device FountainJet *jets, float x, thread float &nearest) {
        float spacing = v.basin.x * 1.8 / float(fountainJets), k = x / spacing + float(fountainJets) * 0.5 - 0.5;
        int i = clamp(int(floor(k)), 0, fountainJets - 1), j = clamp(i + 1, 0, fountainJets - 1);
        float f = smoothstep(0.0, 1.0, saturate(k - float(i)));
        nearest = (k - clamp(round(k), 0.0, float(fountainJets - 1))) * spacing;
        return mix(jets[i].lamp.rgb * jets[i].lamp.w, jets[j].lamp.rgb * jets[j].lamp.w, f);
    }

    // 水面的斜率：落水的漣漪、大鼓的浪、爆點跑向池邊的浪。p 是攤平的池面座標。
    inline float2 fountainSlope(constant FountainView &v, float2 p, float boil) {
        float2 slope = 0;
        if (boil > 0) {
            int layers = v.mood.x < 1 ? 1 : 2;
            for (int layer = 0; layer < layers; layer++) {
                float cell = layer == 0 ? 13.0 : 21.0;
                float2 g = p / cell + float(layer) * 7.3, i = floor(g), f = g - i - 0.5;
                float turn = v.time.x / (layer == 0 ? 0.6 : 0.9) + hash21(i + 3), life = fract(turn);
                float2 c = f - (hash22(i + fmod(floor(turn), 64.0) * 5) - 0.5) * 0.4;
                float r = length(c), wave = sin((r - life * 0.5) * 40) * exp(-pow((r - life * 0.42) / 0.09, 2.0));
                slope += c / max(r, 0.02) * wave * (1 - life) * smoothstep(0.5, 0.36, max(abs(f.x), abs(f.y))) * boil;
            }
        }
        for (int i = 0; i < 6; i++) {
            float4 shot = v.cannon[i];
            if (shot.z <= 0) continue;
            float2 d = p - float2(shot.x * v.basin.x * 0.9, 20);
            float r = length(d), front = 10 + 250 * shot.y, width = 7 + 16 * shot.y;
            float wave = sin((r - front) / width * 3) * exp(-pow((r - front) / width, 2.0));
            slope += d / max(r, 1.0) * wave * shot.z * exp(-shot.y * 2.6) * 1.7 * min(1.3, v.mood.y);
        }
        if (v.drop.z > 0) {
            // 點火的那一幀起，第一圈浪貼著池面往外跑；大雨落下時再來一圈更大的。
            float r = length(p), first = 12 + 620 * v.drop.x, thick = 10 + 30 * v.drop.x;
            slope += p / max(r, 1.0) * sin((r - first) / thick * 3) * exp(-pow((r - first) / thick, 2.0)) * 1.3 * exp(-v.drop.x * 3.0) * v.drop.z;
            float front = 260 * (v.drop.y - 0.86), width = 26;
            if (front > 0) {
                float wave = sin((r - front) / width * 3) * exp(-pow((r - front) / width, 2.0));
                slope += p / max(r, 1.0) * wave * 1.6 * smoothstep(2.3, 1.5, v.drop.x) * v.drop.z;
            }
        }
        return slope;
    }

    // 霧裡的彩虹：紅在外、紫在內。
    inline float3 fountainRainbow(float t) {
        float3 c = exp(-pow((t - float3(0.24, 0.47, 0.70)) / float3(0.17, 0.16, 0.17), 2.0));
        c.r += 0.28 * exp(-pow((t - 0.86) / 0.09, 2.0));
        return c;
    }

    fragment float4 fountain_scene_fragment(FullscreenOut in [[stage_in]], constant FountainView &v [[buffer(0)]], const device FountainJet *jets [[buffer(1)]],
                                            texture2d<float> water [[texture(0)]], texture2d<float> mist [[texture(1)]]) {
        float2 p = in.uv * v.frame.xy - float2(v.frame.x * 0.5, v.frame.z);
        float px = 1 / v.frame.w, rx = v.basin.x, ry = v.basin.y;
        float2 q = float2(p.x / rx, (p.y - v.basin.z) / ry);
        float r = length(q), grad = length(float2(q.x / rx, q.y / ry)) / max(r, 1e-4), inside = (1 - r) / max(grad, 1e-5);

        // 石緣：同一個橢圓往下移就是前面的厚度。
        float2 o = float2(p.x / (rx + 2.2), (p.y - v.basin.z - 0.6) / (ry + 1.3));
        float2 b = float2(o.x, (p.y - v.basin.z - 0.6 - v.basin.w) / (ry + 1.3));
        float outer = (1 - length(o)) / max(length(float2(o.x / (rx + 2.2), o.y / (ry + 1.3))) / max(length(o), 1e-4), 1e-5);
        float lower = (1 - length(b)) / max(length(float2(b.x / (rx + 2.2), b.y / (ry + 1.3))) / max(length(b), 1e-4), 1e-5);
        // 兩個橢圓之間掃過的部分也是石頭，兩端才沒有缺口。
        float sweep = min(rx + 2.2 - abs(p.x), min(p.y - v.basin.z - 0.6, v.basin.z + 0.6 + v.basin.w - p.y));
        float wall = max(outer, max(lower, sweep));
        float stone = smoothstep(-px, px, wall), pool = smoothstep(-px, px, inside), lip = smoothstep(-px, px, outer);

        float nearest;
        float3 lamp = fountainLamp(v, jets, p.x, nearest);
        float3 color = 0;
        float alpha = 0;
        float drop = v.drop.z, age = v.drop.x;
        float storm = drop * smoothstep(1.12, 1.45, age) * (1 - smoothstep(1.65, 2.35, age));
        if (stone > 0) {
            float3 deep = mix(float3(0.030, 0.036, 0.046), fountainTone(v, saturate(p.x / rx * 0.5 + 0.5)) * 0.10, v.tone[0].w > 0.5 ? 0.3 : 0.6);
            // 外壁由上往下變暗，上緣接住水面的光。
            float down = saturate((p.y - v.basin.z) / ry * 0.5 + 0.2);
            float3 rock = deep * (1.7 - 0.7 * down) + lamp * 0.085 * (1 - down) * (1 - down);
            float crest = exp(-pow((outer - 0.9) / 0.55, 2.0)) * (p.y > v.basin.z ? 1.0 : 0.45);
            rock += (lamp * 0.42 + 0.10) * crest * lip;
            color = rock;
            alpha = 0.94;
        }
        if (pool > 0) {
            float calm = 1 - v.mood.w;
            float boil = v.flow.w * calm * 0.55 + storm * 1.6;
            float2 plane = float2(p.x, q.y * rx * 0.33);
            float2 slope = fountainSlope(v, plane, boil);
            float line = fountainFront(v, p.x), below = p.y - line;
            float3 deep = fountainTone(v, saturate(p.x / rx * 0.5 + 0.5)) * float3(0.10, 0.11, 0.13) + float3(0.008, 0.012, 0.018);
            // 倒影：以前排噴嘴為軸鏡射並壓縮，池子裡才看得到整支水柱。
            float2 bent = float2(p.x + slope.x * 5, line - max(abs(below) * 2.3 + slope.y * 9, 0.0));
            float2 uv = float2((bent.x + v.frame.x * 0.5) / v.frame.x, (bent.y + v.frame.z) / v.frame.y);
            float2 blur = float2(0, (0.7 + 2.4 * abs(below) * 0.12) / v.frame.y);
            float3 sharp = (water.sample(linearZero, uv).rgb * 0.4 + water.sample(linearZero, uv + blur).rgb * 0.3 + water.sample(linearZero, uv - blur).rgb * 0.3);
            float3 soft = mist.sample(linearZero, uv).rgb;
            float depth = below > 0 ? 1.0 : 0.45;
            float3 mirror = (sharp * 0.62 + soft * 0.34) * depth;
            // 水下的燈：每盞一團光，在水裡往鏡頭這邊散開。
            float dy = below + slope.y * 1.5, glowY = exp(-dy * dy / (dy > 0 ? 46.0 : 14.0));
            float pearl = exp(-(nearest * nearest) / 5.5 - dy * dy / 2.2);
            float3 bed = lamp * (0.42 * glowY + 0.8 * pearl);
            float fresnel = 0.25 + 0.75 * smoothstep(1.0, -1.0, q.y);
            float glint = pow(saturate(slope.y * 0.9 + abs(slope.x) * 0.25), 1.5);
            float3 surface = deep + bed + mirror * (0.65 + 0.35 * fresnel) + (soft * 0.8 + lamp * 0.16) * glint;
            surface += fountainTone(v, saturate(p.x / rx * 0.5 + 0.5)) * 0.10 * smoothstep(2.2, 0.0, inside) * fresnel;
            // 張力：池面靜成一面鏡子，中央的燈在上面拖出一片光。
            surface += fountainTone(v, 0.5) * v.mood.w * (0.30 * exp(-abs(p.x) / 46) + 0.09) * (0.35 + 0.65 * fresnel);
            if (drop > 0) {
                // 爆點那一幀起，一圈光貼著水面由中央跑到池邊。
                float front = length(float2(p.x, q.y * rx * 0.62)) - 20 - 780 * age, thick = 5 + 34 * age;
                surface += (fountainTone(v, 0.5) * 1.5 + 0.35) * (exp(-pow(front / thick, 2.0)) + 0.35 * exp(min(front, 0.0) / 40) * step(front, 0.0)) * exp(-age / 0.16) * drop;
            }
            surface *= 0.72 + 0.28 * smoothstep(0.0, 2.5, inside);
            surface = 1 - exp(-surface * 1.15);
            color = mix(color, surface, pool);
            alpha = mix(alpha, 0.94, pool);
        }
        color *= stone;
        alpha *= stone;

        // 空中的水與霧。
        float4 wet = water.sample(linearClamp, in.uv);
        float3 light = wet.rgb, halo = mist.sample(linearClamp, in.uv).rgb;
        float cloud = fbm(float2(p.x * 0.022, p.y * 0.035) + v.drift.xy * 1.6, v.mood.x < 1 ? 2 : 3);
        float3 haze = halo * (0.30 + v.mood.z * (0.25 + 0.55 * cloud));
        float up = v.basin.z - p.y;
        if (storm > 0) {
            // 大雨砸在池面上揚起的水霧。
            float bank = exp(-pow(max(up - 2, 0.0) / (16 + 30 * cloud), 1.6)) * smoothstep(-8.0, 2.0, up) * smoothstep(1.0, 0.7, abs(q.x));
            haze += fountainTone(v, saturate(p.x / rx * 0.5 + 0.5)) * bank * storm * (0.2 + 1.2 * cloud) * 0.95;
        }
        float body = max(light.r, max(light.g, light.b)) - wet.a;
        light += haze;
        if (drop > 0 && age > 0.4) {
            float2 c = float2(p.x, up + 118);
            float arc = (232 - length(c)) / 22;
            float show = smoothstep(0.5, 0.95, age) * (1 - smoothstep(1.25, 1.62, age)) * drop;
            if (arc > 0 && arc < 1) {
                light += fountainRainbow(arc) * show * (0.10 + 0.62 * saturate(max(halo.r, max(halo.g, halo.b)))) * smoothstep(-2.0, 14.0, up) * smoothstep(1.0, 0.75, abs(q.x));
            }
        }
        float2 at = in.position.xy / v.frame.w;
        float inner = edge_mask(at, v.frame.xy, 12);
        light *= inner;
        // 保留色相的壓縮，只讓最亮的地方偏白：淺色桌布上水冠仍然有顏色。
        float peak = max(light.r, max(light.g, light.b)), bent = 1 - exp(-peak * 1.12);
        float3 shown = mix(light * (bent / max(peak, 1e-4)), 1 - exp(-light * 1.25), 0.72);
        // 水本身比光多遮住一點桌布：淺色桌布上水絲與水冠的邊緣因此比較深、比較飽和，深色桌布上幾乎看不出差別。
        // 偏白的水滴遮多了會變成灰點，所以看飽和度；沒有色相的配色本來就靠灰階。光暈則剛好等於自己的亮度。
        float cover = saturate(max(shown.r, max(shown.g, shown.b)));
        float hue = v.tone[0].w > 0.5 ? 1.0 : smoothstep(0.30, 0.62, 1 - min(shown.r, min(shown.g, shown.b)) / max(cover, 1e-3));
        cover += (1 - cover) * mix(0.30, 0.70, hue) * smoothstep(0.10, 0.45, body) * inner;
        color = color * (1 - cover * 0.55) + shown * (1 - 0.35 * color);
        alpha = cover + alpha * (1 - cover);
        color = min(color, 1.0);
        return dither(float4(min(color, max(alpha, 0.0)), alpha), in.position.xy);
    }
    """
}
