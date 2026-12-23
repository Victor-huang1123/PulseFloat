/// 磁流體的 MSL（自動接在 `GPUShaders.common` 後面）。
///
/// 1. `ferro_field`：俯視的高度場（高度、斜率、尖端亮點），尖刺只在這裡算一次，之後的步進都是貼圖取樣。
/// 2. `ferro_bound`：粗網格的鄰域最高點，光線在它上方可以大步前進。
/// 3. `ferro_scene_*`：ray marching＋黑色鏡面的打光。4. `ferro_resolve`：降採樣，疊上背光、接觸陰影與光暈。
enum FerroShaders {
    static let source = GPUShader(geometry + shading + FerroCrownShader.source + resolve)

    private static let geometry = """
    struct FerroUniforms {
        float4 frame;     // 每單位像素數、晶格壓縮、最高點、收縮（大鼓把液體往中央拉）
        float4 lattice;   // 間距、原點 x、原點 z、影響半徑
        float4 pool;      // 半軸 a、b、彎月面厚度、寬度
        float4 grid;      // 欄、列、曝光、虹彩
        float4 lights;    // 燈位漂移 x、y、背光強度、光暈強度
        float4 low, mid, high, key; // 線性燈光色
        float4 scene;     // 爆點與張力：中央隆起、同心駐波、王冠最高點、長刺數；平常全是 0
        float4 drape;     // 背光往上伸展；平常是 0
    };
    struct FerroSite { float4 body, tip; };

    constant float2 FIELD_HALF = float2(1.34, 0.70);
    inline float2 field_uv(float2 p) { return p / (2 * FIELD_HALF) + 0.5; }

    // 到池邊的近似距離（內部為正）與朝內的方向；與 Swift 的 FerroField.depth 相同。
    inline float3 ferro_edge(float2 p, float2 radii) {
        float2 q = p / radii;
        float r = max(length(q), 1e-4), angle = atan2(q.y, q.x);
        float outline = 1 + 0.045 * sin(2 * angle + 0.7) + 0.030 * sin(3 * angle + 2.1) + 0.016 * sin(5 * angle + 4.0);
        float2 g = q / radii;
        return float3((outline - r) * r / max(length(g), 1e-4), -g / max(length(g), 1e-4));
    }

    fragment float4 ferro_field(FullscreenOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]], constant FerroUniforms &u [[buffer(1)]],
                                device const FerroSite *sites [[buffer(2)]]) {
        float2 p = (in.uv - 0.5) * 2 * FIELD_HALF;
        float3 edge = ferro_edge(p, u.pool.xy * (1 - 0.022 * u.frame.w));
        if (edge.x < -0.03) return float4(-0.06, 0, 0, 0);
        // 彎月面：邊緣圓弧，往內接到平坦的液面。
        float t = saturate(edge.x / u.pool.w), k = 1 - t;
        float body = pow(max(1 - k * k * k, 0.0), 0.7);
        float h = edge.x > 0 ? u.pool.z * body : edge.x * 4;
        float2 slope = edge.yz * min(2.1 * u.pool.z / u.pool.w * k * k / pow(max(body, 0.02), 0.43), 5.0);
        float inside = smoothstep(0.02, 0.14, edge.x), glint = 0;

        float2 q = p * u.frame.y;
        float s = u.lattice.x, pitch = s * 0.866025, reach = u.lattice.w;
        int row = int(round((q.y - u.lattice.z) / pitch));
        for (int j = row - 1; j <= row + 1; j++) {
            if (j < 0 || j >= int(u.grid.y)) continue;
            int column = int(round((q.x - u.lattice.y - (j & 1) * s * 0.5) / s));
            for (int i = column - 1; i <= column + 1; i++) {
                if (i < 0 || i >= int(u.grid.x)) continue;
                FerroSite site = sites[j * int(u.grid.x) + i];
                float2 d = q - site.body.xy;
                float r2 = dot(d, d), w = 1 - r2 / (reach * reach);
                if (w <= 0 || (site.body.z == 0 && site.tip.y == 0)) continue;
                float soft = sqrt(r2 + site.tip.x * site.tip.x);
                float peak = exp(-(soft - site.tip.x) * site.body.w);
                h += site.body.z * peak * w * w;
                slope += site.body.z * peak * w * (-w * site.body.w / soft - 4 / (reach * reach)) * d;
                glint += site.tip.y * exp(-r2 * 14000);
            }
        }
        // 液面本來就微微隆起、緩慢起伏，燈箱的倒影才有液體的弧度。
        float2 dome = p / u.pool.xy;
        h += inside * 0.03 * (1 - dot(dome, dome));
        slope -= inside * 0.06 * dome / u.pool.xy;
        if (u.scene.x > 0) {
            // 張力：液面繃緊、中央隆起，表面只剩細密的同心駐波。
            float bulge = u.scene.x * exp(-3.2 * dot(dome, dome)) * inside, far = length(dome);
            h += bulge;
            slope -= bulge * 6.4 * dome / u.pool.xy;
            slope += inside * u.scene.y * sin(far * 46) * smoothstep(0.05, 0.3, far) * dome / max(far, 0.05) / u.pool.xy;
        }
        float phase = u.lights.x * 6;
        slope += inside * 0.022 * float2(sin(p.x * 4.1 + p.y * 3.0 + phase), cos(p.x * 2.3 - p.y * 5.0 - phase));
        // 大鼓的波前在鏡面上推出一圈漣漪。
        float r = length(p * float2(1, 1.25)), crest = 0;
        float calm = exp(-4.0 * dot(slope, slope));
        for (int i = 0; i < 6; i++) {
            float4 kick = audio.kicks[i];
            if (kick.y <= 0) continue;
            float x = (r - 0.24 - kick.x * 1.9) * 26;
            float fade = kick.y * kick.y * exp(-kick.x * 3.6) * smoothstep(1.5, 1.0, kick.x) * exp(-x * x * 0.09) * inside * min(audio.clock.w, 1.3);
            h += 0.006 * fade * cos(x);
            // 波峰接住燈光：一道細弧掃過前景的鏡面（只在平坦處，不染到尖刺）。
            crest += fade * exp(-kick.x * 2.5) * pow(max(cos(clamp(x, -1.5, 1.5)), 0.0), 12.0) * smoothstep(0.02, 0.10, edge.x);
            slope += -0.006 * 26 * fade * sin(x) * p * float2(1, 1.5625) / max(r, 0.05);
        }
        return float4(h, slope, glint + 0.26 * crest * calm);
    }

    // x：半徑約 0.03 內的最高點；y：包含附近九根尖刺的最高點（半徑約 0.1）。針尖比取樣間距細，所以直接到每根的中心取高度。
    fragment float4 ferro_bound(FullscreenOut in [[stage_in]], constant FerroUniforms &u [[buffer(1)]], device const FerroSite *sites [[buffer(2)]],
                                texture2d<float> field [[texture(0)]]) {
        float2 p = (in.uv - 0.5) * 2 * FIELD_HALF, cell = 1.0 / float2(168, 88);
        float close = -0.06;
        for (int j = -4; j <= 4; j++)
            for (int i = -4; i <= 4; i++) close = max(close, field.sample(linearClamp, in.uv + cell * float2(i, j) * 0.5).x);
        float wide = close;
        float2 q = p * u.frame.y;
        float s = u.lattice.x;
        int row = int(round((q.y - u.lattice.z) / (s * 0.866025)));
        for (int j = max(row - 1, 0); j <= min(row + 1, int(u.grid.y) - 1); j++) {
            int column = int(round((q.x - u.lattice.y - (j & 1) * s * 0.5) / s));
            for (int i = max(column - 1, 0); i <= min(column + 1, int(u.grid.x) - 1); i++) {
                float2 at = sites[j * int(u.grid.x) + i].body.xy / u.frame.y;
                float top = field.sample(linearClamp, field_uv(at)).x + 0.004;
                wide = max(wide, top);
                if (length(at - p) < 0.045) close = max(close, top);
            }
        }
        return float4(close, wide, 0, 0);
    }
    """

