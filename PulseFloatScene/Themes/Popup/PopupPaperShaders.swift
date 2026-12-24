/// 紙：一盞左上方的檯燈、一點天光，影子有真正的半影，背光時透出來。沒有自發光也沒有塑膠反光。
enum PopupPaperShaders {
    static let source = """
    struct PopupPixel { float4 color [[color(0)]]; uint mask [[sample_mask]]; };

    inline float popup_edge(float2 pixel, constant GPUAudio &audio) {
        float2 size = audio.view.xy / audio.view.z;
        return edge_mask(pixel / audio.view.z, size, 7);
    }

    // 檯燈照到這一點的比例 0…1。先找擋住光的東西離多遠，越遠半影越寬。
    // at、size 是貼圖對準的點與 xy 範圍的倒數。
    inline float popup_shadow(float3 p, float2 pixel, float3 at, float2 size, constant PopupScene &u, depth2d<float> map) {
        constexpr sampler compare(filter::linear, address::clamp_to_edge, compare_func::less_equal);
        constexpr sampler nearest(filter::nearest, address::clamp_to_edge);
        int taps = int(u.lamp.w);
        p -= at;
        float3 q = float3(dot(p, u.lightRight.xyz) * size.x, dot(p, u.lightUp.xyz) * size.y, 0.5 - 0.5 * dot(p, u.lightDir.xyz) * u.lightDir.w);
        float2 uv = q.xy * float2(0.5, -0.5) + 0.5, span = size * 0.5;
        float border = smoothstep(0.0, 0.05, min(min(uv.x, 1 - uv.x), min(uv.y, 1 - uv.y)));
        if (border <= 0) return 1;
        float z = q.z - 0.012 * 0.5 * u.lightDir.w;
        if (taps < 6) {
            float lit = 0;
            for (int i = 0; i < 4; i++) lit += map.sample_compare(compare, uv + (float2(i & 1, i >> 1) - 0.5) * 0.055 * span, z);
            return mix(1.0, lit * 0.25, border);
        }
        float turn = fract(52.9829189 * fract(dot(floor(pixel), float2(0.06711056, 0.00583715)))) * TAU;
        float sum = 0, count = 0;
        int search = taps / 2;
        for (int i = 0; i < search; i++) {
            float r = sqrt((float(i) + 0.5) / float(search)) * 0.17, t = turn + float(i) * 2.39996;
            float d = map.sample(nearest, uv + float2(cos(t), sin(t)) * r * span);
            if (d < z) { sum += d; count += 1; }
        }
        if (count < 0.5) return 1;
        float gap = (z - sum / count) * 2 / u.lightDir.w;
        float radius = clamp(0.012 + 0.115 * gap, 0.014, 0.17), lit = 0;
        for (int i = 0; i < taps; i++) {
            float r = sqrt((float(i) + 0.5) / float(taps)) * radius, t = turn + 1.3 + float(i) * 2.39996;
            lit += map.sample_compare(compare, uv + float2(cos(t), sin(t)) * r * span, z);
        }
        return mix(1.0, lit / float(taps), border);
    }

    // n 朝向觀看者；open 是接觸處的遮蔽 0…1；thin 是透光的程度。
    inline float3 popup_lit(float3 base, float3 p, float3 n, float open, float thin, float2 pixel, constant PopupScene &u, depth2d<float> map, depth2d<float> heroMap) {
        float facing = dot(n, u.lightDir.xyz), side = facing >= 0 ? 1.0 : -1.0;
        float3 from = p + n * side * 0.012 + u.lightDir.xyz * 0.010;
        // 主角飛到書的陰影貼圖外面時用它自己的那一張。
        bool isNear = distance(p, u.hero.xyz) * u.hero.w < 1 && u.hero.w > 0;
        float lit = isNear ? popup_shadow(from, pixel, u.hero.xyz, float2(u.hero.w), u, heroMap)
                           : popup_shadow(from, pixel, u.lightAt.xyz, float2(u.lightRight.w, u.lightUp.w), u, map);
        // 燈罩的光圈：左上最亮，往右下慢慢暗。
        float2 away = float2((p.x - u.lamp.y) / 7.4, clamp((p.z + 0.2) / 5.5, -0.35, 0.35));
        float pool = 1.10 / (1 + dot(away, away) * 1.15);
        float3 key = float3(1.0, 0.925, 0.80) * (1.36 * pool * u.lamp.x);
        float3 sky = mix(float3(0.17, 0.155, 0.15), float3(0.25, 0.28, 0.335), n.y * 0.5 + 0.5) * (0.42 + 0.58 * u.lamp.x);
        // 光穿過紙：顏色變濃、變暖。
        float3 through = base * sqrt(base) * float3(1.0, 0.88, 0.70) * (0.62 * thin);
        float3 light = key * lit * mix(saturate(facing) * 0.92 + 0.08 * saturate(facing * 8), 0.0, step(facing, 0.0));
        return base * (light + sky * open) + through * key * lit * saturate(-facing * 1.2);
    }

    // 燙金：反射的明暗帶跟著朝向與位置移動，hi-hat 時一塊塊亮起來（cell 是第幾塊：一扇窗、一道褶）。
    inline float3 popup_foil(float3 p, float3 n, float3 v, float seed, float cell, constant PopupScene &u) {
        float3 r = reflect(-v, n);
        float band = r.x * 1.5 + r.y * 2.6 + p.x * 0.55 + p.y * 0.8 + seed * 2.0 + u.lightDir.x * 4;
        float shine = pow(0.5 + 0.5 * sin(band * 2.6), 2.2);
        float pick = step(0.62, hash21(float2(cell + seed * 71.0, floor(u.fine.z * 997.0))));
        float flash = u.lamp.z * pick;
        float3 gold = u.papers[7].rgb;
        float3 c = gold * mix(float3(0.62, 0.47, 0.30), float3(1.08), shine) + gold * float3(0.25, 0.24, 0.20) * shine * shine;
        return c * (0.35 + 0.65 * u.lamp.x) + float3(1.0, 0.93, 0.72) * flash * (0.35 + 0.5 * shine);
    }

    // 已經是 0…1 附近的線性值：亮部稍微收住再轉成 sRGB。
    inline float3 popup_print(float3 c) { return softClip(toSRGB(c)); }

    """
}
