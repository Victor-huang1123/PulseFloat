/// 稜鏡的 MSL（自動接在 `GPUShaders.common` 後面）。
///
/// 全部以線性光計算，最後才編碼成 sRGB。`prism_light` 把 z = 0 平面上的光（白光、扇形、塵埃、桌面焦散）畫進浮點貼圖，
/// rgb 是光、a 是額外的陰影；`prism_compose` 逐像素追蹤玻璃，玻璃看到的光就從那張貼圖取樣，再疊上光暈。
enum PrismShaders {
    static let source = GPUShader(types + PrismDropShader.source + inside + light + glass + compose)

    private static let types = """
    struct PrismU {
        float4 view;    // 稜鏡中心 px、每單位 px、每 pt 的 px
        float4 beam;    // 入射點、方向
        float4 fan;     // 虛焦點、兩端角度
        float4 inner;   // 玻璃裡兩端的角度、扇形到右緣的距離、桌面高度
        float4 drive;   // 玻璃內的閃光、稜線閃光、整體能量、塵埃時鐘
        float4 detail;  // 取樣數、每個取樣的波長數、內部反射次數、細節 0…2
        float4 white;   // 白光的顏色（線性）、音樂的存在感 0…1
        float4 body;    // 玻璃的吸收色、光保留多少顏色（中性配色小於 1）
        float4 glint;   // 稜角星芒的位置、強度，w 是白光從左緣到玻璃的長度
        // 以下只有張力與爆點（staged）使用。
        float4 stage;   // 張力、三道彩虹的亮度、右面的朝向（弧度）、彩虹取代配色的比例
        float4 turn;    // 原本扇形的亮度、中心的閃亮、彩虹的半張角、浮起的程度
        float4 sweep;   // 旋轉的角速度、種子
    };
    struct PrismRay { float4 data; float4 color; };
    constant int PRISM_RAYS = 32;

    // 光線之間平滑內插；t 是 0（低頻）…1（高頻）。
    inline PrismRay prism_ray(constant PrismRay *rays, float t) {
        float x = clamp(t * PRISM_RAYS - 0.5, 0.0, PRISM_RAYS - 1.001);
        int i = int(x);
        float f = smoothstep(0.0, 1.0, x - i);
        PrismRay r;
        r.data = mix(rays[i].data, rays[i + 1].data, f);
        r.color = mix(rays[i].color, rays[i + 1].color, f);
        return r;
    }

    """

    private static let inside = """

    // 玻璃裡的光：從入射點的一束白光展開成光譜。p 是 z = 0 平面上的點。
    template <bool staged> inline float3 prism_inside(float2 p, constant PrismU &u, constant PrismRay *rays) {
        float2 v = p - u.beam.xy;
        float r = length(v);
        float middle = (u.inner.x + u.inner.y) * 0.5, half_angle = (u.inner.x - u.inner.y) * 0.5;
        float2 axis = float2(cos(middle), sin(middle));
        float along = dot(v, axis), across = v.y * axis.x - v.x * axis.y;
        float w = 0.010 + max(0.0, along) * tan(half_angle);
        float x = across / w;
        PrismRay ray = prism_ray(rays, 0.5 - 0.5 * x);
        float3 tint = mix(u.white.rgb, ray.color.rgb, smoothstep(0.0, 0.30, r));
        float shape = exp(-pow(abs(x), 4.0)) * smoothstep(-0.02, 0.01, along);
        float level = 0.5 + 0.5 * u.drive.z + 0.9 * ray.data.x;
        float3 c = tint * shape * level * 0.020 / w;
        // 大鼓抵達：整條內部光路白熱，外面一團柔光。
        float2 q = v - axis * clamp(along, 0.0, 0.34);
        float d2 = dot(q, q);
        c += u.drive.x * (tint * 0.75 + 0.40 * u.white.rgb) * 1.7 * exp(-d2 / 0.0011) + u.drive.x * tint * 0.62 * exp(-d2 / 0.012);
        if (staged) c = c * u.turn.x * (1 - 0.35 * u.stage.x) + prism_heart(p, u, rays);
        return c;
    }

    // 小鼓打在稜角上的星芒。
    inline float3 prism_star(float2 p, constant PrismU &u) {
        float power = u.glint.z;
        if (power < 0.002) return 0;
        float2 g = abs(p - u.glint.xy), q = float2(g.x + g.y, abs(g.x - g.y)) * 0.7071;
        float size = 0.018 + 0.052 * power, thin = max(0.0026, 0.8 / u.view.z);
        float star = exp(-g.x / size - g.y / thin) + exp(-g.y / size - g.x / thin) + 0.4 * exp(-q.x * 2.0 / size - q.y / thin);
        float d2 = dot(g, g);
        return power * (mix(u.body.rgb * u.body.rgb, u.white.rgb, exp(-d2 / 0.00012)) * 2.4 * star + u.body.rgb * 0.40 * exp(-d2 / 0.0009));
    }
    """

