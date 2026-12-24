/// 雲：一次性的 3D 雜訊，與半解析度的光線步進。
extension StormShaders {
    static let cloud = """
    // MARK: 雜訊
    // 可以無縫重複的 Worley：1 在特徵點（雲朵鼓起處），往縫隙變暗。
    inline float storm_worley(float3 p, int cells) {
        float3 q = p * cells;
        int3 base = int3(floor(q));
        float best = 1.0;
        for (int z = -1; z <= 1; z++) for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
            int3 c = base + int3(x, y, z);
            float3 w = float3((c + cells) % cells) + float(cells) * 7.0;
            float3 at = float3(c) + float3(hash31f(w), hash31f(w + 19.7), hash31f(w + 43.1));
            float3 d = q - at;
            best = min(best, dot(d, d));
        }
        return 1.0 - sqrt(best);
    }
    // R 大朵（4、8、16 格）、G 細節（8、16、24 格）。
    kernel void storm_noise(texture3d<float, access::write> out [[texture(0)]], uint3 id [[thread_position_in_grid]]) {
        float3 p = (float3(id) + 0.5) / float3(out.get_width());
        float a = storm_worley(p, 4), b = storm_worley(p + 0.37, 8), c = storm_worley(p + 0.71, 16), d = storm_worley(p + 0.13, 24);
        out.write(float4(a * 0.60 + b * 0.28 + c * 0.12, b * 0.45 + c * 0.35 + d * 0.20, 0, 1), id);
    }

    // MARK: 形狀
    struct StormPuff { float3 at; float3 radius; };
    constant StormPuff storm_puffs[10] = {
        { float3(-0.26, 0.62,  0.00), float3(0.34, 0.185, 0.30) },   // 主塔
        { float3(-0.20, 0.755, -0.02), float3(0.22, 0.110, 0.22) },   // 塔頂
        { float3( 0.00, 0.52,  0.00), float3(1.08, 0.120, 0.34) },   // 雲身
        { float3( 0.40, 0.58,  0.02), float3(0.30, 0.150, 0.27) },   // 右塔
        { float3( 0.47, 0.67, -0.05), float3(0.17, 0.090, 0.18) },
        { float3(-0.72, 0.57,  0.02), float3(0.27, 0.125, 0.24) },   // 左肩
        { float3( 0.84, 0.55,  0.00), float3(0.24, 0.100, 0.22) },   // 右肩
        { float3(-0.02, 0.55,  0.26), float3(0.27, 0.100, 0.13) },   // 前緣的小朵
        { float3(-0.52, 0.52,  0.24), float3(0.20, 0.080, 0.12) },
        { float3( 0.60, 0.52,  0.24), float3(0.24, 0.080, 0.12) }
    };
    struct StormAir {
        float body;       // 光滑外形的深度（正值在雲內）
        float d;          // 加上雲朵起伏之後
        float grain;      // 細節雜訊
    };
    inline float storm_body(float3 p, float lift, constant StormUniforms &u) {
        float e = -1.0;
        float low = u.levels.x - 0.42;
        for (int i = 0; i < 10; i++) {
            float3 r = storm_puffs[i].radius;
            r.y *= 1.0 + lift;
            float3 q = p - storm_puffs[i].at - float3(0, low + lift * r.y * 0.6, 0);
            float k = length(q / r);
            e = -smin(-e, -(1.0 - k) * min(r.y, r.z), 0.05);
        }
        return e;
    }
    constant float3 storm_eye = float3(0, 0.27, 2.6);
    // 到洞壁的距離（負的在洞裡）：洞沿著視線打穿整朵雲，往後略為收窄才看得到裡面的壁。
    inline float storm_gap(float3 p, constant StormUniforms &u) {
        float2 seen = storm_eye.xy + (p.xy - storm_eye.xy) * storm_eye.z / (storm_eye.z - p.z);
        return length(seen - u.hole.xy) - u.hole.z * (1.0 + 0.55 * p.z);
    }
    // 震波把空氣往外推；雲跟著形變。
    inline float3 storm_push(float3 p, constant StormUniforms &u) {
        if (u.shock.y <= 0) return p;
        float2 r = p.xy - u.hole.xy;
        float l = length(r) + 1e-4, w = (l - u.shock.x) / 0.10;
        p.xy -= r / l * u.shock.y * exp(-w * w);
        return p;
    }
    // T：滑鼠正在撥雲（見 `StormTouchShaders`）；沒有人碰的版本和原本逐字相同。
    template <bool T>
    inline StormAir storm_air(float3 p, float lift, bool fine, constant StormUniforms &u, constant StormLight *lights, texture3d<float> noise,
                              StormRift rift) {
        p = storm_push(p, u);
        if (T) p.xy -= rift.drag;
        StormAir air;
        air.grain = 0.5;
        float swell = 0;
        int n = int(u.mood.w);
        for (int i = 0; i < n; i++) {
            float3 q = (p - lights[i].place.xyz) / 0.20;
            swell += lights[i].life.w * exp(-dot(q, q));
        }
        float gap = storm_gap(p, u);
        if (u.hole.z > 0) {
            // 被推開的雲堆在洞口四周，洞才有一圈完整、厚實的壁。
            float wall = (gap - 0.055) / 0.075;
            swell += u.hole.z * 0.42 * exp(-wall * wall);
        }
        if (T) swell += rift.pile;
        air.body = storm_body(p, lift, u) + swell;
        if (air.body < -0.14) { air.d = air.body + 0.06; return air; }
        // 轉一個角度取樣，雜訊貼圖的重複才不會沿著雲底排成一列。
        const float3x3 turn = float3x3(float3(0.80, 0.36, -0.48), float3(-0.48, 0.86, -0.16), float3(0.36, 0.36, 0.86));
        float3 at = turn * p;
        float big = noise.sample(linearRepeat, at * 1.75 + float3(u.phase.x, -u.phase.y, u.phase.y)).r;
        float d = air.body + (big - 0.52) * 0.21;
        if (fine) {
            float small = noise.sample(linearRepeat, at * 3.7 + float3(0.31 + u.phase.x * 2.0, -u.phase.y * 3.0, 0.17)).g;
            d += (small - 0.50) * 0.062;
            air.grain = small;
        }
        // 雲底是平的，只留一點起伏。
        float under = p.y - u.levels.x + (big - 0.5) * 0.045;
        d = smin(d, under * 0.8, 0.03);
        if (u.hole.z > 0) {
            d = smin(d, gap + (big - 0.55) * 0.085, 0.03);
        }
        // 往後略為收窄，看得到裂縫裡面的壁；邊緣順著雲朵撕開。
        if (T) d = smin(d, rift.gap - 0.30 * min(p.z, 0.0) + (big - 0.52) * 0.46, 0.03);
        air.d = d;
        return air;
    }

    // MARK: 步進
    template <bool T>
    inline float4 storm_march(FullscreenOut in, constant StormUniforms &u, constant StormLight *lights, texture3d<float> noise, StormRift rift) {
        float2 q = float2((in.uv.x - 0.5) * u.view.x, 1.0 - in.uv.y);
        if (q.y < u.levels.x - 0.10) return 0;
        float3 dir = normalize(float3(q, 0) - storm_eye);
        // x 依視窗寬高比伸縮，雲永遠鋪滿寬度。
        float3 squeeze = float3(1.0 / u.view.y, 1, 1);
        float lift = storm_lift(u, q.x) * 0.36;
        float3 glowTint = storm_tint(u, q.x);
        glowTint = mix(glowTint, glowTint * glowTint, 0.55);
        const float near = 0.44, far = -0.36;
        float t = (near - storm_eye.z) / dir.z, last = (far - storm_eye.z) / dir.z;
        int steps = int(u.mood.z);
        float fine = 0.75 / float(steps);
        t += hash21(in.position.xy) * fine;
        const float3 sun = normalize(float3(-0.62, 0.70, 0.22));
        // 有音樂時月光退到背後，雲裡的光才是主角。
        float3 moon = u.moon.rgb * mix(0.86, 0.40, u.levels.z) * (1.0 - 0.6 * u.mood.x), sum = 0;
        float through = 1;
        int lit = int(u.mood.w);
        for (int i = 0; i < steps && t < last; i++) {
            float3 p = (storm_eye + dir * t) * squeeze;
            StormAir air = storm_air<T>(p, lift, true, u, lights, noise, rift);
            if (air.d <= 0) { t += max(fine * 0.8, -air.d * 0.75); continue; }
            // 雲頂紮實、邊緣與兩端鬆散。
            float loose = smoothstep(0.70, 1.15, abs(p.x));
            float density = smoothstep(0.0, mix(0.016, 0.075, loose), air.d) * mix(95.0, 28.0, loose);
            float a = 1.0 - exp(-density * fine);
            // 往月亮的方向走三步：近的刻出每一朵的明暗，遠的是整座塔的影子。
            float shadow = max(0.0, storm_air<T>(p + sun * 0.030, lift, false, u, lights, noise, storm_toward<T>(rift, sun.xy * 0.030)).d + 0.012) * 17.0;
            shadow += max(0.0, storm_air<T>(p + sun * 0.085, lift, false, u, lights, noise, storm_toward<T>(rift, sun.xy * 0.085)).d) * 13.0;
            shadow += max(0.0, storm_air<T>(p + sun * 0.20, lift, false, u, lights, noise, storm_toward<T>(rift, sun.xy * 0.20)).d) * 9.0;
            float direct = exp(-shadow);
            // 光滑外形在縫隙處較深：那裡比較暗，也比較看得到裡面的光。
            float deep = saturate(air.body * 11.0 + 0.35);
            float high = saturate((p.y - u.levels.x) / 0.42);
            float3 c = u.shade.rgb * (0.60 + 0.95 * high) * (1.0 - 0.60 * deep);
            // 安靜時雲底映著一點地面的微光，才不會融進深色桌布。
            c += u.shade.rgb * (1.0 - u.levels.z) * (1.0 - deep) * (1.0 - high) * 0.45;
            c += moon * direct * (0.06 + 0.94 * smoothstep(0.0, 0.55, high));
            // 頻譜的光柱：由雲底往上亮到這一段的高度，左右邊界跟著雲朵參差。
            float level = storm_band(u, q.x + (air.grain - 0.5) * 0.14);
            float column = u.levels.x + 0.06 + level * 0.50;
            float reach = 1.0 - smoothstep(column - 0.13, column + 0.09, p.y);
            c += glowTint * (pow(level, 1.8) * 1.50 + level * 0.12) * reach * (0.05 + 0.95 * deep * deep * deep) * (1.0 - 0.5 * u.mood.x);
            for (int k = 0; k < lit; k++) {
                float3 to = (p - lights[k].place.xyz) / lights[k].place.w;
                float r2 = dot(to, to);
                c += lights[k].color.rgb * exp(-r2 * 1.8) / (0.35 + r2) * (0.22 + 0.78 * deep);
            }
            if (u.hole.w > 0) {
                float gap = storm_gap(p, u);
                c += (u.moon.rgb * 0.75 + glowTint * 0.25) * u.hole.w * smoothstep(0.30, 0.68, air.grain) * (1.05 * exp(-max(0.0, gap) * 48.0) + 0.10 * exp(-max(0.0, gap) * 9.0) * deep);
            }
            if (T) {
                // 月光從背後照進來，裂縫的邊緣鑲著一圈銀。
                float rim = exp(-max(0.0, air.d) * 34.0) * smoothstep(0.32, 0.62, air.grain) * (0.35 + 0.65 * smoothstep(-0.30, 0.30, -p.z));
                c += (u.moon.rgb * 0.8 + glowTint * 0.2) * rift.silver * (rim * 1.25 + 0.10 * (1.0 - deep));
            }
            sum += through * a * c;
            through *= 1.0 - a;
            if (through < 0.02) { through = 0; break; }
            t += fine;
        }
        return float4(sum, 1.0 - through);
    }
    fragment float4 storm_cloud(FullscreenOut in [[stage_in]], constant StormUniforms &u [[buffer(0)]],
                                constant StormLight *lights [[buffer(1)]], texture3d<float> noise [[texture(0)]]) {
        return storm_march<false>(in, u, lights, noise, StormRift());
    }
    fragment float4 storm_cloud_touch(FullscreenOut in [[stage_in]], constant StormUniforms &u [[buffer(0)]],
                                      constant StormLight *lights [[buffer(1)]], constant StormTouchUniforms &touch [[buffer(3)]],
                                      constant float4 *vapour [[buffer(4)]], texture3d<float> noise [[texture(0)]]) {
        return storm_march<true>(in, u, lights, noise, storm_rift(in.uv, u, touch, vapour));
    }

    """
}
