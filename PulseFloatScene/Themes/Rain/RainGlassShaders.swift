/// 玻璃最後的合成：窗外的燈、霧、水珠、水滴、波前與水幕。
enum RainGlassShaders {
    static let text = """
    // 水幕下緣：與 RainMotion.edge 相同，再加上不整齊的水舌。
    inline float sheet_edge(float x, float age, float seed) {
        float y = 0.13 + 1.35 * pow(max(age, 0.0) / 0.27, 1.25);
        return y + 0.13 * (vnoise(float2(x * 3.3, seed * 31.0)) - 0.35) + 0.045 * (vnoise(float2(x * 13.0, seed * 17.0 + age * 5.0)) - 0.5);
    }

    // 樣板參數 T：滑鼠碰過的玻璃。平常編譯成沒有手指的版本，和沒有這個功能時逐位元相同。
    template <bool T>
    inline float4 glass(float2 uv, float2 position, constant GPUAudio &audio, constant RainUniforms &u,
                        texture2d<float> view, texture2d<float> city, texture2d<float> water, texture2d<float> wipe, texture2d<float> mist, bool fine,
                        constant RainTouched *touched, texture2d<float> stroke) {
        float A = u.stage.x, focus = u.stage.y, haze = u.stage.z, wash = u.stage.w;
        float2 p = float2(uv.x * A, uv.y), toUV = float2(1 / A, 1);

        // 大鼓：低音震動玻璃，圓形波前掃過整面。
        float2 push = float2(0);
        float ring = 0;
        for (int i = 0; i < 6; i++) {
            float4 k = audio.kicks[i];
            if (k.y <= 0 || k.x > 0.9) continue;
            float2 o = p - float2(A * (0.5 + (k.w - 0.5) * 0.34), 0.80);
            float L = length(o), width = 0.055 + 0.10 * k.x;
            float z = (L - \(RainDrops.frontStart) - \(RainDrops.frontSpeed) * k.x) / width;
            float g = exp(-z * z) * k.y * k.y * audio.clock.w * exp(-k.x / 0.34);
            push -= o / max(L, 1e-3) * z * g * 0.075 * (1 - 0.7 * focus);
            ring += g;
        }

        if (T) { ring += rain_rings(p, *touched, push); }

        // 爆點：水幕。
        float above = 0, lip = 0, film = 0;
        float2 flow = float2(0);
        if (wash >= 0) {
            float edge = sheet_edge(p.x, wash, audio.drop.w);
            above = smoothstep(edge + 0.004, edge - 0.004, p.y);
            float under = (edge - p.y) / 0.085;
            lip = above * exp(-under * under);
            film = above * exp(-max(0.0, wash - 0.02) / 0.42);
            float2 q = float2(p.x * 11.0, p.y * 1.6 - wash * 5.0);
            float e = 0.12;
            float n = fbm(q, 2);
            flow = float2(fbm(q + float2(e, 0), 2) - n, fbm(q + float2(0, e), 2) - n) / e;
            push += flow * float2(0.055, 0.03) * film + float2(0, -0.16 * lip);
        }
        float2 at = uv + push * toUV;
        if (T) { at += touched->drift.xy * toUV; }

        // 霧：痕跡擦掉它；水幕帶走全部，再由四周爬回來。
        float clear = wipe.sample(linearClamp, uv + push * toUV * 0.5).r * (1 - 0.75 * haze);
        float fog = 1 - clear;
        if (wash >= 0) {
            float border = min(min(p.x, A - p.x) * 0.55, min(p.y, 1 - p.y));
            border += (vnoise(p * 6.0) - 0.5) * 0.16;
            float back = saturate((u.light.w * 1.02 - border) / 0.38);
            fog *= mix(1.0, back * back * (3 - 2 * back), above);
        }

        Wiped wiped = { 0, 0, float2(0), 0, 0 };
        float loud = 1 - u.light.z;
        float breath = 0;
        if (T) {
            wiped = rain_wiped(uv + push * toUV * 0.4, p, stroke, audio.view.y, *touched);
            breath = rain_prints(p + push * 0.4, *touched, wiped.open);
            // 張力的濃霧擦不太開；剛被水幕洗過的玻璃沒有霧可以擦，等霧爬回來才看得到痕跡。
            float veil = (1 - 0.55 * haze) * (wash >= 0 ? saturate(fog / max(1 - clear, 0.01)) : 1.0);
            wiped.open *= veil;
            wiped.ridge *= veil;
            wiped.halo *= veil;
            breath *= veil;
            // 雨痕也蒙上同一圈霧：音樂響時滿窗都是雨痕，光斑會從那裡透出來。
            fog = max(fog, wiped.halo * loud) * (1 - wiped.open);
        }

        float H = float(view.get_height());
        float base = max(0.0, log2(H / 310.0));
        float3 sharp = view.sample(mipClamp, at, level(0)).rgb;
        float3 soft = view.sample(mipClamp, at, level(base + 2.6)).rgb;
        float3 wide = view.sample(mipClamp, at, level(base + 5.2)).rgb;
        // 霧面散射：光斑還在，但暈開、蓋上一層帶色的乳白；沒有光的地方仍然是暗的。
        float3 milk = mix(sharp, soft, 0.50) * 0.72 + wide * 0.27 + u.night.rgb * 0.7;
        if (haze > 0) {
            // 張力：霧濃到只剩一團一團的光。
            float3 drowned = view.sample(mipClamp, at, level(base + 4.2)).rgb;
            milk = mix(milk, drowned * 0.42 + wide * 0.62 + (audio.color[1].rgb * 0.6 + u.warm.rgb * 0.4) * 0.022, haze * 0.92);
        }
        // 手的溫度呵出來的霧比較白。音樂正響時滿窗都是光斑：痕跡四周蓋上一層均勻的乳白，光斑化開，擦亮的地方才跳得出來。
        float white = T ? max(breath, wiped.halo * mix(0.30, 0.95, loud)) : 0.0;
        if (T && white > 0) {
            float3 cloud = view.sample(mipClamp, at, level(base + 4.3)).rgb;
            cloud = cloud * 0.50 + wide * 0.70 + luma(wide) * 0.75 + 0.030;
            float3 near = mix(soft * 0.62 + wide * 0.62 + luma(wide) * 0.35 + 0.012, cloud, loud);
            milk = mix(milk, near, white);
        }
        float3 lit = mix(sharp * 1.12, milk, fog);
        if (T && wiped.open > 0) {
            // 擦乾淨的地方看得見對焦的街道：暗部壓深，窗光與街燈才亮得起來；殘留的水膜讓它微微扭曲。
            float2 clean = (at - ZOOM_CENTRE) * (1 - 0.035 * focus) + ZOOM_CENTRE + wiped.film * float2(0.0015, 0.0035) * toUV;
            float3 street = city.sample(mipClamp, clean, level(0)).rgb;
            street = street * street / (street + mix(0.022, 0.16, loud)) * mix(3.3, 13.0, loud) + (soft * 0.08 + wide * 0.09) * (1 - loud);
            float3 flare = city.sample(mipClamp, clean, level(2.6)).rgb;
            street += loud * flare * flare / (flare + 0.25) * 0.9;
            // 每一柱窗光的亮度跟著自己的頻段：擦開的一小條裡也讀得出頻譜。
            int column = clamp(int(clean.x * COLUMNS), 0, int(COLUMNS) - 1);
            float level = u.levels[column / 4][column % 4];
            street *= mix(1.0, 0.35 + 1.25 * level * level, loud);
            lit = mix(lit, street * (1 + 0.30 * wiped.film), wiped.open);
        }

        // 細小的水珠：每一顆都把附近的燈倒過來。
        float4 m = mist.sample(linearClamp, uv);
        float2 bead = m.xy * 2 - 1;
        float dry = smoothstep(0.25, 0.8, fog);
        if (T) { dry *= 1 - breath; }
        float cover = m.z * dry * (1 - 0.45 * haze) * step(110.0, audio.view.y);
        float3 inside = view.sample(mipClamp, at - bead * float2(0.055, 0.075) * toUV, level(base + 1.6)).rgb;
        float shade = 0.55 + 0.75 * smoothstep(0.9, -0.7, bead.y);
        shade *= 1 - 0.55 * smoothstep(0.6, 1.05, length(bead));
        lit = mix(lit, (inside * 1.25 + wide * 0.22) * shade, cover * 0.80);
        // hi-hat：受光的水珠閃一下。
        float twinkle = step(0.90 - 0.10 * audio.beat.w, m.w) * audio.beat.w * audio.clock.w;
        lit += cover * twinkle * smoothstep(0.75, 0.1, length(bead - float2(-0.2, -0.3))) * (inside * 1.5 + wide * 1.2);

        if (T && wiped.ridge > 0) {
            // 水脊像一條細長的透鏡：把附近的燈倒過來，上緣亮、下緣暗。
            float3 bent = view.sample(mipClamp, at - wiped.slope * float2(0.06, 0.085) * toUV, level(base + 1.2)).rgb;
            float lift = 0.50 + 0.85 * smoothstep(0.7, -0.8, wiped.slope.y);
            lit = mix(lit, (bent * 1.35 + wide * 0.30 + soft * 0.12) * lift, wiped.ridge * 0.88);
            // 飽滿的地方上緣有一點反光。
            float2 glint = (wiped.slope - float2(-0.10, -0.50)) / float2(0.45, 0.24);
            lit += wiped.ridge * exp(-dot(glint, glint)) * (wide * 4.5 + luma(wide) * 5.0 + 0.10);
        }

        // 大水滴：厚的透鏡，裡面是對焦、上下顛倒的街道。
        float4 w = water.sample(linearClamp, uv + push * toUV * 0.4);
        if (fine) {
            float shadow = water.sample(linearClamp, uv - float2(0.0025, 0.013) * toUV).a;
            lit *= 1 - 0.38 * shadow * (1 - w.a);
        }
        if (w.a > 0.004) {
            float2 q = w.xy / w.a;
            float r = w.z / w.a, d = min(length(q), 1.0);
            float2 centre = p - q * r;
            float2 look = centre + float2(0, 0.06) - q * float2(0.62, 0.50) * (0.62 + 0.38 * d * d);
            float lod = clamp(log2(0.62 * float(city.get_height()) / max(2.0, r * 2 * audio.view.y)) + 0.45, 0.0, 6.0);
            float3 c = city.sample(mipClamp, look * toUV, level(lod)).rgb * 1.9;
            c += wide * 0.30 + soft * 0.18;
            // 下緣的暗邊、上緣的薄邊；右下透出一彎折射光。
            c *= 1 - 0.82 * smoothstep(0.62, 1.0, d) * (0.55 + 0.45 * smoothstep(-0.5, 0.7, q.y));
            float2 dir = q / max(d, 1e-3);
            float crescent = exp(-pow((d - 0.80) / 0.10, 2.0)) * pow(saturate(dot(dir, float2(0.45, 0.89))), 3.0);
            c += crescent * (wide * 1.5 + soft * 0.8);
            float2 h = (q - float2(-0.34, -0.44)) / float2(0.21, 0.15);
            float dot_ = exp(-dot(h, h) * 1.4) * saturate(r * audio.view.y / 5.0);
            float3 lamp = mix(wide * 3.0 + soft, float3(luma(wide) * 3.0 + 0.10), 0.5);
            c += dot_ * (lamp + 0.16);
            c += ring * exp(-pow((d - 0.85) / 0.14, 2.0)) * (wide * 4.0 + u.warm.rgb * 0.25);
            lit = mix(lit, c, w.a);
        }

        // 波前本身：玻璃彎曲反射的一圈光。
        // 對焦時亮燈溢出的光暈，讓清楚的城市仍像鏡頭拍的。
        if (focus > 0.01) {
            float3 bloom = float3(0);
            for (int i = 0; i < 8; i++) {
                float a = float(i) * 2.39996, r = 0.095 * sqrt((float(i) + 0.5) / 8.0);
                bloom += view.sample(mipClamp, at + float2(cos(a), sin(a)) * r * toUV, level(base + 3.9)).rgb;
            }
            lit += focus * (soft * 0.10 + bloom * (0.18 / 8.0));
        }
        lit += ring * (1 - 0.75 * focus) * (lit * 0.9 + wide * 1.5 + soft * 0.3 + u.warm.rgb * 0.02);

        if (wash >= 0) {
            // 水膜的亮紋與下緣那道厚厚的水。
            float streak = saturate(-flow.x * 0.9 + flow.y * 0.4);
            lit += film * streak * streak * (wide * 1.2 + soft * 0.5);
            float edge = sheet_edge(p.x, wash, audio.drop.w);
            float line = above * exp(-pow((edge - p.y - 0.015) / 0.012, 2.0));
            lit *= 1 - 0.45 * above * exp(-pow((edge - p.y - 0.045) / 0.022, 2.0));
            float broken = 0.45 + 1.2 * vnoise(float2(p.x * 9.0, wash * 14.0));
            lit += line * broken * (wide * 3.2 + soft * 1.2 + audio.color[1].rgb * 0.10) + lip * soft * 0.9;
        }

        // 玻璃板：圓角、極細的邊、四周稍暗。
        float2 size = audio.view.xy / audio.view.z, pt = position / audio.view.z;
        float corner = min(14.0, min(size.x, size.y) * 0.18);
        float inside_ = -sdBox(pt - size * 0.5, size * 0.5 - 0.5, corner);
        float pane = saturate(inside_ * audio.view.z + 0.5);
        lit *= mix(0.62, 1.0, smoothstep(0.0, min(26.0, size.y * 0.2), inside_));
        float3 c = develop(lit);
        float rim = saturate(1.2 - abs(inside_ - 0.6) * 1.3) * smoothstep(20.0, 80.0, size.y);
        c += rim * (0.05 + 0.13 * smoothstep(0.7, 0.0, uv.y)) * mix(float3(1), audio.color[1].rgb, 0.4);
        float alpha = max(0.955, max(c.r, max(c.g, c.b)));
        return dither(float4(min(c, 1.0), alpha), position) * pane;
    }

    fragment float4 rain_glass(FullscreenOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]], constant RainUniforms &u [[buffer(1)]],
                               texture2d<float> view [[texture(0)]], texture2d<float> city [[texture(1)]], texture2d<float> water [[texture(2)]],
                               texture2d<float> wipe [[texture(3)]], texture2d<float> mist [[texture(4)]]) {
        return glass<false>(in.uv, in.position.xy, audio, u, view, city, water, wipe, mist, true, nullptr, mist);
    }
    // 低畫質：不畫水滴的影子。
    fragment float4 rain_glass_low(FullscreenOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]], constant RainUniforms &u [[buffer(1)]],
                                   texture2d<float> view [[texture(0)]], texture2d<float> city [[texture(1)]], texture2d<float> water [[texture(2)]],
                                   texture2d<float> wipe [[texture(3)]], texture2d<float> mist [[texture(4)]]) {
        return glass<false>(in.uv, in.position.xy, audio, u, view, city, water, wipe, mist, false, nullptr, mist);
    }
    fragment float4 rain_glass_touch(FullscreenOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]], constant RainUniforms &u [[buffer(1)]],
                                     constant RainTouched &touched [[buffer(2)]], texture2d<float> view [[texture(0)]],
                                     texture2d<float> city [[texture(1)]], texture2d<float> water [[texture(2)]], texture2d<float> wipe [[texture(3)]],
                                     texture2d<float> mist [[texture(4)]], texture2d<float> stroke [[texture(5)]]) {
        return glass<true>(in.uv, in.position.xy, audio, u, view, city, water, wipe, mist, true, &touched, stroke);
    }
    fragment float4 rain_glass_low_touch(FullscreenOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]], constant RainUniforms &u [[buffer(1)]],
                                         constant RainTouched &touched [[buffer(2)]], texture2d<float> view [[texture(0)]],
                                         texture2d<float> city [[texture(1)]], texture2d<float> water [[texture(2)]], texture2d<float> wipe [[texture(3)]],
                                         texture2d<float> mist [[texture(4)]], texture2d<float> stroke [[texture(5)]]) {
        return glass<true>(in.uv, in.position.xy, audio, u, view, city, water, wipe, mist, false, &touched, stroke);
    }
    """
}
