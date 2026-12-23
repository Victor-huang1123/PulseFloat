/// 每幀的合成：唱臂（光線行進，只在它附近的像素）、頻閃點、唱針火花，最後把所有東西疊起來。
extension VinylShaders {
    static let scene = """
    struct VArm { float3 stylus, joint, bend, pivot, back, head; };

    VArm v_arm(float3 stylus) {
        VArm a;
        a.stylus = stylus;
        a.pivot = V_PIVOT;
        float2 to = normalize(V_PIVOT.xz - stylus.xz);
        // 唱頭的補償角約 22 度。
        float2 h = float2(0.927 * to.x - 0.375 * to.y, 0.375 * to.x + 0.927 * to.y);
        a.head = float3(h.x, 0, h.y);
        a.joint = stylus + a.head * 15.0 + float3(0, 6.2, 0);
        a.bend = mix(V_PIVOT, a.joint, 0.76) + float3(-to.y, 0, to.x) * 3.2;
        a.back = normalize(V_PIVOT - a.bend);
        return a;
    }
    inline float v_capsule(float3 p, float3 a, float3 b, float r) {
        float3 pa = p - a, ba = b - a;
        return length(pa - ba * saturate(dot(pa, ba) / dot(ba, ba))) - r;
    }
    // x 距離、y 材質：1 鋁管、2 深色金屬、3 唱頭（配色）、4 針桿
    float2 v_arm_map(float3 p, thread const VArm &a) {
        float2 best = float2(smin(v_capsule(p, a.pivot, a.bend, 1.75), v_capsule(p, a.bend, a.joint, 1.65), 4.0), 1);
        float3 q = p - a.pivot;
        // 配重
        float along = dot(q, a.back), round_ = length(q - a.back * along);
        float2 w = float2(round_ - 6.6, abs(along - 16.5) - 5.5) + 0.8;
        float weight = min(max(w.x, w.y), 0.0) + length(max(w, 0.0)) - 0.8;
        weight = max(weight, -(length(float2(round_ - 6.9, along - 13.4)) - 0.9));
        if (weight < best.x) best = float2(weight, 2);
        float stub = v_capsule(p, a.pivot, a.pivot + a.back * 24.0, 1.5);
        if (stub < best.x) best = float2(stub, 1);
        float yoke = v_cylinder(q + float3(0, 2.0, 0), 5.6, 4.2, 1.0);
        if (yoke < best.x) best = float2(yoke, 2);
        float cap = v_cylinder(q - float3(0, 2.6, 0), 3.0, 0.7, 0.3);
        if (cap < best.x) best = float2(cap, 1);
        // 唱頭殼與唱頭
        float3 s = p - a.stylus, side = float3(-a.head.z, 0, a.head.x);
        float3 l = float3(dot(s, a.head), s.y, dot(s, side));
        float shell = sdBox(float2(l.x - 6.5, l.z), float2(8.5, 3.9 - 0.10 * abs(l.x - 9.0)), 1.4);
        shell = v_round_slab(shell, l.y - 7.2, 0.75, 0.4);
        if (shell < best.x) best = float2(shell, 1);
        float3 b = abs(l - float3(4.6, 4.3, 0)) - float3(4.6, 2.1, 2.7);
        float cartridge = length(max(b, 0.0)) + min(max(b.x, max(b.y, b.z)), 0.0) - 0.4;
        if (cartridge < best.x) best = float2(cartridge, 3);
        float needle = v_capsule(l, float3(0, 0.2, 0), float3(3.0, 2.6, 0), 0.45);
        if (needle < best.x) best = float2(needle, 4);
        return best;
    }
    float3 v_arm_normal(float3 p, thread const VArm &a) {
        const float2 e = float2(1, -1) * 0.05;
        return normalize(e.xyy * v_arm_map(p + e.xyy, a).x + e.yyx * v_arm_map(p + e.yyx, a).x + e.yxy * v_arm_map(p + e.yxy, a).x + e.xxx * v_arm_map(p + e.xxx, a).x);
    }
    // 光線與線段最近處的距離，以及光線上的參數。
    inline float2 v_near(VRay ray, float3 a, float3 b) {
        float3 v = b - a, w = ray.o - a;
        float vv = dot(v, v), dv = dot(ray.d, v), dw = dot(ray.d, w), vw = dot(v, w);
        float s = saturate((vw - dv * dw) / max(vv - dv * dv, 1e-4));
        float t = dot(a + v * s - ray.o, ray.d);
        return float2(length(ray.o + ray.d * t - (a + v * s)), t);
    }
    // 唱臂落在 p 所在水平面上的影子：越高的部分越散。
    float v_arm_shadow(float3 p, thread const VArm &a) {
        float3 l = normalize(V_KEY_POS - p);
        float2 k = l.xz / l.y;
        float shade = 1;
        float3 from = a.pivot + a.back * 21.0, to = a.joint;
        float2 A = from.xz - k * (from.y - p.y), B = a.bend.xz - k * (a.bend.y - p.y), C = to.xz - k * (to.y - p.y), D = a.stylus.xz - k * (a.stylus.y + 5.0 - p.y);
        float soft = 1.0 + 0.16 * max(0.0, a.bend.y - p.y);
        shade *= 1.0 - 0.62 * smoothstep(1.7 + soft, 1.7 - soft, min(sdSegment(p.xz, A, B), sdSegment(p.xz, B, C)));
        float lift = 0.6 + 0.22 * max(0.0, a.stylus.y + 5.0 - p.y);
        shade *= 1.0 - 0.66 * smoothstep(3.6 + lift, 3.6 - lift, sdSegment(p.xz, C, D));
        shade *= 1.0 - 0.60 * smoothstep(9.0, 3.0, sdSegment(p.xz, A, mix(A, B, 0.11)));
        return shade;
    }

    struct VInput {
        texture2d<float> beauty, tubes, ring, art, print;
    };

    template <bool DROP> float4 v_scene(float2 at, float foot, constant VUniforms &u, constant GPUAudio &audio, thread const VInput &in) {
        VRay ray = v_ray(at, u.view);
        float2 uv = at / u.view.xy;
        float detail = u.stylus.w;
        float4 base = in.beauty.sample(linearClamp, uv), tubes = in.tubes.sample(linearClamp, uv), ring = in.ring.sample(linearClamp, uv);
        VArm arm = v_arm(u.stylus.xyz);
        float3 lampTone = u.glow.rgb * u.lamps.z + float3(1.0, 0.36, 0.09) * u.lamps.y * 0.28;
        float3 col = base.rgb;
        float alpha = base.a;

        // 木座與轉盤上的唱臂影子。
        float3 deck = ray.o + ray.d * ((ray.o.y - 0.0) / -ray.d.y);
        if (DROP) col = col * v_house(u) + mix(col, float3(luma(col)), 0.65) * v_wash(length(deck.xz - V_DISC.xz), 9.0, u, audio) * 2.4;
        bool onDeck = deck.x < 34.0 && abs(deck.z) < 98.0;
        if (onDeck && detail > 0.5) col *= v_arm_shadow(deck, arm);
        col += tubes.rgb * lampTone * 3.2 + ring.rgb * u.strobe.rgb * u.lamps.w * 3.0 + ring.rgb * u.meter.rgb * u.lamps.x * 0.5 * step(20.0, deck.x);

        // 轉盤側面的頻閃點，大鼓打下時整圈亮起。
        if (ring.a > 0.01) {
            float2 o = ray.o.xz - V_DISC.xz, d = ray.d.xz;
            float A = dot(d, d), B = dot(o, d), C = dot(o, o) - V_PLATTER_R * V_PLATTER_R, disc = B * B - A * C;
            if (disc > 0) {
                float3 p = ray.o + ray.d * ((-B - sqrt(disc)) / A);
                float row = p.y > 4.4 ? 1.0 : 0.0, count = row > 0.5 ? 132.0 : 120.0;
                // 閃光燈下看到的轉速：每圈只前進幾點，兩列的速度不同；整數點數讓轉角歸零時不會跳。
                float turn = (atan2(p.z, p.x - V_DISC.x) * count - u.disc.w * (row > 0.5 ? 8.0 : 5.0)) / TAU;
                float2 cell = float2((fract(turn) - 0.5) * TAU * V_PLATTER_R / count, p.y - (row > 0.5 ? 6.0 : 2.8));
                if (DROP) cell.x = max(0.0, abs(cell.x) - 0.46 * u.drop.z * TAU * V_PLATTER_R / count);   // 轉得太快，點連成線
                float w = foot * 0.75, bead = smoothstep(1.15 + w, 1.15 - w, length(cell));
                // 閃光燈在左前方，光往右漸弱。
                float lamp = 0.35 + 0.65 * smoothstep(60.0, -70.0, p.x - V_DISC.x);
                float3 lit = u.strobe.rgb * (0.05 + 3.0 * u.lamps.w * lamp) + float3(0.10);
                col = mix(col, lit, bead * ring.a) + u.strobe.rgb * u.lamps.w * lamp * 0.35 * ring.a;
            }
        }

        // 唱片：先畫盤身厚度，再畫盤面。
        float3 centre = V_DISC + float3(-u.disc.x, u.disc.y, 0);
        if (u.disc.z > 0) {
            // 抬起時落在轉盤上的影子。
            if (u.disc.y > 0.01) {
                float3 g = ray.o + ray.d * ((ray.o.y - 8.4) / -ray.d.y);
                float k = length(g.xz - centre.xz - float2(0.55, 0.45) * u.disc.y), spread = 2.0 + u.disc.y * 0.45;
                if (g.x < 40.0) col *= 1.0 - 0.72 * u.disc.z / (1.0 + u.disc.y * 0.02) * smoothstep(V_DISC_R + spread, V_DISC_R - spread, k);
            }
            for (int side = 0; side < 2; side++) {
                float3 p = ray.o + ray.d * ((ray.o.y - centre.y + (side == 0 ? 1.4 : 0.0)) / -ray.d.y);
                float2 q = p.xz - centre.xz;
                float r = length(q);
                // 透視讓一個像素在縱向蓋住更多唱片。
                float wide = foot * mix(1.0, 1.0 / -ray.d.y, abs(q.y) / max(r, 1e-3));
                float cover = smoothstep(V_DISC_R + wide * 0.5, V_DISC_R - wide * 0.5, r) * u.disc.z;
                if (cover <= 0) continue;
                float3 c = float3(0.010, 0.0098, 0.0105) * (1.0 + 2.0 * smoothstep(-0.2, -1.0, q.x / V_DISC_R));
                if (side == 1) {
                    c = v_record<DROP>(q, r, wide, p, -ray.d, u, audio, in.art);
                    c *= detail > 0.5 || r < 90.0 ? v_arm_shadow(p, arm) : 1.0;
                }
                col = mix(col, c, cover);
                alpha += (1.0 - alpha) * cover;
            }
        }
        // 軸心
        {
            float2 q = v_axis(ray, V_DISC.xz);
            float s = smoothstep(1.9 + foot * 0.5, 1.9 - foot * 0.5, length(float2(q.x, max(0.0, abs(q.y - 11.2) - 1.6))));
            float cap = smoothstep(1.7, 0.6, length(float2(q.x, (q.y - 13.0) * 1.3)));
            float3 metal = float3(0.13) + float3(0.85, 0.82, 0.76) * (exp(-pow((q.x + 0.6) / 0.6, 2.0)) * 0.7 + cap * 0.6);
            col *= 1.0 - 0.45 * smoothstep(4.0, 1.5, length(float2(q.x - 1.4, (q.y - 9.0) * 1.3))) * u.disc.z;
            col = mix(col, metal, s * (1.0 - smoothstep(4.0, 12.0, u.disc.y)));
        }

        // VU 表
        if (tubes.a > 0.004) {
            float t = dot(V_METER_C - V_FACE * 2.6 - ray.o, V_FACE) / dot(ray.d, V_FACE);
            float2 f = v_face(ray.o + ray.d * t);
            int k = f.x < 0 ? 0 : 1;
            f = float2(f.x - (k == 0 ? -V_METER_DX : V_METER_DX), f.y - 0.5);
            col += v_meter(f, k, foot, u, in.print) * tubes.a;
        }
        col += v_glow_tube(ray, 0, u, audio) + v_glow_tube(ray, 1, u, audio);

        // 唱臂
        float2 near = v_near(ray, arm.pivot + arm.back * 16.0, arm.bend), head = v_near(ray, arm.joint, arm.stylus);
        float2 mid_ = v_near(ray, arm.bend, arm.joint);
        if (min(near.x, min(head.x, mid_.x)) < 10.0) {
            float t = min(near.x < 10.0 ? near.y : 1e6, min(head.x < 10.0 ? head.y : 1e6, mid_.x < 10.0 ? mid_.y : 1e6)) - 12.0, end = t + 40.0;
            float closest = 1e3, tc = t;
            int steps = detail > 1.5 ? 34 : (detail > 0.5 ? 26 : 18);
            for (int i = 0; i < steps && t < end; i++) {
                float d = v_arm_map(ray.o + ray.d * t, arm).x;
                if (d < closest) { closest = d; tc = t; }
                if (d < foot * 0.08) break;
                t += max(d, foot * 0.3);
            }
            float cover = smoothstep(foot * 0.8, foot * 0.1, closest);
            if (cover > 0) {
                float3 p = ray.o + ray.d * tc, n = v_arm_normal(p, arm);
                int id = int(v_arm_map(p, arm).y);
                float3 r = reflect(ray.d, n), key = normalize(V_KEY_POS - p), env = v_env(r);
                float lit = saturate(dot(n, key)), f = pow(1.0 - saturate(-dot(n, ray.d)), 5.0);
                float3 warmth = normalize(v_tube(0) - p);
                float3 lamps = lampTone * saturate(dot(n, warmth) * 0.7 + 0.3) * 0.30;
                float3 c;
                if (id == 1 || id == 4) c = float3(0.86, 0.85, 0.83) * (min(env, 1.3) * 0.72 + 0.16 * lit + 0.05 + lamps);
                else if (id == 3) c = u.strobe.rgb * (0.14 + 0.75 * lit + 0.25 * saturate(n.z)) + env * (0.05 + 0.4 * f) + lamps * 0.2;
                else c = float3(0.030, 0.029, 0.031) * (0.8 + 2.2 * lit) + env * (0.09 + 0.4 * f) + lamps * 0.25;
                col = mix(col, c, cover);
                alpha += (1.0 - alpha) * cover;
            }
        }
        if (DROP) {
            // 張力：燈光收成唱片中央的一池，四周沉進暗處。
            float2 o = deck.xz - V_DISC.xz;
            float pool = exp(-dot(o, o) / 7200.0);
            col *= mix(1.0, 0.17 + 0.80 * pool, u.drop.x);
        }
        return float4(col, alpha);
    }

    // 空氣裡的光：燈管光暈、唱針的火花。回傳 sRGB 顏色，alpha 等於最亮的通道，淺色桌布上仍是有色的光。
    float3 v_air(float2 at, constant VUniforms &u, constant GPUAudio &audio) {
        VRay ray = v_ray(at, u.view);
        float3 c = 0;
        float3 hue = toSRGB(u.glow.rgb);
        for (int k = 0; k < 2; k++) {
            float2 q = v_axis(ray, v_tube(k).xz);
            float d = max(0.0, length(q - float2(0, clamp(q.y, 20.0, 45.0))) - 10.0);
            c += hue * u.lamps.z * (0.30 * exp(-d / 5.0) + 0.16 * exp(-d / 15.0));
        }
        // 小鼓：唱針尖的一點光與幾粒火花。
        float3 tip = u.stylus.xyz + float3(0, 0.6, 0);
        float t = dot(tip - ray.o, ray.d);
        float3 to = ray.o + ray.d * t - tip;
        float d2 = dot(to, to);
        if (d2 < 2500.0) {
            float power = audio.clock.w;
            float3 spark = mix(toSRGB(u.strobe.rgb), float3(1.0, 0.93, 0.80), 0.35);
            float snap = audio.beat.w * power;
            float2 e = float2(to.x, dot(to, V_UP));
            float star = exp(-abs(e.x) * 2.4) * exp(-e.y * e.y / 60.0) + exp(-abs(e.y) * 2.4) * exp(-e.x * e.x / 110.0);
            c += spark * snap * (0.75 * exp(-d2 / 5.0) + 0.28 * exp(-sqrt(d2) / 6.0) + 0.55 * star);
            if (u.stylus.w > 0.5) {
                for (int i = 0; i < 6; i++) {
                    float4 s = audio.snaps[i];
                    float life = 0.34;
                    if (s.y <= 0.12 || s.x >= life) continue;
                    for (int j = 0; j < 4; j++) {
                        float3 h = hash31(s.w * 91.7 + float(j) * 13.1);
                        float a = h.x * TAU, speed = (45.0 + 75.0 * h.y) * (0.5 + 0.6 * s.y);
                        float3 v = float3(cos(a) * speed, 40.0 + 60.0 * h.z, sin(a) * speed);
                        float3 p = tip + v * s.x + float3(0, -210.0 * s.x * s.x, 0), tail = p - (v + float3(0, -420.0 * s.x, 0)) * 0.020;
                        float near = v_near(ray, p, tail).x, fade = 1.0 - s.x / life;
                        c += spark * exp(-near * near * 3.2) * fade * s.y * min(1.4, power);
                    }
                }
            }
        }
        return c;
    }

    template <bool DROP> float4 v_compose(float2 pixel, constant VUniforms &u, constant GPUAudio &audio, thread const VInput &input) {
        float2 at = pixel / u.view.z;
        if (DROP && audio.drop.y > 0) {
            // 爆點把整座唱機往前震一下。
            float punch = 0.020 * audio.drop.y * min(1.2, audio.clock.w) * exp(-audio.drop.x * 8.0) * cos(audio.drop.x * 26.0);
            at = u.view.xy * 0.5 + (at - u.view.xy * 0.5) / (1.0 + punch);
        }
        float foot = u.view.w / u.view.z;
        float4 c;
        if (u.stylus.w > 0.5) {
            // 高畫質每個像素四點（旋轉格點）、中畫質兩點：轉動的圓標與唱臂邊緣才不會有鋸齒。
            int count = u.stylus.w > 1.5 ? 4 : 2;
            float near = foot * (count == 4 ? 0.55 : 0.75);
            c = 0;
            for (int i = 0; i < count; i++) {
                float2 e = count == 4 ? float2(float(i) - 1.5, float((i * 2 + 1) % 5) - 1.5) * 0.25 : float2(float(i) - 0.5) * 0.5;
                c += v_scene<DROP>(at + e / u.view.z, near, u, audio, input);
            }
            c /= float(count);
        } else {
            c = v_scene<DROP>(at, foot, u, audio, input);
        }
        float a = saturate(c.a);
        float3 col = softClip(toSRGB(c.rgb / max(a, 1e-3))) * a;
        // 唱機本身離邊緣有一小段距離；滑出去的唱片與空氣裡的光需要較寬的淡出。
        float unit = u.view.y / 155.0;
        float mask = edge_mask(at, u.view.xy, unit * mix(2.5, 16.0, saturate(u.disc.x / 30.0 + u.disc.y / 20.0)));
        float3 air = v_air(at, u, audio) * edge_mask(at, u.view.xy, 12);
        if (DROP && audio.drop.y > 0) {
            float side = min(at.x, u.view.x - at.x) * 155.0 / u.view.y;
            air += v_halos(at, u, audio) * edge_mask(at, u.view.xy, 20) * smoothstep(0.0, 36.0, side);
        }
        air = 1.0 - exp(-air * 1.1);
        float glow = max(air.r, max(air.g, air.b));
        col = col + air * (1.0 - col * 0.8);
        a = 1.0 - (1.0 - a) * (1.0 - glow);
        return dither(float4(min(col, a), a) * mask, pixel);
    }
    fragment float4 vinyl_scene(FullscreenOut in [[stage_in]], constant VUniforms &u [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]],
                                texture2d<float> beauty [[texture(0)]], texture2d<float> tubes [[texture(1)]], texture2d<float> ring [[texture(2)]],
                                texture2d<float> art [[texture(3)]], texture2d<float> print [[texture(4)]]) {
        VInput input = { beauty, tubes, ring, art, print };
        return v_compose<false>(in.position.xy, u, audio, input);
    }
    fragment float4 vinyl_scene_drop(FullscreenOut in [[stage_in]], constant VUniforms &u [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]],
                                texture2d<float> beauty [[texture(0)]], texture2d<float> tubes [[texture(1)]], texture2d<float> ring [[texture(2)]],
                                texture2d<float> art [[texture(3)]], texture2d<float> print [[texture(4)]]) {
        VInput input = { beauty, tubes, ring, art, print };
        return v_compose<true>(in.position.xy, u, audio, input);
    }
    """
}
