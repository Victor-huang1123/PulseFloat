/// 錦鯉：沿著脊椎展開的帶狀網格加上四片鰭，輪廓、花紋與鱗片都在 fragment 裡以身體座標計算。
enum KoiFishShaders {
    static let source = """
    struct KoiFish {
        float4 joints[14];  // 脊椎 xy、方向 xy；s 由 −0.06（吻端前）到 1.40（尾鰭末端）
        float4 look;        // 體長、不透明度、離水高度 0…1、水深 0…1
        float4 kind;        // 花色、種子、左右胸鰭的角度（弧度）
        float4 base, patch, accent;
        float4 extra;       // 發光、背鰭側擺、整體放大、焦散
    };
    struct KoiFishOut {
        float4 position [[position]];
        float2 body;                    // 帶子：s 與側向距離（以體長為 1）；鰭：0…1 長度與 −1…1 寬度
        float2 world;
        float2 axis;                    // 頭的方向
        uint part [[flat]];             // 0 身體、1…4 鰭
        uint id [[flat]];
    };

    constant int KOI_SEGMENTS = 26;
    inline float4 koi_joint(constant KoiFish &k, float s) {
        float x = clamp((s + 0.06) / 1.46 * 13.0, 0.0, 12.999);
        int i = int(x);
        float t = x - float(i);
        float2 p0 = k.joints[max(i - 1, 0)].xy, p1 = k.joints[i].xy, p2 = k.joints[i + 1].xy, p3 = k.joints[min(i + 2, 13)].xy;
        float2 p = 0.5 * (2 * p1 + (p2 - p0) * t + (2 * p0 - 5 * p1 + 4 * p2 - p3) * t * t + (3 * p1 - p0 - 3 * p2 + p3) * t * t * t);
        return float4(p, normalize(mix(k.joints[i].zw, k.joints[i + 1].zw, t) + float2(1e-5, 0)));
    }
    inline float koi_girth(float s) {
        float x = 1 - saturate(s / 0.31);
        return 0.122 * sqrt(max(1 - x * x, 0.0)) * mix(1.0, 0.21, smoothstep(0.30, 1.0, s));
    }
    inline float koi_tail(float s) { float q = saturate((s - 0.93) / 0.45); return 0.028 + 0.165 * pow(q, 0.80); }

    inline KoiFishOut koi_place(uint vid, uint iid, constant KoiFrame &f, constant KoiFish &k, float grow) {
        KoiFishOut out;
        out.id = iid;
        const float2 corners[6] = { float2(0, -1), float2(1, -1), float2(0, 1), float2(0, 1), float2(1, -1), float2(1, 1) };
        float2 c = corners[vid % 6], p;
        float size = k.look.x * k.extra.z;
        out.axis = -k.joints[4].zw;
        if (vid < 24) {
            uint fin = vid / 6;
            bool front = fin < 2;
            float side = fin % 2 == 0 ? -1.0 : 1.0, s = front ? 0.235 : 0.56;
            float4 j = koi_joint(k, s);
            float angle = front ? (fin == 0 ? k.kind.z : k.kind.w) : 0.45 + 0.35 * (fin == 2 ? k.kind.z : k.kind.w);
            float2 back = j.zw, across = float2(-back.y, back.x) * side;
            float2 along = back * cos(angle) + across * sin(angle), wide = float2(-along.y, along.x) * side;
            float reach = front ? 0.27 : 0.13, spread = front ? 0.115 : 0.055;
            float2 root = j.xy + across * koi_girth(s) * 0.72 * size;
            p = root + (along * (c.x * (1 + grow) - grow * 0.5) * reach + wide * c.y * spread * (1 + grow)) * size;
            out.body = float2(c.x * (1 + grow) - grow * 0.5, c.y * (1 + grow));
            out.part = fin + 1;
        } else {
            uint segment = (vid - 24) / 6;
            float s = -0.06 + 1.45 * (float(segment) + c.x) / float(KOI_SEGMENTS);
            float4 j = koi_joint(k, s);
            float wide = (s > 0.93 ? max(koi_girth(s), koi_tail(s)) : koi_girth(s)) + 0.035 + 0.10 * grow;
            p = j.xy + float2(-j.w, j.z) * c.y * wide * size;
            out.body = float2(s, c.y * wide);
            out.part = 0;
        }
        out.world = p;
        return out;
    }

    // 尾鰭：兩片葉、中間分叉；回傳覆蓋率。
    inline float koi_tail_cover(float2 b, float soft) {
        float q = (b.x - 0.93) / 0.45, d = abs(b.y);
        if (q < 0 || q > 1.02) return 0;
        float notch = 0.125 * pow(saturate((q - 0.42) / 0.58), 0.85);
        float outer = koi_tail(b.x) * (1 - 0.10 * smoothstep(0.8, 1.0, q));
        return smoothstep(-soft, soft, outer - d) * smoothstep(-soft, soft, d - notch + soft * step(q, 0.42) * 2) * smoothstep(0.0, 0.05, q) * smoothstep(1.02, 0.94, q);
    }
    inline float koi_fin_cover(float2 b, float soft) {
        if (b.x < 0) return 0;
        float reach = 1 - 0.20 * b.y * b.y - 0.16 * b.y;
        float open = 0.20 + 0.80 * pow(saturate(b.x), 0.75);
        return smoothstep(-soft, soft, open - abs(b.y)) * smoothstep(-soft, soft, reach - b.x);
    }

    // MARK: 影子
    vertex KoiFishOut koi_shadow_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant KoiFrame &f [[buffer(0)]], constant KoiFish *fish [[buffer(1)]]) {
        constant KoiFish &k = fish[iid];
        KoiFishOut out = koi_place(vid, iid, f, k, 0.7);
        // 光從左上斜射：離池底越高，影子越遠。
        out.world += float2(4.5, 6.5) * (0.55 + 0.75 * (1 - k.look.w) + 1.6 * k.look.z);
        out.position = koi_clip(out.world, f);
        return out;
    }
    fragment float4 koi_shadow_fragment(KoiFishOut in [[stage_in]], constant KoiFish *fish [[buffer(1)]]) {
        constant KoiFish &k = fish[in.id];
        float soft = 0.045 + 0.05 * (1 - k.look.w) + 0.06 * k.look.z, cover;
        if (in.part == 0) {
            float s = clamp(in.body.x, 0.0, 1.0), past = max(max(-in.body.x, in.body.x - 1.0), 0.0);
            cover = smoothstep(-soft, soft * 0.7, koi_girth(s) - length(float2(past, in.body.y))) * 0.62;
            cover = max(cover, 0.30 * koi_tail_cover(in.body, soft));
        } else {
            cover = koi_fin_cover(in.body, 0.35) * 0.20;
        }
        return float4(0, 0, 0, cover * k.look.y);
    }

    // MARK: 魚身
    vertex KoiFishOut koi_fish_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant KoiFrame &f [[buffer(0)]], constant KoiFish *fish [[buffer(1)]]) {
        KoiFishOut out = koi_place(vid, iid, f, fish[iid], 0.0);
        out.position = koi_clip(out.world, f);
        return out;
    }

    // 花紋：s 沿著身體、t 橫過背部（−1…1）。
    inline float3 koi_pattern(constant KoiFish &k, float s, float t) {
        float seed = k.kind.y * 97.0;
        int type = int(k.kind.x);
        float2 q = float2(s * 4.6 + seed, t * 0.75 + seed * 0.37);
        float n = fbm(q, 2) / 0.75, m = fbm(q * 2.3 + 11, 2) / 0.75;
        float3 c = k.base.rgb;
        if (type == 0) {            // 紅白
            c = mix(c, k.patch.rgb, smoothstep(0.47, 0.50, n + 0.10 * smoothstep(0.35, 0.1, s) - 0.4 * smoothstep(0.88, 1.0, s) - 0.45 * smoothstep(0.06, 0.0, s)));
        } else if (type == 1) {     // 大正三色
            c = mix(c, k.patch.rgb, smoothstep(0.48, 0.51, n - 0.45 * smoothstep(0.06, 0.0, s)));
            c = mix(c, k.accent.rgb, smoothstep(0.62, 0.65, m) * smoothstep(0.22, 0.28, s));
        } else if (type == 2) {     // 昭和三色
            c = mix(k.accent.rgb, c, smoothstep(0.55, 0.58, m));
            c = mix(c, k.patch.rgb, smoothstep(0.50, 0.53, n));
        } else if (type == 3) {     // 黃金：整尾金屬光
            c = mix(c, k.patch.rgb, 0.35 * abs(t) + 0.25 * smoothstep(0.5, 1.0, s));
        } else if (type == 4) {     // 淺蔥：背上藍灰、兩側緋紅
            c = mix(c, k.accent.rgb, smoothstep(0.86, 0.60, abs(t)) * smoothstep(0.08, 0.20, s) * 0.92);
            c = mix(c, k.patch.rgb, smoothstep(0.70, 0.86, abs(t)) * smoothstep(0.05, 0.2, s));
        } else if (type == 5) {     // 丹頂：只有頭上一輪紅
            float2 d = float2((s - 0.145) / 0.072, t / 0.62);
            c = mix(c, k.patch.rgb, 1 - smoothstep(0.86, 1.02, length(d)));
        } else {                    // 黃寫：墨地黃斑
            c = mix(k.accent.rgb, k.patch.rgb, smoothstep(0.44, 0.47, n));
        }
        return c;
    }

    fragment float4 koi_fish_fragment(KoiFishOut in [[stage_in]], constant KoiFrame &f [[buffer(0)]], constant KoiFish *fish [[buffer(1)]],
                                      texture2d<float> tile [[texture(0)]]) {
        constant KoiFish &k = fish[in.id];
        float size = k.look.x * k.extra.z, aa = 0.8 / max(size * f.world.z, 1.0);
        const float2 sun = float2(-0.62, -0.78);
        float s = in.body.x, d = in.body.y;
        float under = 1 - k.look.z;
        float4 out = float4(0);
        float3 finTone = mix(k.base.rgb, k.patch.rgb, int(k.kind.x) == 4 ? 0.8 : 0.12);
        if (int(k.kind.x) == 6 || int(k.kind.x) == 2) finTone = mix(finTone, k.accent.rgb, 0.35);
        if (in.part > 0) {
            float cover = koi_fin_cover(in.body, aa * (in.part < 3 ? 7 : 14));
            float rays = 0.5 + 0.5 * cos(in.body.y / (0.25 + 0.75 * s) * 19);
            float a = cover * (0.72 - 0.38 * s) * (0.72 + 0.28 * rays);
            float3 c = mix(finTone, k.patch.rgb, 0.5 * smoothstep(0.35, 0.0, s) * step(k.kind.x, 2.5)) * (0.72 + 0.28 * rays);
            out = float4(c, 1) * a;
        } else {
            float girth = koi_girth(clamp(s, 0.0, 1.0));
            float tail = koi_tail_cover(in.body, aa * 1.4);
            if (tail > 0) {
                float q = (s - 0.93) / 0.45;
                float rays = 0.5 + 0.5 * cos(d / max(koi_tail(s), 0.02) * 21 + 1.5 * q);
                float a = tail * (0.92 - 0.52 * q) * (0.74 + 0.26 * rays);
                out = float4(finTone * (0.70 + 0.32 * rays) * (1.05 - 0.2 * q), 1) * a;
            }
            // 鬚：吻端兩側兩根細線。
            if (s < 0.03 && f.look.x > 0) {
                float bar = abs(abs(d) - (0.030 + max(0.03 - s, 0.0) * 0.55));
                float a = smoothstep(aa * 1.2, 0.0, bar) * smoothstep(-0.055, -0.03, s) * 0.55;
                out = float4(k.base.rgb * 0.8, 1) * a;
            }
            float cover = s < 0 ? 0 : smoothstep(-aa, aa, girth - abs(d)) * smoothstep(1.02, 0.97, s);
            if (cover > 0) {
                float t = clamp(d / max(girth, 1e-3), -1.0, 1.0);
                float3 c = koi_pattern(k, s, t);
                // 鱗：交錯的弧，只在背上，頭是光滑的。
                float scaly = smoothstep(0.24, 0.30, s) * smoothstep(1.0, 0.9, s);
                float row = s * 25, lane = d * 58;
                float shift = fmod(floor(row), 2.0) * 0.5;
                float2 g = float2(fract(row), fract(lane + shift) - 0.5);
                float arc = length(float2(g.x - 0.15, g.y * 1.25));
                float groove = smoothstep(0.52, 0.64, arc) * scaly * smoothstep(0.5, 1.6, size * f.world.z / 58);
                bool net = int(k.kind.x) == 4;
                c *= 1 - groove * (net ? 0.45 : 0.17);
                if (net) c += (1 - smoothstep(0.1, 0.45, arc)) * scaly * 0.10 * (1 - abs(t));
                // 圓柱狀的身體：側面暗、朝天光的一側亮。
                float2 side = float2(-in.axis.y, in.axis.x) * -1.0;
                float facing = dot(side, sun) * t;
                float up = sqrt(max(1 - t * t, 0.0));
                c *= 0.46 + 0.50 * up + 0.24 * facing;
                float gloss = exp(-pow((t - 0.30 * dot(side, sun)) / 0.20, 2.0)) * smoothstep(0.02, 0.12, s) * smoothstep(1.0, 0.5, s);
                bool metal = int(k.kind.x) == 3;
                c += mix(f.sky.rgb, float3(1, 0.96, 0.88), 0.55) * gloss * (metal ? 0.42 : 0.20) * (1 - 0.4 * groove);
                // 鰓蓋與眼。
                float gill = abs(length(float2((s - 0.10) * 1.0, d * 0.9)) - 0.115);
                c *= 1 - 0.24 * smoothstep(0.008, 0.0, gill) * step(0.12, s);
                float eye = length(float2((s - 0.085) / 0.017, (abs(d) - girth * 0.80) / 0.014));
                c = mix(c, float3(0.02, 0.02, 0.03), smoothstep(1.2, 0.8, eye) * 0.9);
                // 背鰭：沿著背脊、順著游動側倒的薄帆。
                float along = (s - 0.34) / 0.34;
                if (along > 0 && along < 1) {
                    float sail = k.extra.y * 0.045 * along;
                    float w = 0.010 + 0.016 * sin(along * PI) ;
                    float fin = smoothstep(w + aa, w - aa, abs(d - sail)) * smoothstep(0.0, 0.08, along) * smoothstep(1.0, 0.8, along);
                    c = mix(c, finTone * (0.80 + 0.22 * cos(s * 210)), fin * 0.55);
                    c *= 1 - 0.22 * smoothstep(0.014, 0.0, abs(d - sail - 0.022)) * fin;
                }
                out = float4(c, 1) * cover + out * (1 - cover);
            }
        }
        if (out.a <= 0.001) discard_fragment();
        // 水裡的光：焦散也落在背上，越深越染上水色。
        float net = under > 0 ? koi_caustic(tile, in.world * 1.1 + 9, f) * k.extra.w : 0;
        out.rgb *= 1 + 0.55 * net * under;
        float murk = under * (0.08 + 0.34 * k.look.w);
        out.rgb = mix(out.rgb, f.shallow.rgb * 0.55 * out.a, murk);
        out.rgb = mix(out.rgb, f.gold.rgb * 1.35 * out.a, k.extra.x);
        return out * k.look.y;
    }
    """
}
