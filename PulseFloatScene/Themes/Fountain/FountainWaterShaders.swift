/// 空中的水：水下燈的光柱、水柱、水砲、交叉水弧與水滴，全部以加法畫進 HDR 貼圖。
enum FountainWaterShaders {
    static let source = """

    // τ 秒前從第 jet 支噴嘴出去的水有多快。
    inline float fountainSpeed(const device float *history, constant FountainView &v, int jet, float tau) {
        float k = clamp((tau - v.time.y) / v.time.z, 0.0, float(fountainDepth - 1));
        int a = int(k), b = min(a + 1, fountainDepth - 1), head = int(v.time.w);
        float va = history[jet * fountainDepth + (head - a + fountainDepth) % fountainDepth];
        float vb = history[jet * fountainDepth + (head - b + fountainDepth) % fountainDepth];
        // 剛打開或剛關上的那一瞬間不內插，水頭與水尾才俐落。
        return (va == 0 || vb == 0 ? max(va, vb) * step(0.5, float((k - a) < 0.5 ? va > 0 : vb > 0)) : mix(va, vb, k - a)) * v.flow.y;
    }

    // 整排噴嘴慢慢搖擺；水離開噴嘴之後保持當時的方向，所以水柱會彎成波浪。
    inline float fountainSway(constant FountainView &v, float x, float emitted) {
        float turn = TAU / fountainWrap * emitted;
        return v.flow.z * (30 * sin(turn * 22 + x * 0.021) + 16 * sin(turn * 37 - x * 0.034));
    }

    // MARK: 光柱
    struct FountainBeamOut { float4 position [[position]]; float2 p; float3 color [[flat]]; float tall [[flat]]; };

    vertex FountainBeamOut fountain_beam_vertex(uint vid [[vertex_id]], uint i [[instance_id]], constant FountainView &v [[buffer(0)]],
                                                const device FountainJet *jets [[buffer(1)]]) {
        FountainJet jet = jets[i];
        float2 q = float2(float(vid & 1) * 2 - 1, float(vid >> 1));
        float x = jet.place.x / v.basin.x;
        FountainBeamOut out;
        // 水幕在空中時光柱讓開，場景結束前慢慢接回平常的亮度。
        float veiled = v.drop.z * smoothstep(0.08, 0.40, v.drop.x) * (1 - smoothstep(1.55, 2.30, v.drop.x));
        // 水升起來之前，光先衝上去：爆點那一幀所有光柱拉長、往兩側張開成扇形。
        float blaze = v.drop.z * exp(-v.drop.x / 0.13);
        out.tall = 24 + 34 * exp(-x * x * 3.2) * (1 - 0.5 * veiled) + 16 * blaze;
        out.p = float2(q.x * 9, q.y * out.tall * 2.6);
        out.position = fountainClip(v, float2(jet.place.x + out.p.x + 0.75 * x * blaze * out.p.y, fountainFront(v, jet.place.x) - out.p.y));
        out.color = jet.lamp.rgb * min(jet.lamp.w, 1.5 + 1.2 * blaze) * (1 - 0.35 * veiled) * (1.55 - 0.55 * v.mood.z);
        return out;
    }

    fragment float4 fountain_beam_fragment(FountainBeamOut in [[stage_in]]) {
        float y = in.p.y, w = 0.9 + 0.05 * y;
        float shaft = exp(-in.p.x * in.p.x / (w * w)) / (1 + 0.035 * y) * exp(-y / in.tall) * smoothstep(1.0, 0.7, y / (in.tall * 2.6));
        float pearl = exp(-dot(in.p, in.p) / 1.6);
        float rim = smoothstep(1.0, 0.6, abs(in.p.x) / 9);
        float3 light = in.color * (shaft * 0.62 + pearl * 1.8) * rim;
        // alpha 記下有多少是光、不是水：合成時光不多遮桌布，淺色桌布上才不會變成深色條紋。
        return float4(light, max(light.r, max(light.g, light.b)));
    }

    // MARK: 水柱
    struct FountainWaterOut {
        float4 position [[position]];
        float4 a;               // 橫向 −1…1、半寬、離水面高度、花紋座標（離開噴嘴的時刻）
        float3 b;               // 垂直速度、飛了多久、亮度
        float4 color [[flat]];  // 燈色、種子
        float2 kind [[flat]];   // 水芯粗細、白的程度
    };

    // 每支水柱有一股往上衝的水芯（strand 0）和幾股往外翻、往下掉的水（其餘），頂端因此是圓的水冠。
    vertex FountainWaterOut fountain_jet_vertex(uint vid [[vertex_id]], uint instance [[instance_id]], constant FountainView &v [[buffer(0)]],
                                                const device FountainJet *jets [[buffer(1)]], const device float *history [[buffer(2)]],
                                                constant int2 &detail [[buffer(3)]]) {
        int order = int(instance), strand = order % detail.y, i = order / detail.y;
        bool back = i < fountainJets;
        i = i % fountainJets;
        int next = min(i + 1, fountainJets - 1);
        FountainJet jet = jets[i];
        float side = float(vid & 1) * 2 - 1, tau = jet.place.z * float(vid / 2) / float(detail.x);
        float x = jet.place.x, thick = jet.place.y, speed = fountainSpeed(history, v, i, tau);
        if (back) {
            x = (x + jets[next].place.x) * 0.5 * 0.94;
            speed = sqrt(0.5 * (speed * speed + pow(fountainSpeed(history, v, next, tau), 2.0))) * (0.84 + 0.09 * sin(float(i) * 1.7));
            thick *= 0.8;
        }
        float reach = speed / v.flow.y, seed = float(i) * 7 + float(strand) * 59 + (back ? 400 : 0);
        float a = strand == 0 ? 0.0 : (float(strand) - 0.5) / float(detail.y - 1) * 2 - 1;
        a += strand == 0 ? 0.0 : (hash11(seed) - 0.5) * 0.3;
        speed *= 1 - 0.045 * a * a - (strand == 0 ? 0.0 : 0.05 * hash11(seed + 0.7));
        float vy = speed - v.flow.x * tau, y = speed * tau - 0.5 * v.flow.x * tau * tau;
        float emitted = v.time.x - tau, ripe = tau * v.flow.x / max(speed, 40.0);
        float wide = strand == 0 ? (thick * 1.7 + 4.5 * tau * thick) * (1 - 0.75 * smoothstep(0.55, 1.15, ripe)) : thick * (0.7 + 3.2 * tau);
        float across = fountainSway(v, x, emitted) * (back ? 0.7 : 1.0) + a * (3 + 13 * reach) * thick;
        // 水帶垂直於水流的方向展開：到頂端跟著翻過去，水冠才是圓的。
        float2 normal = strand == 0 ? float2(1, 0) : normalize(float2(vy, -across) + float2(1e-3, 0));
        float px = x + across * tau + side * wide * normal.x;
        float py = max(y, 0.0) + side * wide * normal.y;
        FountainWaterOut out;
        out.position = fountainClip(v, float2(px, (back ? fountainBack(v, x) : fountainFront(v, x)) - py));
        out.a = float4(side, wide, y, emitted);
        float shape = strand == 0 ? 1 - smoothstep(0.75, 1.25, ripe) : smoothstep(0.45, 0.95, ripe);
        // 越高的水柱越亮；還沒出水或已經落水的收掉。
        out.b = float3(vy, tau, step(0.02, reach) * shape * smoothstep(-1.5, 1.5, y + (tau < 0.02 ? 3.0 : 0.0)) * (back ? 0.26 : 1.0) * (0.22 + 0.62 * reach));
        out.color = float4(jet.lamp.rgb * (0.34 + 0.46 * min(jet.lamp.w, 2.4)), seed);
        out.kind = float2(thick, back ? 0.2 : 1.0);
        return out;
    }

    fragment float4 fountain_water_fragment(FountainWaterOut in [[stage_in]], constant FountainView &v [[buffer(0)]]) {
        if (in.b.z <= 0.001 || in.a.z < -1) return 0;
        float s = in.a.x, d = s * in.a.y, y = in.a.z, vy = in.b.x, tau = in.b.y;
        float falling = smoothstep(130.0, -60.0, vy), slow = exp(-vy * vy / 11000);
        // 花紋密到一格不到兩像素時換成平均值，頂端才不會閃。
        float pitch = fwidth(in.a.w);
        float rope = fountainNoise(float2(in.a.w * 75, s * 1.6 + 3), 4320, in.color.w);
        rope = mix(0.5, rope, 1 - smoothstep(0.5, 1.4, pitch * 75));
        float fine = rope;
        if (v.mood.x > 0) fine = mix(0.5, fountainNoise(float2(in.a.w * 150, s * 3.4 + 9), 8640, in.color.w + 31), 1 - smoothstep(0.35, 1.0, pitch * 150));

        float edge = 1 - s * s, core = in.kind.x * (0.50 + 1.3 * tau);
        float body = exp(-d * d / (core * core)) * (0.45 + 0.95 * rope) * (1 - 0.55 * smoothstep(0.1, 0.4, tau));
        float torn = smoothstep(0.40, 0.76, fine * 0.55 + rope * 0.45) * edge;
        float rising = body + torn * 0.45 * smoothstep(0.03, 0.2, tau);
        // 往下掉的水越散越開，水柱之間才看得到夜色。
        float veil = (torn * 0.60 + 0.06 * edge) * exp(min(vy, 0.0) / 330);
        float density = mix(rising, veil, falling) + slow * edge * (0.12 + 0.42 * fine) * smoothstep(0.08, 0.2, tau);

        float light = fountainScatter(y) + 0.55 * slow;
        float white = in.kind.y * saturate(0.70 * body * exp(-y / 18) + 0.55 * slow * fine * fine + 0.22 * torn * torn * (1 - falling));
        float3 color = mix(in.color.rgb, float3(max(in.color.r, max(in.color.g, in.color.b))), white * 0.65);
        return float4(color * density * light * in.b.z, 0);
    }

    // MARK: 水砲：一團又亮又密的水，在頂端像花一樣打開
    constant float fountainSlug = 0.105;

    inline float2 fountainCannonAt(constant FountainView &v, float4 shot, float a, float tau) {
        float tall = mix(0.22, 1.0, smoothstep(0.1, 0.95, shot.z)), speed = v.flow.y * sqrt(tall) * (1 - 0.055 * a * a);
        float ripe = tau * v.flow.x / speed;
        return float2(shot.x * v.basin.x * 0.9 + a * (0.7 + 9 * tau + 15 * tall * pow(max(ripe, 0.0), 2.3)), speed * tau - 0.5 * v.flow.x * tau * tau);
    }

    vertex FountainWaterOut fountain_cannon_vertex(uint vid [[vertex_id]], uint instance [[instance_id]], constant FountainView &v [[buffer(0)]],
                                                   constant int2 &detail [[buffer(3)]]) {
        float4 shot = v.cannon[instance / 17];
        int strand = int(instance % 17);
        if (shot.w < 0) shot.z = 0;
        float a = (float(strand) - 5) / 5, side = float(vid & 1) * 2 - 1;
        // 打下去的那一幀水頭就已經離開水面。
        float age = shot.y + 0.022, tau = max(0.0, age - fountainSlug * float(vid / 2) / float(detail.x));
        float2 at = fountainCannonAt(v, shot, a, tau);
        float speed = v.flow.y * sqrt(mix(0.22, 1.0, smoothstep(0.1, 0.95, shot.z)));
        float head = float(vid / 2) / float(detail.x);
        float wide = (1.3 + 6.0 * tau) * smoothstep(-0.02, 0.16, head) * (1 - 0.35 * head) * (0.85 + 0.5 * shot.z), shape = 1;
        if (strand >= 11) {
            // 出水口四周同時濺起一圈矮矮的水裙，大鼓的重量就在這裡。
            a = (float(strand) - 13.5) / 2.5;
            speed = 270 * sqrt(shot.z) * (1 - 0.30 * abs(a));
            tau = max(0.0, age - 0.05 * head);
            at = float2(shot.x * v.basin.x * 0.9 + a * 130 * shot.z * tau, speed * tau - 0.5 * v.flow.x * tau * tau);
            wide = 1.4 + 16 * tau;
            shape = 1.9 * shot.z * smoothstep(0.17, 0.08, tau);
        }
        FountainWaterOut out;
        out.position = shot.z <= 0 ? float4(0, 0, -2, 1) : fountainClip(v, float2(at.x + side * wide, fountainFront(v, shot.x * v.basin.x * 0.9) - max(at.y, 0.0)));
        out.a = float4(side, wide, at.y, fract(shot.w * 7) * 20 + 20 - tau);
        out.b = float3(speed - v.flow.x * tau, tau, step(1e-4, tau) * smoothstep(-1.5, 1.0, at.y) * shape * (0.35 + 0.75 * shot.z) * (0.75 + 0.30 * v.mood.y) * mix(0.26, 1.0, smoothstep(0.35, 1.25, tau * v.flow.x / speed)));
        out.color = float4(fountainTone(v, shot.x * 0.45 + 0.5) * 1.25, float(instance) * 13);
        out.kind = float2(1.0, 1.25);
        return out;
    }

    // MARK: 小鼓：兩側的噴嘴把水甩過整排水柱，像辮子一樣交叉
    constant float fountainSpurt = 0.21;

    inline float2 fountainArcAt(constant FountainView &v, float4 shot, int strand, float emitted, float tau, thread float2 &velocity) {
        float side = strand < 5 ? -1 : 1, k = float(strand % 5);
        float tall = (0.52 + 0.36 * shot.z) * (1 - 0.055 * k), speed = v.flow.y * sqrt(tall), flight = 2 * speed / v.flow.x;
        float from = side * v.basin.x * (0.82 - 0.035 * k), across = v.basin.x * (1.18 - 0.07 * k) * (0.86 + 0.14 * shot.z);
        velocity = float2(-side * across / flight, speed - v.flow.x * tau);
        float braid = sin(emitted * 60 + k * 2.1 + shot.w * 6) * 5 * tau / flight;
        return float2(from + velocity.x * tau, speed * tau - 0.5 * v.flow.x * tau * tau + braid);
    }

    vertex FountainWaterOut fountain_arc_vertex(uint vid [[vertex_id]], uint instance [[instance_id]], constant FountainView &v [[buffer(0)]],
                                                constant int2 &detail [[buffer(3)]]) {
        float4 shot = v.arc[instance / 10];
        int strand = int(instance % 10);
        float side = float(vid & 1) * 2 - 1, emitted = fountainSpurt * float(vid / 2) / float(detail.x);
        float tau = max(0.0, shot.y + 0.016 - emitted);
        float2 velocity, at = fountainArcAt(v, shot, strand, emitted, tau, velocity);
        float2 normal = normalize(float2(velocity.y, velocity.x));
        float wide = 0.9 + 6.5 * tau, taper = smoothstep(0.0, 0.03, emitted) * smoothstep(fountainSpurt, fountainSpurt * 0.6, emitted);
        at += normal * side * wide;
        FountainWaterOut out;
        out.position = shot.z <= 0 ? float4(0, 0, -2, 1) : fountainClip(v, float2(at.x, fountainFront(v, at.x) - max(at.y, 0.0)));
        out.a = float4(side, wide, at.y, fract(shot.w * 5) * 20 + 20 + emitted);
        // 飛得越久撕得越碎：後半段換成下落的水那種花紋。
        out.b = float3(mix(320.0, -130.0, smoothstep(0.10, 0.42, tau)), tau, step(1e-4, tau) * taper * smoothstep(-1.0, 2.0, at.y) * (0.5 + 1.7 * shot.z) * (0.8 + 0.35 * v.mood.y));
        out.color = float4(fountainTone(v, strand < 5 ? 0.12 : 0.88), float(instance) * 17);
        out.kind = float2(0.55, 0.9);
        return out;
    }

    // MARK: 水滴
    struct FountainDotOut { float4 position [[position]]; float2 q; float3 color [[flat]]; };

    // 沿著速度拉長的一滴水；太小的水滴維持一個像素大，改用亮度表示。
    inline FountainDotOut fountainDot(constant FountainView &v, uint vid, float2 at, float2 velocity, float size, float3 color) {
        float2 q = float2(float(vid & 1) * 2 - 1, float(vid >> 1) * 2 - 1);
        float speed = length(velocity), least = 0.9 / v.frame.w;
        // 大視窗裡的水滴不等比放大，才會更細緻而不是更糊。
        size *= v.frame.w > 2 ? sqrt(2 / v.frame.w) : 1.0;
        float2 along = speed > 1 ? velocity / speed : float2(0, 1);
        float radius = max(size, least), stretch = radius + min(speed * 0.0060, 3.6) * min(1.0, sqrt(2 / v.frame.w) + 0.2);
        FountainDotOut out;
        out.position = fountainClip(v, at + float2(along.x, -along.y) * q.y * stretch * 1.6 + float2(along.y, along.x) * q.x * radius * 1.6);
        out.q = q * 1.6;
        out.color = color * min(1.0, size / radius) * sqrt(radius / stretch);
        return out;
    }
    inline FountainDotOut fountainNone() { FountainDotOut out; out.position = float4(0, 0, -2, 1); out.q = 0; out.color = 0; return out; }

    fragment float4 fountain_dot_fragment(FountainDotOut in [[stage_in]]) {
        return float4(in.color * exp(-dot(in.q, in.q) * 1.7), 0);
    }

    vertex FountainDotOut fountain_drop_vertex(uint vid [[vertex_id]], uint instance [[instance_id]], constant FountainView &v [[buffer(0)]],
                                               const device FountainJet *jets [[buffer(1)]], const device float *history [[buffer(2)]]) {
        int i = int(instance) % fountainJets;
        FountainJet jet = jets[i];
        // 每 0.9 秒重新離開噴嘴一次，每次換一組亂數。
        float turn = v.time.x / 0.9 + hash11(float(instance) + 0.5), cycle = fmod(floor(turn), 64.0), tau = fract(turn) * 0.9;
        float3 r = hash31(float(instance) * 1.37 + cycle * 91.7), r2 = hash31(float(instance) * 2.11 + cycle * 53.3 + 7);
        float speed = fountainSpeed(history, v, i, tau);
        if (speed < v.flow.y * 0.16) return fountainNone();
        speed *= 0.90 + 0.15 * r.x;
        float x = jet.place.x, land = 2 * speed / v.flow.x, spread = (r.y - 0.5) * (14 + 22 * speed / v.flow.y);
        float sway = fountainSway(v, x, v.time.x - tau) + spread;
        float twinkle = 1 + v.drift.w * v.mood.y * 5 * step(0.72, r2.y);
        float3 color = mix(jet.lamp.rgb, float3(1), 0.35 + 0.3 * r2.z) * (0.4 + 0.5 * min(jet.lamp.w, 2.0));
        float2 at, velocity;
        float bright;
        if (tau < land) {
            at = float2(x + (r.z - 0.5) * jet.place.y * 1.6 + sway * tau, speed * tau - 0.5 * v.flow.x * tau * tau);
            velocity = float2(sway, speed - v.flow.x * tau);
            bright = smoothstep(0.03, 0.16, tau) * (fountainScatter(at.y) + 0.5 * exp(-velocity.y * velocity.y / 14000));
        } else {
            // 落水之後在水面濺起一小下。
            float t = tau - land, up = 60 + 70 * r2.x;
            float peak = 2 * up / v.flow.x;
            if (t > peak) return fountainNone();
            at = float2(x + sway * land + (r.z - 0.5) * 90 * t, up * t - 0.5 * v.flow.x * t * t);
            velocity = float2(0, 0);
            bright = 0.9;
            twinkle = 1;
        }
        return fountainDot(v, vid, float2(at.x, fountainFront(v, x) - at.y), velocity, 0.18 + 0.44 * pow(r2.x, 3.0), color * bright * twinkle * 1.5);
    }

    vertex FountainDotOut fountain_spray_vertex(uint vid [[vertex_id]], uint instance [[instance_id]], constant FountainView &v [[buffer(0)]],
                                                constant int &count [[buffer(3)]]) {
        int slot = int(instance) / count, n = int(instance) % count;
        float4 shot = slot < 6 ? v.cannon[slot] : v.arc[slot - 6];
        if (shot.z < 0.25 || shot.w < 0) return fountainNone();
        float3 r = hash31(float(n) * 1.31 + shot.w * 777), r2 = hash31(float(n) * 2.7 + shot.w * 333 + 5);
        float2 at, velocity;
        float3 color;
        float base;
        if (slot < 6) {
            float tau = shot.y + 0.02 - fountainSlug * r.x * 1.25;
            if (tau <= 0) return fountainNone();
            float a = (r.y * 2 - 1) * 1.25;
            float2 before = fountainCannonAt(v, shot, a, tau - 0.004);
            at = fountainCannonAt(v, shot, a, tau) * float2(1, 0.90 + 0.14 * r.z);
            velocity = (at - before * float2(1, 0.90 + 0.14 * r.z)) / 0.004;
            color = fountainTone(v, shot.x * 0.45 + 0.5);
            base = fountainFront(v, shot.x * v.basin.x * 0.9);
        } else {
            float emitted = fountainSpurt * r.x, tau = shot.y + 0.012 - emitted;
            if (tau <= 0) return fountainNone();
            int strand = n % 10;
            at = fountainArcAt(v, shot, strand, emitted, tau, velocity) + (r2.xy - 0.5) * float2(34, 30) * tau;
            color = fountainTone(v, strand < 5 ? 0.12 : 0.88);
            base = fountainFront(v, at.x);
        }
        if (at.y < 0) return fountainNone();
        color = mix(color, float3(1), 0.55) * (0.5 + shot.z) * (slot < 6 ? 1.0 : 0.7);
        return fountainDot(v, vid, float2(at.x, base - at.y), velocity * 0.6, 0.18 + 0.55 * pow(r2.z, 4.0), color * 1.6);
    }
    """
}
