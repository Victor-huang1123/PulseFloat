/// 玻璃：細小水珠的底圖、水滴與痕跡、最後的合成。
enum RainGlassShaders {
    static let text = """
    // 一層抖動格點上的水珠：xy 是珠內座標（−1…1）、z 覆蓋率、w 亂數。
    inline float4 bead_layer(float2 p, float size, float salt, float px) {
        float2 g = p / size, id = floor(g);
        float4 best = float4(0);
        for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
            float2 c = id + float2(x, y);
            float2 j = hash22(c + salt);
            float seed = hash21(c + salt * 1.7 + 5.3);
            float r = 0.10 + 0.42 * seed * seed;
            float2 d = (g - c - 0.5 - (j - 0.5) * 0.9) / r;
            d.x *= 1 + 0.25 * (j.y - 0.5);
            float cover = saturate((1 - length(d)) * r * size / px + 0.5);
            if (cover > best.z) best = float4(d, cover, fract(seed * 17.7 + j.x));
        }
        return best;
    }

    // rg 珠內座標、b 覆蓋率、a 亂數。大小以 pt 計，視窗越大水珠越多。
    fragment float4 rain_mist(FullscreenOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]], constant RainUniforms &u [[buffer(1)]]) {
        float s = max(audio.view.z, 0.5);
        float2 p = in.position.xy / s;
        float unit = clamp(audio.view.y / s / 155.0, 0.6, 1.35);
        float4 b = bead_layer(p, 2.6 * unit, 3.0, 1 / s);
        float4 m = bead_layer(p, 6.0 * unit, 41.0, 1 / s);
        if (m.w < 0.62 && m.z > 0) b = mix(b, m, m.z);
        return float4(saturate(b.xy * 0.5 + 0.5), b.z, b.w);
    }

    struct TrackInstance { float4 ends; float4 shape; };
    vertex QuadOut rain_track_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant RainUniforms &u [[buffer(1)]],
                                     const device TrackInstance *list [[buffer(2)]]) {
        TrackInstance t = list[iid];
        float2 a = t.ends.xy, b = t.ends.zw, axis = b - a;
        float len = max(length(axis), 1e-5), r = t.shape.x * 1.15;
        axis /= len;
        float2 corner = quad_corner(vid);
        float2 p = (a + b) * 0.5 + float2(-axis.y, axis.x) * corner.x * r + axis * corner.y * (len * 0.5 + r);
        QuadOut out;
        out.position = stage_position(p, u.stage.x);
        out.local = p;
        out.a = t.ends;
        out.b = float4(r, t.shape.y, 0, 0);
        return out;
    }
    fragment float4 rain_track(QuadOut in [[stage_in]]) {
        float d = sdSegment(in.local, in.a.xy, in.a.zw) / in.b.x;
        d += (vnoise(in.local * 70.0) - 0.5) * 0.22;
        float w = smoothstep(1.0, 0.72, d) * in.b.y;
        return float4(w, w, w, w);
    }

    struct DropInstance { float4 place; float4 shape; };
    vertex QuadOut rain_drop_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant GPUAudio &audio [[buffer(0)]],
                                    constant RainUniforms &u [[buffer(1)]], const device DropInstance *list [[buffer(2)]]) {
        DropInstance d = list[iid];
        // 縮圖只有 48 px 高：只留幾顆放大的水滴，才認得出來。
        float zoom = audio.view.y < 110 ? (d.place.z > 0.034 && d.shape.x < 0.6 ? 1.9 : 0.0) : 1.0;
        float2 r = d.place.zw * zoom, corner = quad_corner(vid) * 1.45;
        corner.y = corner.y < 0 ? corner.y * (1 + 1.1 * d.shape.y) : corner.y;
        QuadOut out;
        out.position = stage_position(d.place.xy + corner * r, u.stage.x);
        out.local = corner;
        out.a = float4(r, 0, 0);
        out.b = float4(d.shape.xyz, max(r.x, r.y) * audio.view.y);
        return out;
    }
    // rg 滴內座標（邊緣長度 1）、b 半徑，都乘上覆蓋率；a 覆蓋率。
    fragment float4 rain_drop(QuadOut in [[stage_in]]) {
        float2 q = in.local;
        float seed = in.b.x * 6.2832, tail = in.b.y, splat = in.b.z;
        if (q.y < 0) {
            q.y /= 1 + 1.0 * tail;
            q.x /= 1 - 0.42 * tail * smoothstep(0.1, 1.0, -q.y);
        }
        // 靜止的水滴不圓：下半部比較重。
        q.x *= 1 - 0.10 * q.y * (1 - tail);
        float t = atan2(q.y, q.x);
        float still = 1 - 0.7 * tail;
        float edge = 1 + still * (0.075 * sin(t * 2 + seed) + 0.055 * sin(t * 3 + seed * 2.3) + 0.022 * sin(t * 5 + seed * 4.1));
        edge += splat * (0.62 * (vnoise(float2(cos(t), sin(t)) * 3.4 + in.b.x * 90.0) - 0.45) + 0.05 * sin(t * 11 + seed * 5));
        q /= edge;
        float d = length(q), px = max(in.b.w, 0.6);
        float cover = saturate((1 - d) * px + 0.5) * saturate(px * 0.8);
        // 濺開時中間薄、外圈厚。
        cover *= 1 - 0.55 * splat * smoothstep(0.75, 0.2, d);
        return float4(q * cover, max(in.a.x, in.a.y) * cover, cover);
    }

    struct SparkInstance { float4 place; float4 motion; };
    vertex QuadOut rain_spark_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant GPUAudio &audio [[buffer(0)]],
                                     constant RainUniforms &u [[buffer(1)]], const device SparkInstance *list [[buffer(2)]]) {
        SparkInstance s = list[iid];
        float speed = length(s.motion.xy);
        float2 axis = speed > 1e-4 ? s.motion.xy / speed : float2(1, 0);
        float r = max(s.place.z, 1.2 / audio.view.y) * 2.2, longer = 1 + min(speed * 1.2, 0.8);
        float2 corner = quad_corner(vid);
        QuadOut out;
        out.position = stage_position(s.place.xy + axis * corner.x * r * longer + float2(-axis.y, axis.x) * corner.y * r, u.stage.x);
        out.local = corner;
        out.a = float4(mix(palette3(audio.color, s.place.x / u.stage.x), u.warm.rgb, 0.25), s.place.w);
        out.b = s.place;
        return out;
    }
    fragment float4 rain_spark(QuadOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]]) {
        float d = length(in.local);
        float g = exp(-d * d * 9.0) * 1.6 + exp(-d * d * 3.0) * 0.35 * smoothstep(1.0, 0.6, d);
        float3 c = develop(in.a.rgb * g * in.a.w * 1.6);
        float2 size = audio.view.xy;
        c *= edge_mask(in.position.xy / audio.view.z, size / audio.view.z, 6.0);
        // 玻璃板已經不透明：只蓋掉一點底下的畫面，水花才是亮光而不是色塊。
        return float4(c, 0.35 * max(c.r, max(c.g, c.b)));
    }

    // 水幕下緣：與 RainMotion.edge 相同，再加上不整齊的水舌。
    inline float sheet_edge(float x, float age, float seed) {
        float y = 0.13 + 1.35 * pow(max(age, 0.0) / 0.27, 1.25);
        return y + 0.13 * (vnoise(float2(x * 3.3, seed * 31.0)) - 0.35) + 0.045 * (vnoise(float2(x * 13.0, seed * 17.0 + age * 5.0)) - 0.5);
    }

    inline float4 glass(float2 uv, float2 position, constant GPUAudio &audio, constant RainUniforms &u,
                        texture2d<float> view, texture2d<float> city, texture2d<float> water, texture2d<float> wipe, texture2d<float> mist, bool fine) {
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

        // 霧：痕跡擦掉它；水幕帶走全部，再由四周爬回來。
        float clear = wipe.sample(linearClamp, uv + push * toUV * 0.5).r * (1 - 0.75 * haze);
        float fog = 1 - clear;
        if (wash >= 0) {
            float border = min(min(p.x, A - p.x) * 0.55, min(p.y, 1 - p.y));
            border += (vnoise(p * 6.0) - 0.5) * 0.16;
            float back = saturate((u.light.w * 1.02 - border) / 0.38);
            fog *= mix(1.0, back * back * (3 - 2 * back), above);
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
        float3 lit = mix(sharp * 1.12, milk, fog);

        // 細小的水珠：每一顆都把附近的燈倒過來。
        float4 m = mist.sample(linearClamp, uv);
        float2 bead = m.xy * 2 - 1;
        float dry = smoothstep(0.25, 0.8, fog);
        float cover = m.z * dry * (1 - 0.45 * haze) * step(110.0, audio.view.y);
        float3 inside = view.sample(mipClamp, at - bead * float2(0.055, 0.075) * toUV, level(base + 1.6)).rgb;
        float shade = 0.55 + 0.75 * smoothstep(0.9, -0.7, bead.y);
        shade *= 1 - 0.55 * smoothstep(0.6, 1.05, length(bead));
        lit = mix(lit, (inside * 1.25 + wide * 0.22) * shade, cover * 0.80);
        // hi-hat：受光的水珠閃一下。
        float twinkle = step(0.90 - 0.10 * audio.beat.w, m.w) * audio.beat.w * audio.clock.w;
        lit += cover * twinkle * smoothstep(0.75, 0.1, length(bead - float2(-0.2, -0.3))) * (inside * 1.5 + wide * 1.2);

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
        return glass(in.uv, in.position.xy, audio, u, view, city, water, wipe, mist, true);
    }
    // 低畫質：不畫水滴的影子。
    fragment float4 rain_glass_low(FullscreenOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]], constant RainUniforms &u [[buffer(1)]],
                                   texture2d<float> view [[texture(0)]], texture2d<float> city [[texture(1)]], texture2d<float> water [[texture(2)]],
                                   texture2d<float> wipe [[texture(3)]], texture2d<float> mist [[texture(4)]]) {
        return glass(in.uv, in.position.xy, audio, u, view, city, water, wipe, mist, false);
    }
    """
}