    private static let shading = """

    struct FerroHit { bool hit; float3 at; float4 surface; };

    // 高度場步進：鄰域上界以上大步走，靠近表面時依離面高度縮短，跨過表面後二分法修正。
    template <int STEPS, int REFINE, int GRAIN>
    inline FerroHit ferro_march(float3 ro, float3 rd, float t, float limit, texture2d<float> field, texture2d<float> bound) {
        FerroHit result;
        result.hit = false;
        float last = t;
        for (int i = 0; i < STEPS; i++) {
            float3 p = ro + rd * t;
            if (t > limit || (rd.y < 0 && p.y < -0.005)) break;
            float2 uv = field_uv(p.xz);
            float2 top = bound.sample(linearClamp, uv).xy;
            if (p.y > top.y) { last = t; t += 0.085; continue; }
            if (p.y > top.x) { last = t; t += 0.028; continue; }
            float gap = p.y - field.sample(linearClamp, uv, level(0)).x;
            if (gap < 0) {
                float a = last, b = t;
                for (int k = 0; k < REFINE; k++) {
                    float m = 0.5 * (a + b);
                    float3 q = ro + rd * m;
                    if (q.y < field.sample(linearClamp, field_uv(q.xz), level(0)).x) b = m; else a = m;
                }
                result.at = ro + rd * b;
                result.surface = field.sample(linearClamp, field_uv(result.at.xz), level(0));
                result.hit = result.at.y > 0.001;
                break;
            }
            last = t;
            t += clamp(gap * 0.2, 0.0022 * GRAIN, min(0.009 * GRAIN, 0.03));
        }
        return result;
    }

    inline float ferro_box(float2 p, float2 center, float2 half_size, float soft) {
        float2 d = half_size - abs(p - center);
        return smoothstep(-soft, soft, d.x) * smoothstep(-soft, soft, d.y);
    }

    // 攝影棚：背後兩片柔光箱與低處的輪廓光、頭頂的主燈、左右兩道側燈、前方微弱的地板反光。燈有實際位置，反射才會沿側面滑動。
    inline float3 ferro_studio(float3 p, float3 rd, constant FerroUniforms &u) {
        // 朝下的反射看到的是池面映出的燈，較暗。
        float dim = rd.y < 0 ? 0.5 : 1.0;
        rd.y = abs(rd.y) + 1e-4;
        float3 light = mix(u.mid.rgb, u.low.rgb, 0.4) * 0.012;
        float2 sway = u.lights.xy;
        if (rd.z < -0.02) {
            float t = (-3.0 - p.z) / rd.z;
            float2 q = p.xy + rd.xy * t - float2(sway.x, 0);
            float3 hue = q.x < 0 ? mix(u.mid.rgb, u.low.rgb, saturate(-q.x / 1.6)) : mix(u.mid.rgb, u.high.rgb, saturate(q.x / 1.6));
            // 斜切的柔光箱：靠近後緣最亮，往前景漸暗。
            float2 cut = float2(q.x + 0.55 * (q.y - 1.3), q.y);
            float grade = smoothstep(1.80, 1.08, q.y);
            light += hue * (ferro_box(cut, float2(-0.62, 1.42), float2(0.98, 0.36), 0.05) + ferro_box(cut, float2(1.12, 1.42), float2(0.50, 0.36), 0.05)) * 8.5 * grade * grade;
            light += hue * exp(-pow((q.y - 1.72) / 0.30, 2)) * exp(-pow(q.x / 1.5, 2)) * 1.5;
            light += (hue + 0.12) * ferro_box(q, float2(0.1, 1.0), float2(1.9, 0.010), 0.018) * 9.0;
            light += hue * exp(-pow((q.y - 0.2) / 0.5, 2)) * exp(-q.x * q.x * 0.06) * 3.4 * u.lights.z;
        }
        float t = (2.3 - p.y) / rd.y;
        float2 over = p.xz + rd.xz * t;
        light += u.key.rgb * ferro_box(float2(over.x, 0), float2(-1.35 + sway.x, 0), float2(0.95, 1), 0.5) * exp(-pow((over.y - 2.45) / 0.15, 2)) * 16.0;
        float side = (rd.x < 0 ? -2.5 : 2.5) - p.x;
        t = side / (abs(rd.x) > 1e-3 ? rd.x : 1e-3);
        float2 wall = p.zy + rd.zy * t;
        light += (rd.x < 0 ? u.low.rgb : u.high.rgb) * (ferro_box(wall, float2(0.55, 1.1 + sway.y), float2(0.38, 1.3), 0.30) * 17.0
                                                       + ferro_box(wall, float2(-1.7, 1.0), float2(0.9, 1.3), 0.7) * 1.2) * u.lights.z;
        float along = saturate(p.x / 2.3 + 0.5);
        light += (along < 0.5 ? mix(u.low.rgb, u.mid.rgb, along * 2) : mix(u.mid.rgb, u.high.rgb, along * 2 - 1)) * saturate(rd.z) * smoothstep(0.55, 0.0, rd.y) * 0.8;
        return light * dim;
    }

    inline float3 ferro_normal(float4 surface) { return normalize(float3(-surface.y, 1, -surface.z)); }
    inline float ferro_fresnel(float c) { float k = 1 - saturate(c); float k2 = k * k; return 0.05 + 0.95 * k2 * k2 * k; }

    // 相機：略為俯視的透視；screen 是池子座標的畫面位置。
    inline float3 ferro_ray(float2 pixel, float2 size, constant FerroUniforms &u, thread float3 &ro, thread float2 &screen) {
        const float pitch = 0.37, distance = 3.4;
        screen = (pixel - size * 0.5) / u.frame.x * float2(1, -1) + float2(0, 0.20);
        float3 back = float3(0, sin(pitch), cos(pitch)), up = float3(0, cos(pitch), -sin(pitch));
        ro = back * distance;
        return normalize(float3(screen.x, 0, 0) + up * screen.y - ro);
    }

    // 黑色鏡面的打光：at 是表面上的點，surface.w 是亮點。
    template <bool FINE>
    inline float4 ferro_light(float3 at, float3 n, float4 surface, float3 rd, constant FerroUniforms &u, texture2d<float> field) {
        float facing = -dot(rd, n);
        if (facing < 0.02) { n = normalize(n - rd * (0.02 - facing)); facing = 0.02; }
        float3 r = reflect(rd, n);
        // 凹處比周圍低：用模糊的高度估計尖刺之間的遮蔽。
        float2 uv = field_uv(at.xz);
        float around = field.sample(mipClamp, uv, level(FINE ? 5.0 : 4.0)).x;
        float open = exp(-max(around - at.y, 0.0) * 9.0);

        float3 mirrored = ferro_studio(at, r, u);
        // 側面互相遮住燈光：沿反射方向看模糊的高度場，得到平滑的遮蔽，尖刺之間不會有雜點。
        float clear = 1;
        for (int i = 1; i <= 6; i++) {
            float far = 0.035 * float(i) * (1 + 0.25 * float(i));
            float3 q = at + n * 0.02 + r * far;
            float blurred = field.sample(mipClamp, field_uv(q.xz), level(1.6 + 0.5 * float(i))).x;
            clear = min(clear, (q.y - blurred) / (0.6 * far) + 0.75);
        }
        clear = smoothstep(0.0, 1.0, clear);
        float along = saturate(at.x / 2.3 + 0.5);
        float3 hue = along < 0.5 ? mix(u.low.rgb, u.mid.rgb, along * 2) : mix(u.mid.rgb, u.high.rgb, along * 2 - 1);
        // 被擋住的方向映出鄰近尖刺的微光，前景的鏡面不會死黑。
        mirrored = mix(hue * 0.35 + mirrored * 0.16, mirrored, clear);
        float fresnel = ferro_fresnel(max(facing, 0.19));
        float rise = saturate((at.y - u.pool.z) / 0.34);
        // 尖端的油膜：很淡的虹彩，只染反射光。
        float3 film = 0.5 + 0.5 * cos(TAU * (facing * 1.1 + rise * 0.9 + float3(0.0, 0.33, 0.67)));
        float3 tint = mix(float3(1), film * 1.7, u.grid.w * smoothstep(0.25, 1.0, rise));
        float3 color = mirrored * fresnel * tint * mix(0.25, 1.0, open);
        float rim = 1 - facing;
        color += hue * (0.006 + rise * (0.012 + 0.30 * rim * rim * rim * u.lights.z)) * open;
        color += (hue + 0.30) * surface.w * 2.6;
        // 輪廓最外緣收暗，超取樣後才不會有一圈亮暗相間的點。
        color *= mix(0.30, 1.0, smoothstep(0.05, 0.42, facing));
        color = 1 - exp(-color * u.grid.z);
        return float4(toSRGB(color), 1);
    }

    template <bool FINE>
    inline float4 ferro_shade(float2 pixel, float2 size, constant GPUAudio &audio, constant FerroUniforms &u, texture2d<float> field, texture2d<float> bound) {
        float2 screen;
        float3 ro, rd = ferro_ray(pixel, size, u, ro, screen);
        float start = (u.frame.z + 0.004 - ro.y) / rd.y, end = -ro.y / rd.y + 0.01;
        if (rd.y >= -1e-3 || start < 0) return 0;
        FerroHit hit = FINE ? ferro_march<120, 5, 1>(ro, rd, start, end, field, bound) : ferro_march<60, 5, 2>(ro, rd, start, end, field, bound);
        if (!hit.hit) return 0;
        return ferro_light<FINE>(hit.at, ferro_normal(hit.surface), hit.surface, rd, u, field);
    }

    fragment float4 ferro_scene_high(FullscreenOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]], constant FerroUniforms &u [[buffer(1)]],
                                     texture2d<float> field [[texture(0)]], texture2d<float> bound [[texture(1)]]) {
        return ferro_shade<true>(in.uv * audio.view.xy, audio.view.xy, audio, u, field, bound);
    }
    fragment float4 ferro_scene_low(FullscreenOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]], constant FerroUniforms &u [[buffer(1)]],
                                    texture2d<float> field [[texture(0)]], texture2d<float> bound [[texture(1)]]) {
        return ferro_shade<false>(in.uv * audio.view.xy, audio.view.xy, audio, u, field, bound);
    }
    """

