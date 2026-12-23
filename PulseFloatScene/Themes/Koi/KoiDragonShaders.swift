/// 爆點的龍與飛濺的水滴。畫在半浮點的前景層，亮處再由 `GlowPass` 暈開。
enum KoiDragonShaders {
    static let source = """
    struct KoiStrand {
        float4 setup;   // 0 龍身 1 鬚鬃 2 影子、每條的點數、整體不透明度、流動相位
        float4 tone;    // 顏色
        float4 rim;     // 邊緣色
    };
    struct KoiStrandOut {
        float4 position [[position]];
        float2 at;                    // 離頭的距離、−1…1 寬度
        float width;
        float alpha;
        float2 normal;
    };
    // 點：xy、半寬、不透明度。
    vertex KoiStrandOut koi_strand_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant KoiFrame &f [[buffer(0)]],
                                          constant float4 *points [[buffer(1)]], constant KoiStrand &s [[buffer(2)]]) {
        int count = int(s.setup.y), start = int(iid) * count, i = int(vid / 2);
        float side = vid % 2 == 0 ? -1.0 : 1.0;
        float4 p = points[start + i];
        float2 a = points[start + max(i - 1, 0)].xy, b = points[start + min(i + 1, count - 1)].xy;
        float2 along = normalize(b - a + float2(1e-5, 0)), n = float2(-along.y, along.x);
        // 龍身留出鬃與鰭的空間、影子留出模糊的空間。
        float room = s.setup.x < 0.5 ? 1.75 : s.setup.x > 1.5 ? 1.9 : 1.0;
        KoiStrandOut out;
        float2 q = p.xy + n * side * (p.z * room + (s.setup.x > 0.5 && s.setup.x < 1.5 ? 0.6 : 0.0));
        if (s.setup.x > 1.5) q += float2(9, 15);
        out.position = koi_clip(q, f);
        out.at = float2(float(i) * 3.3, side * room);
        out.width = p.z;
        out.alpha = p.w;
        out.normal = n;
        return out;
    }
    fragment float4 koi_strand_fragment(KoiStrandOut in [[stage_in]], constant KoiFrame &f [[buffer(0)]], constant KoiStrand &s [[buffer(2)]]) {
        float t = in.at.y, x = in.at.x, alpha = in.alpha * s.setup.z;
        if (s.setup.x > 1.5) return float4(0, 0, 0, 0.34 * (1 - smoothstep(0.35, 1.9, abs(t))) * alpha);
        if (s.setup.x > 0.5) {
            float core = 1 - smoothstep(0.35, 1.0, abs(t));
            return float4(mix(s.rim.rgb, s.tone.rgb, core), 1) * core * alpha;
        }
        float w = max(in.width, 0.2), aa = 1.0 / (w * f.world.z);
        const float2 sun = float2(-0.62, -0.78);
        float4 out = float4(0);
        // 體側的鬃毛：往後掠的火焰狀細毛。
        float a = abs(t);
        if (a > 0.85 && f.look.x > 0) {
            float hair = fract(x / 6.6 + a * 1.25);
            float flame = smoothstep(0.0, 0.75, hair) * smoothstep(1.0, 0.86, hair);
            float reach = 1.0 + 0.62 * hair;
            float cover = flame * smoothstep(reach, reach - 0.25, a);
            out = float4(mix(s.rim.rgb, s.tone.rgb, 0.45), 1) * cover * 0.80;
        }
        float cover = smoothstep(1.0 + aa, 1.0 - aa, a);
        if (cover > 0) {
            float up = sqrt(max(1 - t * t, 0.0));
            // 鱗：一片片重疊的弧，邊緣透光。
            float row = x / 3.4, lane = asin(clamp(t, -1.0, 1.0)) * 2.3;
            float shift = fmod(floor(row), 2.0) * 0.5;
            float2 g = float2(fract(row), fract(lane + shift) - 0.5);
            float arc = length(float2(g.x - 0.05, g.y * 1.15));
            float edge = smoothstep(0.42, 0.60, arc) * smoothstep(0.86, 0.62, arc);
            float plate = smoothstep(0.70, 0.05, arc);
            float facing = 0.5 + 0.5 * dot(in.normal, sun) * t;
            float3 c = mix(s.rim.rgb * 0.42, s.tone.rgb, 0.18 + 0.62 * up * (0.55 + 0.45 * plate));
            c *= 0.62 + 0.62 * facing * (0.4 + 0.6 * up);
            c += s.tone.rgb * edge * 0.42 * up;
            // 光沿著身體往尾巴流。
            float pulse = 0.5 + 0.5 * cos(x * 0.075 - s.setup.w);
            c += mix(s.tone.rgb, f.glint.rgb, 0.3) * pulse * pulse * pulse * 0.45 * up;
            c *= 1 - 0.55 * smoothstep(0.72, 1.0, a);
            // 背鰭：一排往後倒的鋸齒。
            float tooth = fract(x / 8.0), height = 0.50 * (1 - tooth) + 0.06;
            float crest = smoothstep(height + aa, height - aa, abs(t)) ;
            float3 flame = mix(s.rim.rgb, f.glint.rgb, 0.25 + 0.6 * tooth);
            c = mix(c, flame * (0.72 + 0.5 * tooth), crest * 0.82);
            c *= 1 - 0.45 * smoothstep(0.16, 0.0, abs(abs(t) - height)) * (1 - crest);
            out = float4(c, 1) * cover + out * (1 - cover);
        }
        return out * alpha;
    }

    // MARK: 龍頭、龍爪、水滴
    struct KoiMark {
        float4 place;   // xy、方向 xy
        float4 shape;   // 半長、半寬、種類（0 水滴 1 龍頭 2 左爪 3 右爪 4 光）、不透明度
        float4 tone;    // 顏色、離水高度
    };
    struct KoiMarkOut {
        float4 position [[position]];
        float2 at;
        float kind [[flat]];
        float alpha [[flat]];
        float3 tone [[flat]];
        float2 size [[flat]];
        float2 along [[flat]];
    };
    vertex KoiMarkOut koi_mark_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant KoiFrame &f [[buffer(0)]], constant KoiMark *marks [[buffer(1)]]) {
        const float2 corners[6] = { float2(-1, -1), float2(1, -1), float2(-1, 1), float2(-1, 1), float2(1, -1), float2(1, 1) };
        KoiMark m = marks[iid];
        float2 c = corners[vid % 6];
        KoiMarkOut out;
        out.position = koi_clip(m.place.xy + m.place.zw * c.x * m.shape.x + float2(-m.place.w, m.place.z) * c.y * m.shape.y, f);
        out.at = c;
        out.kind = m.shape.z;
        out.alpha = m.shape.w;
        out.tone = m.tone.rgb;
        out.size = m.shape.xy;
        out.along = m.place.zw;
        return out;
    }
    inline float koi_taper(float2 p, float2 a, float2 b, float ra, float rb) {
        float2 pa = p - a, ba = b - a;
        float h = saturate(dot(pa, ba) / dot(ba, ba));
        return length(pa - ba * h) - mix(ra, rb, h);
    }
    // 頭骨與吻部；q 以頭的半長為 1，+x 是前方，y 已取絕對值。
    inline float dragon_skull(float2 q) {
        float brow = length(q / float2(0.40, 0.33)) - 1;
        brow *= 0.33;
        float snout = sdBox(q - float2(0.46, 0), float2(0.36, 0.165), 0.12);
        float nose = length((q - float2(0.78, 0.09)) / float2(0.13, 0.12)) * 0.12 - 0.12;
        float jaw = koi_taper(q, float2(0.05, 0.24), float2(-0.38, 0.50), 0.13, 0.01);
        float d = smin(brow, snout, 0.16);
        d = smin(d, nose, 0.07);
        return smin(d, jaw, 0.08);
    }
    inline float dragon_horn(float2 q) {
        float d = koi_taper(q, float2(-0.08, 0.15), float2(-0.52, 0.34), 0.075, 0.058);
        d = min(d, koi_taper(q, float2(-0.52, 0.34), float2(-1.00, 0.30), 0.058, 0.014));
        d = min(d, koi_taper(q, float2(-0.45, 0.31), float2(-0.74, 0.60), 0.048, 0.012));
        return min(d, koi_taper(q, float2(-0.24, 0.22), float2(-0.36, 0.46), 0.042, 0.012));
    }
    fragment float4 koi_mark_fragment(KoiMarkOut in [[stage_in]], constant KoiFrame &f [[buffer(0)]]) {
        float4 out = float4(0);
        if (in.kind < 0.5) {
            // 水滴：小透鏡，邊緣亮、中間透，迎光一點高光。
            float2 q = float2(in.at.x, in.at.y);
            float d = length(q), aa = 1.4 / max(min(in.size.x, in.size.y) * f.world.z, 1.0);
            float cover = 1 - smoothstep(1 - aa, 1.0, d);
            float2 world = in.along * q.x + float2(-in.along.y, in.along.x) * q.y;
            float spark = exp(-dot(world - float2(-0.30, -0.38), world - float2(-0.30, -0.38)) * 11);
            float3 c = in.tone * (0.55 + 0.65 * d * d) + spark * 0.75;
            out = float4(c, 1) * cover * (0.62 + 0.38 * d);
            return out * in.alpha;
        }
        if (in.kind > 3.5) {
            float d = length(in.at);
            float g = pow(saturate(1 - d), 2.0);
            return float4(in.tone * g, g * 0.85) * in.alpha;
        }
        float aa = 1.0 / max(in.size.x * f.world.z, 1.0);
        const float2 sun = float2(-0.62, -0.78);
        float2 across = float2(-in.along.y, in.along.x);
        if (in.kind > 1.5) {
            // 龍爪：手臂往後收，三根勾爪張開。
            float2 q = float2(in.at.x, in.at.y * (in.kind < 2.5 ? -1.0 : 1.0));
            float d = koi_taper(q, float2(0.55, -0.85), float2(-0.10, -0.15), 0.20, 0.13);
            d = smin(d, koi_taper(q, float2(-0.10, -0.15), float2(0.22, 0.30), 0.12, 0.085), 0.08);
            float claw = koi_taper(q, float2(0.22, 0.30), float2(0.74, 0.34), 0.060, 0.008);
            claw = min(claw, koi_taper(q, float2(0.22, 0.32), float2(0.58, 0.74), 0.060, 0.008));
            claw = min(claw, koi_taper(q, float2(0.20, 0.32), float2(0.08, 0.86), 0.060, 0.008));
            float tuft = koi_taper(q, float2(-0.10, -0.15), float2(-0.90, 0.10), 0.12, 0.0);
            float3 c = in.tone * (0.62 + 0.5 * smoothstep(0.0, -0.12, d));
            out = float4(mix(in.tone, f.gold.rgb, 0.5) * 0.9, 1) * smoothstep(aa, -aa, tuft) * 0.7;
            float nails = smoothstep(aa, -aa, claw), arm = smoothstep(aa, -aa, d);
            out = float4(f.glint.rgb, 1) * nails + out * (1 - nails);
            out = float4(c, 1) * arm + out * (1 - arm);
            return out * in.alpha;
        }
        // 龍頭：俯視、左右對稱。
        float2 raw = float2(in.at.x * 1.05, in.at.y * in.size.y / in.size.x * 1.05);
        float2 q = float2(raw.x, abs(raw.y));
        float horn = dragon_horn(q), skull = dragon_skull(q);
        float horns = smoothstep(aa, -aa, horn);
        if (horns > 0) {
            float ring = 0.85 + 0.15 * cos(q.x * 46);
            float3 c = mix(f.glint.rgb, f.gold.rgb, 0.35) * ring * (0.62 + 0.45 * smoothstep(0.0, -0.05, horn));
            out = float4(c, 1) * horns;
        }
        // 頰邊的鬃：三束往後的火焰。
        float tuft = koi_taper(q, float2(-0.10, 0.27), float2(-0.62, 0.66), 0.10, 0.0);
        tuft = min(tuft, koi_taper(q, float2(-0.18, 0.18), float2(-0.86, 0.46), 0.11, 0.0));
        tuft = min(tuft, koi_taper(q, float2(-0.20, 0.05), float2(-0.98, 0.14), 0.13, 0.0));
        float tufts = smoothstep(aa, -aa, tuft) * (1 - horns);
        out = float4(mix(in.tone, f.glint.rgb, 0.25 + 0.4 * saturate(-q.x)) * (0.75 + 0.25 * cos(tuft * 90)), 1) * tufts + out * (1 - tufts);
        float cover = smoothstep(aa, -aa, skull);
        if (cover > 0) {
            float e = 0.02;
            float2 slope = float2(dragon_skull(q + float2(e, 0)) - skull, dragon_skull(q + float2(0, e)) - skull) / e;
            slope.y *= raw.y < 0 ? -1.0 : 1.0;
            float dome = saturate(-skull / 0.17);
            float3 n = normalize(float3(slope * (1 - dome) * 1.3, 0.55 + dome));
            float2 worldTilt = in.along * n.x + across * n.y;
            float lit = 0.50 + 0.62 * saturate(dot(float3(worldTilt, n.z), normalize(float3(sun, 0.9))));
            float3 c = in.tone * lit;
            // 眉骨、鼻樑、鼻孔。
            float brow = koi_taper(q, float2(0.30, 0.13), float2(-0.08, 0.27), 0.030, 0.050);
            c = mix(c, mix(f.glint.rgb, f.gold.rgb, 0.4), smoothstep(aa * 2, -aa * 2, brow) * 0.85);
            float ridge = koi_taper(q, float2(0.70, 0), float2(-0.10, 0), 0.020, 0.045);
            c = mix(c, c * 1.4 + 0.08, smoothstep(aa * 3, -aa * 2, ridge) * 0.6);
            c *= 1 - 0.75 * (1 - smoothstep(0.5, 1.1, length((q - float2(0.82, 0.095)) / float2(0.045, 0.030))));
            // 眼：暗的眼窩裡一點強光。
            float2 look = (q - float2(0.215, 0.215)) / float2(0.105, 0.058);
            float socket = 1 - smoothstep(0.85, 1.25, length(look));
            c = mix(c, f.deep.rgb * 0.5, socket * 0.92);
            float iris = 1 - smoothstep(0.50, 0.72, length(look));
            c = mix(c, f.glint.rgb * 1.7, iris);
            c *= 1 - 0.45 * smoothstep(0.045, 0.0, abs(skull + 0.012));
            out = float4(c, 1) * cover + out * (1 - cover);
        }
        return out * in.alpha;
    }
    """
}