    private static let light = """

    // 桌面上的焦散：兩層互相扭曲的波紋，只留下亮脊。
    inline float prism_caustic(float2 q, float time) {
        q += 0.35 * float2(sin(q.y * 1.7 + time * 0.31), cos(q.x * 1.3 - time * 0.23));
        float a = abs(sin(q.x * 2.1 + 1.3 * sin(q.y * 1.1 + time * 0.17))), b = abs(sin(q.x * 1.2 - q.y * 1.9 + time * 0.13));
        float net = pow(1.0 - a, 3.0) + 0.7 * pow(1.0 - b, 3.0);
        return net * (0.25 + 1.3 * vnoise(q * 0.9 + time * 0.11));
    }

    // staged：張力或爆點。分成兩支，平常的畫面與成本才完全不變。
    template <bool staged> inline float4 light_color(FullscreenOut in, constant GPUAudio &audio, constant PrismU &u, constant PrismRay *rays,
                                                     constant float4 *planes) {
        // 半解析度的低畫質也用同一套 px：由 uv 換算。
        float2 px = in.uv * audio.view.xy;
        float2 p = (px - u.view.xy) / u.view.z * float2(1, -1);
        float pixel = dfdx(px.x) / u.view.z, time = u.drive.w, amount = audio.clock.w, detail = u.detail.w, alive = u.white.w;
        // 玻璃的截面裡面沒有外部的光。
        float outside = max(dot(planes[0].xyz, float3(p, 0)) - planes[0].w, max(dot(planes[1].xyz, float3(p, 0)) - planes[1].w,
                                                                                dot(planes[2].xyz, float3(p, 0)) - planes[2].w));
        float open = smoothstep(-pixel, pixel, outside);
        float3 c = 0;
        float shade = 0;

        // MARK: 射入的白光
        float2 v = p - u.beam.xy;
        float back = -dot(v, u.beam.zw), across = v.x * u.beam.w - v.y * u.beam.z;
        if (back > -0.03 && abs(across) < 0.12) {
            float w = max(0.0062 + 0.0022 * u.drive.z, 0.75 * pixel);
            // 張力：白光細成一條線。
            if (staged) w = max(w * (1 - 0.68 * u.stage.x), 0.60 * pixel);
            float core = exp(-across * across / (w * w)), halo = exp(-abs(across) / 0.018);
            float dust = 0.72 + 0.56 * vnoise(float2(back * 26.0 + time * 9.0, across * 90.0));
            float level = 0.85 + 0.75 * u.drive.z;
            // 平常就有微弱的光脈衝沿著光束前進；大鼓那一刻一道亮的剛好抵達，尾巴跟著收進玻璃。
            float phase = fract((back + time * 1.15) / 0.46) - 0.5;
            float pulse = alive * 0.9 * exp(-phase * phase * 0.2116 / 0.0009);
            float arrive = 0;
            for (int i = 0; i < 6; i++) {
                float4 k = audio.kicks[i];
                if (k.y <= 0 || k.x > 0.3) continue;
                arrive += pow(k.y, 1.6) * smoothstep(0.0, 1.0, 1.0 - (back + k.x * 4.0) / 0.75);
            }
            arrive *= amount;
            c += u.white.rgb * open * (core * (level * dust + pulse + 2.4 * arrive) + halo * (0.055 * level * dust + 0.05 * pulse + 0.30 * arrive));
            // 淺色桌布上白光要靠兩側的冷灰影才看得見。
            // 從視窗左緣的暗處慢慢亮起來，不是一截切斷的光棍。
            float born = 1.0 - smoothstep(0.35, 1.0, back / u.glint.w);
            c *= born;
            shade += born * open * 0.34 * exp(-across * across / (w * w * 14.0)) * (1.0 - 0.75 * core);
        }

        // MARK: 扇形
        float2 f = p - u.fan.xy;
        float r = length(f), angle = atan2(f.y, f.x), span = u.fan.z - u.fan.w;
        float t = (u.fan.z - angle) / span;
        if (t > -0.12 && t < 1.12 && f.x > 0) {
            PrismRay ray = prism_ray(rays, t);
            float s = max(0.0, r - 0.10), level = ray.data.x;
            // 稜鏡附近是連續的光譜，往外才分成一道一道；間距小於幾個像素時不分，避免鋸齒。
            float pitch = r * span / PRISM_RAYS;
            float comb = abs(fract(t * PRISM_RAYS) - 0.5);
            float width = 0.20 + 0.20 * level;
            float ridge = exp(-comb * comb / (width * width));
            float split = smoothstep(1.5, 5.0, pitch / pixel) * (0.62 + 0.2 * smoothstep(0.2, 1.4, s));
            float structure = mix(1.0, 0.16 + 1.10 * ridge, split);
            // 每道光的長度跟著音量：扇形的外緣就是頻譜。
            float reach = mix(1.15 * u.inner.z, 0.42 + 1.05 * u.inner.z * level, alive);
            float fall = 1.0 - smoothstep(0.25 * reach, reach, s);
            // 合攏時光譜疊成一束，灰塵的明暗也跟著平下來。
            if (staged) structure = mix(structure, 1.0, u.stage.x);
            float strength = (0.34 - 0.18 * alive + 2.1 * level * level + 0.25 * level) * fall * fall / (0.55 + 1.05 * s);
            float2 q = float2(s * 7.0 - time * 1.5, t * 30.0);
            float dust = 0.62 + 0.76 * vnoise(q);
            if (detail > 0.5) dust *= 0.80 + 0.40 * vnoise(float2(s * 26.0 - time * 4.2, t * 95.0 + 7.0));
            if (detail > 1.5) dust *= 0.86 + 0.28 * vnoise(float2(s * 2.2 - time * 0.4, t * 230.0));
            // 尾端在視窗右緣之前慢慢淡出，不會被切成一條直線。
            float side = smoothstep(-0.055, 0.02, t) * smoothstep(1.055, 0.98, t) * pow(1.0 - smoothstep(0.55, 1.04, s / u.inner.z), 1.3);
            float glow = strength * structure * dust;

            // 波前：銳利的前緣、拖在後面的亮尾；弱的低音只走一小段。
            float front = 0, wake = 0;
            for (int i = 0; i < 6; i++) {
                float4 k = audio.kicks[i];
                if (k.y <= 0 || k.x > 0.55) continue;
                float d = s - k.x * u.inner.z / 0.35 - 0.05 * (level - 0.4);
                float run = pow(k.y, 1.6) * (1.0 - smoothstep(0.25 * k.y, 0.10 + 0.45 * k.y, k.x));
                front += run * (d > 0 ? exp(-d * d / 0.00016) : exp(d / 0.026));
                wake += run * (d > 0 ? 0.0 : exp(d / 0.30));
            }
            front *= amount;
            wake *= amount;
            float carry = 0.35 + 0.65 * level;
            glow += structure * dust * wake * carry * 0.85 + mix(1.0, structure, 0.65) * front * (0.55 + 1.1 * carry);

            // 音符的亮點沿著光線飛出去。
            constant PrismRay &own = rays[clamp(int(t * PRISM_RAYS), 0, PRISM_RAYS - 1)];
            float knot = s - own.data.y;
            float spark = own.data.z * (knot > 0 ? exp(-knot * knot / 0.00012) : exp(knot / 0.07)) * exp(-comb * comb / 0.045);
            glow += 2.6 * spark;

            if (staged) glow *= u.turn.x * (1 - 0.10 * u.stage.x);
            float3 hue = ray.color.rgb;
            float hot = saturate(0.32 * exp(-s / 0.10) + 0.30 * level * level * fall + 0.34 * front + 0.55 * spark);
            c += mix(hue, u.white.rgb, hot) * glow * side * open;

            // 塵埃：隨光流向外飄的細點，平常微亮，hi-hat 讓一批瞬間閃起來。
            if (detail > 0.5) {
                float body = side * open * smoothstep(0.03, 0.2, s) * (1.0 - smoothstep(0.55, 1.0, s / u.inner.z)) * (0.25 + 0.75 * fall);
                float2 grid = float2(s * 13.0 - time * 0.9, t * 14.0 * (0.5 + s));
                float2 cell = floor(grid), local = fract(grid) - 0.5;
                float2 rnd = hash22(cell + 3.7);
                float2 off = (local - (rnd - 0.5) * 0.6) / float2(13.0, 14.0 * (0.5 + s) / (r * span));
                float size = max(0.0014 + 0.0016 * rnd.x * rnd.y, 0.6 * pixel);
                float dot2 = dot(off, off) / (size * size);
                float pick = hash21(cell + 19.1), lit = 0.20 * smoothstep(0.70, 1.0, pick) * (0.25 + level);
                for (int i = 0; i < 6; i++) {
                    float4 h = audio.snaps[i];
                    if (h.y <= 0 || h.x > 0.35) continue;
                    lit += h.y * amount * 2.6 * exp(-h.x / 0.07) * step(0.80 - 0.12 * h.y, fract(pick * 7.31 + h.w));
                }
                c += mix(hue, u.white.rgb, 0.18) * body * lit * (exp(-dot2) + 0.10 * exp(-dot2 / 9.0));
            }
        }

        if (staged && u.stage.y > 0) {
            // 往視窗兩側慢慢淡出，彩虹不會被切成一條直線。
            float rim = smoothstep(0.0, 0.13, min(in.uv.x, 1.0 - in.uv.x)) * smoothstep(0.0, 0.10, min(in.uv.y, 1.0 - in.uv.y));
            c += prism_blades(p, pixel, audio, u, rays) * open * rim;
        }

        // MARK: 桌面：接觸陰影與焦散
        float drop = u.inner.w - p.y;
        if (drop > -0.12 && abs(p.x) < 1.1) {
            float2 e = float2((p.x - 0.03) / 0.44, (p.y - u.inner.w - 0.012) / 0.040);
            shade += 0.42 * exp(-dot(e, e) * 1.1) * (staged ? 1 - 0.75 * u.turn.w : 1.0);
            if (drop > -0.06) {
                float depth = drop / 0.17;
                float reach = exp(-pow((p.x - 0.10) / (0.27 + 0.14 * depth), 2.0)) * smoothstep(-0.33, 0.25, depth) * pow(saturate(1.0 - depth), 2.0);
                float ridges = prism_caustic(float2((p.x - 0.1 * depth) * 17.0 / (1.0 + depth), depth * 5.5), time);
                PrismRay ray = prism_ray(rays, saturate(0.5 + (p.x - 0.08) * 1.3));
                float power = 0.10 + 0.22 * u.drive.z + 1.5 * u.drive.x;
                if (staged) power = power * (1 - 0.6 * u.stage.x) + 1.1 * u.stage.y;
                c += mix(ray.color.rgb, u.white.rgb, 0.15) * reach * power * (0.40 + 0.75 * ridges);
            }
        }
        if (staged && u.stage.y > 0) c += prism_sparkle(p, drop, audio, u, rays);
        return float4(min(max(c, 0.0), 24.0), saturate(shade));
    }

    fragment float4 prism_light(FullscreenOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]], constant PrismU &u [[buffer(1)]],
                                constant PrismRay *rays [[buffer(2)]], constant float4 *planes [[buffer(3)]]) {
        return light_color<false>(in, audio, u, rays, planes);
    }
    fragment float4 prism_light_staged(FullscreenOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]], constant PrismU &u [[buffer(1)]],
                                       constant PrismRay *rays [[buffer(2)]], constant float4 *planes [[buffer(3)]]) {
        return light_color<true>(in, audio, u, rays, planes);
    }
    """
}
