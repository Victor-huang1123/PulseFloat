/// 馴鹿與雪橇：每一隻一個四邊形，輪廓是帶關節的平滑距離場，任何大小都銳利；側面打月光與極光的邊光。
extension SnowShaders {
    static let sleigh = """

    // 與 Swift 的 SnowSleigh.Body 逐位元相同。
    struct SleighBody { float4 place, pose, look; };
    struct SleighOut {
        float4 position [[position]];
        float2 p;                     // 身體座標：x 朝前、y 朝上，單位是身長
        // 每條腿的關節 0、1 與 2、3：前近、前遠、後近、後遠。
        float4 fore0 [[flat]], fore1 [[flat]], fore2 [[flat]], fore3 [[flat]], hind0 [[flat]], hind1 [[flat]], hind2 [[flat]], hind3 [[flat]];
        float4 look [[flat]];         // 種類、剪影、不透明度、遠側
        float4 more [[flat]];         // 頭的上下、每單位的像素數、遠近的比例、揮手的相位
    };

    inline float2 limb(float a) { return float2(sin(a), -cos(a)); }
    inline float bone(float2 p, float2 a, float2 b, float ra, float rb) {
        float2 pa = p - a, ba = b - a; float h = saturate(dot(pa, ba) / dot(ba, ba));
        return length(pa - ba * h) - mix(ra, rb, h);
    }

    vertex SleighOut snow_sleigh_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant SleighBody *bodies [[buffer(0)]], constant SnowView &V [[buffer(1)]]) {
        SleighBody b = bodies[iid];
        float2 c = float2(vid & 1, vid >> 1), at;
        int kind = int(b.pose.z);
        SleighOut out;
        out.look = float4(b.pose.z, b.look.yzw);
        out.more = float4(0, length(b.pose.xy) * V.frame.w, b.look.x, b.pose.w);
        float4 legs[8] = {};
        out.fore0 = out.fore1 = out.fore2 = out.fore3 = out.hind0 = out.hind1 = out.hind2 = out.hind3 = 0;
        if (kind == 2) {
            float2 along = b.place.zw - b.place.xy; float len = max(length(along), 1e-3); along /= len;
            float wide = max(0.42 * b.look.x, 0.55 / V.frame.w) + 0.6 / V.frame.w;
            at = b.place.xy + along * (c.x * (len + 0.2) - 0.1) + float2(-along.y, along.x) * (c.y * 2 - 1) * wide;
            out.p = float2(c.x, c.y * 2 - 1);
            out.position = scene_position(at, V);
            return out;
        }
        float4 box = kind == 1 ? float4(-1.10, -0.55, 1.10, 1.45) : float4(-0.92, -1.02, 1.08, 1.22);
        out.p = mix(box.xy, box.zw, c);
        at = b.place.xy + b.place.zw * out.p.x + b.pose.xy * out.p.y;
        out.position = scene_position(at, V);
        if (kind == 1) return out;
        // 騰空的奔跑：前腿一起往前伸、收到腹下，後腿相反；左右腿前後錯開一點。
        float phase = b.pose.w * TAU, pitch = 0.09 * sin(phase + 0.9), s = sin(pitch), k = cos(pitch);
        out.p = float2(out.p.x * k - out.p.y * s, out.p.x * s + out.p.y * k);
        out.more.x = 0.035 * sin(phase + 2.0);
        for (int i = 0; i < 4; i++) {
            bool hind = i > 1;
            float q = phase + (hind ? PI * 0.94 : 0.0) + (i % 2 == 0 ? 0.0 : 0.62), swing = pow(max(0.0, -sin(q)), 1.2);
            float2 a, e, w, h;
            if (!hind) {
                float t1 = 0.26 + 0.82 * cos(q), bend = 0.10 + 1.55 * swing, t2 = t1 - bend, t3 = t2 - 0.45 * bend - 0.10;
                a = float2(0.28, -0.05); e = a + 0.30 * limb(t1); w = e + 0.27 * limb(t2); h = w + 0.115 * limb(t3);
            } else {
                float t1 = 0.12 + 0.62 * cos(q), bend = 0.30 + 0.95 * swing, t2 = t1 - bend - 0.42, t3 = t2 + bend * 0.95 + 0.22;
                a = float2(-0.33, -0.02); e = a + 0.24 * limb(t1 + 0.42); w = e + 0.27 * limb(t2); h = w + 0.33 * limb(t3);
            }
            legs[i * 2] = float4(a, e); legs[i * 2 + 1] = float4(w, h);
        }
        out.fore0 = legs[0]; out.fore1 = legs[1]; out.fore2 = legs[2]; out.fore3 = legs[3];
        out.hind0 = legs[4]; out.hind1 = legs[5]; out.hind2 = legs[6]; out.hind3 = legs[7];
        return out;
    }

    inline float leg(float2 p, float4 upper, float4 lower, bool hind) {
        float d = hind ? bone(p, upper.xy, upper.zw, 0.135, 0.070) : bone(p, upper.xy, upper.zw, 0.088, 0.046);
        d = smin(d, bone(p, upper.zw, lower.xy, hind ? 0.062 : 0.041, 0.028), 0.035);
        return smin(d, bone(p, lower.xy, lower.zw, 0.027, 0.032), 0.016);
    }

    // 一支鹿角：主幹先往後再往上往前彎，三根往前的叉。
    inline float antler(float2 p, float2 root, float thin) {
        float2 a = root + float2(-0.120, 0.15), b = root + float2(-0.165, 0.34), c = root + float2(-0.085, 0.56), d = root + float2(0.050, 0.70);
        float r = bone(p, root, a, 0.024, 0.021);
        r = min(r, bone(p, a, b, 0.021, 0.018)); r = min(r, bone(p, b, c, 0.018, 0.014)); r = min(r, bone(p, c, d, 0.014, 0.008));
        r = min(r, bone(p, root + float2(-0.02, 0.05), root + float2(0.15, 0.15), 0.017, 0.008));
        r = min(r, bone(p, root + float2(-0.150, 0.25), root + float2(0.030, 0.40), 0.016, 0.008));
        r = min(r, bone(p, b + float2(0.020, 0.06), root + float2(-0.245, 0.60), 0.014, 0.007));
        return r - thin;
    }

    // 平面的距離場假裝成鼓起的立體：d 是距離、deep 是厚度；回傳朝畫面右上的月光、左上的極光、下方的雪光。
    inline float3 relief(float d, float2 g, float deep) {
        float m = length(g);
        float2 n = m > 1e-6 ? g / m : float2(0);
        float h = saturate(-d / deep); float side = sqrt(max(0.0, 1 - h * h));
        float3 v = float3(n * side, h);
        return float3(saturate(dot(v, normalize(float3(0.62, -0.62, 0.42)))), saturate(dot(v, normalize(float3(-0.60, -0.66, 0.35)))), saturate(v.y));
    }
    inline float3 relief(float d, float deep) { return relief(d, float2(dfdx(d), dfdy(d)), deep); }
    inline float ink(float d) { float2 g = float2(dfdx(d), dfdy(d)); return saturate(0.5 - d / max(length(g), 1e-5)); }

    struct Ink { float3 c; float a; };
    inline void lay(thread Ink &k, float3 c, float a) { k.c = mix(k.c, c, a); k.a = max(k.a, a); }

    inline float3 shade(float3 base, float d, float2 g, float deep, constant SnowView &V, float aurora) {
        float3 l = relief(d, g, deep);
        float rim = smoothstep(-0.075, -0.004, d);
        float3 sky = mix(float3(0.42, 0.56, 0.90), V.tones[1].rgb, 0.55);
        float3 c = base * (0.26 + 0.95 * l.x * float3(0.92, 0.97, 1.05) + (0.18 + 0.55 * aurora) * l.y * sky + 0.16 * l.z * float3(0.6, 0.75, 1.1));
        c += rim * (0.62 * pow(l.x, 2.0) * float3(0.80, 0.90, 1.0) + (0.22 + 0.55 * aurora) * pow(l.y, 2.0) * sky);
        return c;
    }
    inline float3 shade(float3 base, float d, float deep, constant SnowView &V, float aurora) {
        return shade(base, d, float2(dfdx(d), dfdy(d)), deep, V, aurora);
    }

    // 尾巴、臀、胸、腹、頸、頭是一整塊連續的曲面。
    inline float torso(float2 p, SleighOut in, float2 nod) {
        float body = bone(p, float2(-0.31, 0.035), float2(0.02, 0.0), 0.205, 0.175);
        body = smin(body, bone(p, float2(0.0, -0.015), float2(0.285, 0.015), 0.175, 0.215), 0.07);
        body = smin(body, bone(p, float2(0.33, 0.10), float2(0.545, 0.40) + nod, 0.155, 0.080), 0.085);
        body = smin(body, bone(p, float2(-0.47, 0.14), float2(-0.60, 0.17), 0.055, 0.020), 0.05);
        float head = bone(p, float2(0.580, 0.440) + nod, float2(0.775, 0.360) + nod, 0.094, 0.057);
        head = min(head, bone(p, float2(0.765, 0.365) + nod, float2(0.808, 0.347) + nod, 0.060, 0.056));
        body = smin(body, head, 0.05);
        body = smin(body, bone(p, float2(0.535, 0.50) + nod, float2(0.43, 0.545) + nod, 0.034, 0.012), 0.02);
        float near = min(leg(p, in.fore0, in.fore1, false), leg(p, in.hind0, in.hind1, true));
        return smin(body, near, 0.055);
    }
    // 用 2×2 像素的差分求法線，細腿與鹿角的稜線會變成鋸齒；放大時改成在四周各取一點。
    enum DeerPart { deerBack, deerBody, deerHorn };
    template <DeerPart part> inline float field(float2 p, SleighOut in, float2 nod, float thin) {
        if (part == deerBack) return min(leg(p, in.fore2, in.fore3, false), leg(p, in.hind2, in.hind3, true)) - thin;
        if (part == deerBody) return torso(p, in, nod) - thin;
        return antler(p, float2(0.575, 0.475) + nod, thin);
    }
    template <DeerPart part> inline float2 slope(float2 p, SleighOut in, float2 nod, float thin, float d) {
        float scale = in.more.y;
        if (scale < 34) return float2(dfdx(d), dfdy(d));
        float e = max(1.1 / scale, 0.011);
        return float2(field<part>(p + float2(e, 0), in, nod, thin) - field<part>(p - float2(e, 0), in, nod, thin),
                      field<part>(p - float2(0, e), in, nod, thin) - field<part>(p + float2(0, e), in, nod, thin));
    }

    inline Ink deer(SleighOut in, constant SnowView &V, bool lead) {
        float2 p = in.p; float aurora = V.drop.z, thin = max(0.0, 0.36 / in.more.y - 0.012);
        float3 hide = float3(0.56, 0.325, 0.180), pale = float3(0.90, 0.76, 0.58), horn = float3(0.66, 0.53, 0.38);
        Ink k = { float3(0), 0 };
        // 遠側的兩條腿與角暗一階。
        float2 nod = float2(0, in.more.x);
        float back = field<deerBack>(p, in, nod, thin);
        lay(k, shade(hide * 0.50, back, slope<deerBack>(p, in, nod, thin, back), 0.05, V, aurora * 0.4), ink(back));
        float2 poll = float2(0.575, 0.475) + nod;
        float far = antler(p, poll + float2(0.035, 0.03), thin);
        lay(k, horn * 0.55, ink(far));
        float body = field<deerBody>(p, in, nod, thin);
        float2 lean = slope<deerBody>(p, in, nod, thin, body);
        // 胸前的鬃毛、腹部與臀部是淺色的。
        float ruff = smoothstep(0.17, 0.02, bone(p, float2(0.42, -0.06), float2(0.585, 0.30) + nod, 0.05, 0.03));
        float belly = smoothstep(-0.06, -0.19, p.y) * smoothstep(0.36, 0.10, abs(p.x)) * 0.55, rump = smoothstep(0.17, 0.05, length(p - float2(-0.52, 0.06)));
        float3 coat = mix(hide, pale, saturate(0.80 * ruff + belly + 0.8 * rump));
        coat = mix(coat, hide * 0.42, smoothstep(-0.42, -0.62, p.y) * 0.75);
        coat *= 0.90 + 0.20 * vnoise(p * float2(26, 40));
        lay(k, shade(coat, body, lean, 0.17, V, aurora), ink(body));
        // 紅色的胸帶、背上的鞍帶與金鈴。
        float strap = abs(dot(p - float2(0.305, 0.02), normalize(float2(1, -0.42)))) - 0.028;
        strap = min(strap, abs(p.x + 0.02 + 0.10 * p.y) - 0.024);
        lay(k, shade(float3(0.78, 0.07, 0.08), body, lean, 0.17, V, aurora), ink(max(max(strap, -0.235 - p.y), body + 0.004)) * step(p.y, 0.30));
        if (in.more.y > 34) {
            float2 q = p - float2(0.305, 0.02), way = normalize(float2(0.42, 1));
            float along = dot(q, way), bell = length(float2(dot(q, float2(way.y, -way.x)), (fract(along / 0.085 + 0.5) - 0.5) * 0.085)) - 0.022;
            lay(k, V.gold.rgb * (0.75 + 0.6 * relief(bell, 0.02).x), ink(max(bell, body + 0.012)) * step(abs(along - 0.01), 0.19));
        }
        float close = field<deerHorn>(p, in, nod, thin);
        lay(k, shade(horn, close, slope<deerHorn>(p, in, nod, thin, close), 0.022, V, aurora), ink(close));
        // 眼睛與鼻子；領頭的是紅鼻子。
        lay(k, float3(0.02), ink(length(p - float2(0.655, 0.445) - nod) - 0.017));
        lay(k, lead ? float3(1.0, 0.16, 0.10) : float3(0.05, 0.03, 0.03), ink(length(p - float2(0.858, 0.365) - nod) - (lead ? 0.052 : 0.028)));
        return k;
    }

    inline Ink sleigh(SleighOut in, constant SnowView &V) {
        float2 p = in.p; float aurora = V.drop.z, thin = max(0.0, 0.5 / in.more.y - 0.012);
        float3 red = float3(0.74, 0.055, 0.075), gold = V.gold.rgb * float3(1.0, 0.92, 0.80), fur = float3(0.93, 0.94, 0.98);
        Ink k = { float3(0), 0 };
        // 遠側的滑板。
        float2 f = p - float2(0.07, 0.05);
        float far = min(bone(f, float2(-0.80, -0.36), float2(0.56, -0.36), 0.02, 0.02), max(abs(length(f - float2(0.56, -0.17)) - 0.19) - 0.02, 0.56 - f.x));
        lay(k, gold * 0.34, ink(far - thin));
        // 裝滿禮物的布袋：皺褶往袋口收。
        float sack = smin(length((p - float2(-0.44, 0.58)) * float2(1.0, 0.94)) - 0.37, length(p - float2(-0.30, 0.86)) - 0.23, 0.16);
        sack = smin(sack, bone(p, float2(-0.27, 1.02), float2(-0.20, 1.17), 0.055, 0.085), 0.06);
        float2 fold = p - float2(-0.25, 1.06);
        float crease = 0.82 + 0.18 * sin(atan2(fold.x, -fold.y) * 15);
        lay(k, shade(float3(0.52, 0.335, 0.19) * crease, sack, 0.30, V, aurora), ink(sack));
        float tie = max(abs(dot(p - float2(-0.255, 1.045), normalize(float2(0.42, 1)))) - 0.026, sack);
        lay(k, gold * 0.9, ink(tie));
        // 聖誕老人：身體、皮帶、頭、鬍子、帽子。
        float torso = bone(p, float2(0.08, 0.22), float2(0.11, 0.53), 0.235, 0.155);
        lay(k, shade(red, torso, 0.20, V, aurora), ink(torso));
        lay(k, float3(0.05, 0.04, 0.05), ink(max(abs(p.y - 0.37 + 0.10 * p.x) - 0.034, torso)));
        lay(k, gold, ink(max(sdBox(p - float2(0.265, 0.345), float2(0.045, 0.045), 0.01), torso)));
        float rein = min(bone(p, float2(0.14, 0.50), float2(0.34, 0.37), 0.075, 0.062), bone(p, float2(0.34, 0.37), float2(0.50, 0.43), 0.060, 0.052));
        lay(k, shade(red * 0.92, rein, 0.07, V, aurora), ink(rein));
        lay(k, fur * 0.85, ink(bone(p, float2(0.475, 0.42), float2(0.50, 0.43), 0.060, 0.060)));
        lay(k, float3(0.09, 0.08, 0.10), ink(length(p - float2(0.565, 0.455)) - 0.055));
        float face = length(p - float2(0.175, 0.755)) - 0.110;
        lay(k, shade(float3(0.93, 0.66, 0.53), face, 0.10, V, aurora), ink(face));
        float beard = smin(bone(p, float2(0.175, 0.695), float2(0.225, 0.575), 0.092, 0.055), length(p - float2(0.245, 0.715)) - 0.045, 0.03);
        lay(k, shade(fur, beard, 0.09, V, aurora), ink(beard));
        lay(k, float3(0.90, 0.40, 0.34), ink(length(p - float2(0.283, 0.752)) - 0.027));
        float cap = smin(bone(p, float2(0.145, 0.865), float2(0.05, 1.01), 0.100, 0.058), bone(p, float2(0.05, 1.01), float2(-0.085, 1.00), 0.055, 0.026), 0.05);
        lay(k, shade(red, cap, 0.10, V, aurora), ink(cap));
        float brim = min(bone(p, float2(0.055, 0.835), float2(0.265, 0.855), 0.040, 0.038), length(p - float2(-0.115, 0.985)) - 0.048);
        lay(k, shade(fur, brim, 0.04, V, aurora), ink(brim));
        // 揮著的手。
        float wave = 0.30 + 0.42 * sin(in.more.w * TAU);
        float2 shoulder = float2(0.10, 0.52), elbow = float2(0.375, 0.655), hand = elbow + 0.27 * float2(sin(wave), cos(wave)), wrist = mix(elbow, hand, 0.82);
        float arm = min(bone(p, shoulder, elbow, 0.080, 0.064), bone(p, elbow, wrist, 0.064, 0.056));
        lay(k, shade(red * 1.05, arm, 0.07, V, aurora), ink(arm));
        lay(k, fur * 0.92, ink(bone(p, wrist - 0.02 * float2(sin(wave), cos(wave)), wrist, 0.066, 0.066)));
        float2 palm = wrist + 0.085 * float2(sin(wave), cos(wave));
        float mitten = min(bone(p, palm, palm + 0.045 * float2(sin(wave), cos(wave)), 0.052, 0.046), bone(p, palm, palm + 0.075 * float2(sin(wave + 1.1), cos(wave + 1.1)), 0.026, 0.020));
        lay(k, float3(0.12, 0.10, 0.13) + 0.35 * relief(mitten, 0.05).x, ink(mitten));
        // 雪橇：靠背高、中間低、前面捲起；側板有金色的鑲邊與捲草。
        float top = 0.17 + 0.52 * pow(saturate((-p.x - 0.12) / 0.72), 1.9) + 0.44 * pow(saturate((p.x - 0.22) / 0.60), 2.1);
        float low = -0.13 + 0.34 * pow(saturate((-p.x - 0.38) / 0.46), 2.4) + 0.50 * pow(saturate((p.x - 0.30) / 0.52), 2.0);
        float hull = max(max((p.y - top) * 0.80, (low - p.y) * 0.80), max(p.x - 0.80, -0.83 - p.x));
        lay(k, shade(red * (0.86 + 0.20 * smoothstep(low, top, p.y)), hull, 0.16, V, aurora), ink(hull - 0.01));
        float seam = min(abs(p.y - top + 0.012), abs(p.y - low - 0.012)) * 0.80 - 0.024;
        float2 curl = float2(fract((p.x + 0.55) / 0.30) - 0.5, (p.y - mix(low, top, 0.50)) / 0.30);
        float leaf = max(abs(length(curl) - 0.24) - 0.035, -curl.y - 0.05) * 0.30;
        float trim = max(min(seam, max(leaf, abs(p.x) - 0.55)), hull - 0.012);
        trim = min(trim, abs(length(p - float2(0.775, 0.705)) - 0.082) - 0.026);
        trim = min(trim, abs(length(p - float2(-0.855, 0.735)) - 0.066) - 0.024);
        trim = min(trim, bone(p, float2(-0.52, -0.05), float2(-0.58, -0.37), 0.022, 0.018));
        trim = min(trim, bone(p, float2(0.30, -0.08), float2(0.36, -0.37), 0.022, 0.018));
        trim = min(trim, bone(p, float2(-0.92, -0.35), float2(0.60, -0.37), 0.020, 0.027));
        trim = min(trim, max(abs(length(p - float2(0.60, -0.17)) - 0.20) - 0.026, 0.60 - p.x));
        trim = min(trim, length(p - float2(0.60, 0.03)) - 0.036);
        lay(k, gold * (0.55 + 0.85 * relief(trim, 0.03).x + 0.25 * relief(trim, 0.03).y), ink(trim - thin));
        // 車頭的提燈。
        lay(k, float3(1.0, 0.86, 0.52) * 1.15, ink(length(p - float2(0.885, 0.62)) - 0.052));
        return k;
    }

    fragment float4 snow_sleigh_fragment(SleighOut in [[stage_in]], constant SnowView &V [[buffer(1)]], texture2d<float> matter [[texture(0)]]) {
        int kind = int(in.look.x); float shadow = in.look.y;
        Ink k;
        if (kind == 2) {
            k.c = mix(float3(0.62, 0.40, 0.20), V.gold.rgb, 0.35) * 0.8;
            k.a = smoothstep(1.0, 0.35, abs(in.p.y)) * 0.9;
        } else if (kind == 1) {
            k = sleigh(in, V);
        } else {
            k = deer(in, V, kind == 3);
        }
        if (k.a <= 0.003) discard_fragment();
        float2 world = scene_point(in.position.xy, V);
        // 還在遠處時被近處的樹擋住，也融進夜霧。
        float2 uv = (world + float2(0, V.frame.z)) / float2(V.frame.x, V.frame.y + 2 * V.frame.z);
        float cover = matter.sample(linearClamp, uv).g, depth = 0.40 + 0.62 * smoothstep(0.12, 0.70, in.more.z);
        float hide = shadow > 0.5 ? smoothstep(0.24, 0.30, cover) : smoothstep(depth, depth + 0.08, cover);
        k.c = mix(k.c, V.sky.rgb * 0.9 + k.c * 0.25, 0.55 * smoothstep(0.55, 0.08, in.more.z));
        k.c *= 1 - 0.25 * in.look.w;
        k.c = mix(k.c, float3(0.012, 0.018, 0.045), shadow * 0.96);
        float a = k.a * in.look.z * (1 - hide) * smoothstep(0.02, 0.3, vignette(world, V));
        return float4(softClip(k.c) * a, a);
    }
    """
}