    private static let resolve = """

    fragment float4 ferro_resolve(FullscreenOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]], constant FerroUniforms &u [[buffer(1)]],
                                  texture2d<float> scene [[texture(0)]], texture2d<float> glow [[texture(1)]]) {
        // 場景是超取樣的：取四點平均，範圍略大於一個輸出像素。
        float2 px = 1 / audio.view.xy;
        float4 c = 0;
        for (int i = 0; i < 4; i++) c += scene.sample(linearClamp, in.uv + px * (float2(i & 1, i >> 1) - 0.5) * 0.7) * 0.25;

        float2 p = (in.position.xy - audio.view.xy * 0.5) / u.frame.x * float2(1, -1);
        float2 pt = in.position.xy / audio.view.z, size = audio.view.xy / audio.view.z;
        float mask = edge_mask(pt, size, 26);
        // 接觸陰影：貼著池子下緣的一圈，讓黑色的池子坐在桌面上。
        float3 edge = ferro_edge(float2(p.x, -(p.y + 0.225) / 0.38), u.pool.xy);
        float shade = 0.42 * exp(-pow(max(-edge.x, 0.0) / 0.085, 1.2)) * smoothstep(0.02, -0.12, p.y);
        // 池子後方的有色背光，a 等於最亮的通道，淺色桌布上仍是光。
        float along = saturate(p.x / 2.3 + 0.5);
        float3 hue = toSRGB(along < 0.5 ? mix(u.low.rgb, u.mid.rgb, along * 2) : mix(u.mid.rgb, u.high.rgb, along * 2 - 1));
        float halo = exp(-pow(abs(p.x) / 0.88, 3.0)) * exp(-pow((p.y + 0.06) / (p.y > -0.06 ? 0.25 : 0.16), 2)) * u.lights.w;
        if (u.drape.x > 0) {
            // 王冠背後升起的光：拱形，上緣與兩側在視窗邊緣之前就散掉。
            float2 arch = float2(p.x / 1.02, (p.y + 0.10) / (p.y > -0.10 ? 0.50 : 0.18));
            halo = mix(halo, u.lights.w * 1.05 * exp(-1.8 * dot(arch, arch)), u.drape.x);
        }
        float4 behind = float4(hue * halo, max(max(hue.r, hue.g), hue.b) * halo);
        behind = behind + float4(0, 0, 0, shade) * (1 - behind.a);
        c += behind * (1 - c.a);
        float3 bloom = 1 - exp(-glow.sample(linearClamp, in.uv).rgb * 0.5);
        float veil = max(bloom.r, max(bloom.g, bloom.b));
        c = float4(c.rgb * (1 - veil * 0.5) + bloom, c.a + (1 - c.a) * veil);
        return dither(saturate(c) * mask, in.position.xy);
    }
    """
}
