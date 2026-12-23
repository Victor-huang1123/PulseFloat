/// 錶芯的金屬：分析式攝影棚（兩片柔光箱、一條長燈、兩側的邊光）與各種打磨。
enum WatchMetalShaders {
    /// 反射方向打到燈架平面上的哪裡，就看到哪一盞燈；燈在有限的距離，平面上的反光才會有漸層。
    static let studio = """
    struct Studio { float3 key, room; };

    inline float softbox(float2 q, float2 center, float2 half_, float soft) {
        float2 d = abs(q - center) - half_;
        return smoothstep(soft, -soft, max(d.x, d.y));
    }

    inline Studio watch_studio(float3 p, float3 r, float rough, constant WatchScene &u) {
        Studio s;
        float h = max(r.z, 0.03), reach = 12.5 - p.z * 0.5, soft = 0.5 + rough * 11;
        float2 q = p.xy + r.xy / h * reach;
        float facing = smoothstep(-0.02, 0.22, r.z), spread = 1 / (1 + rough * 0.9);
        float key = softbox(q, float2(-6.0, 9.4), float2(8.0, 3.8), soft) * 3.2;
        float strip = softbox(q, float2(1.0, 2.2), float2(15, 0.40), soft * 0.55) * 2.0;
        float fill = softbox(q, float2(14.5, 3.0), float2(3.6, 6.0), soft) * 1.8;
        s.key = u.tint[0].rgb * (key + strip) * facing * spread;
        s.room = u.tint[1].rgb * fill * facing * spread;
        // 低角度的邊光：只有倒角、齒面與圓頂看得到，轉角處一閃而過。
        float low = 1 - smoothstep(0.22, 0.75, r.z);
        float2 d = normalize(r.xy + 1e-5);
        float w = 0.05 + rough * 0.5;
        s.key += u.tint[0].rgb * 3.8 * low * smoothstep(0.80 - w, 0.88 + w, dot(d, float2(-0.60, 0.80)));
        s.room += u.tint[1].rgb * 1.7 * low * smoothstep(0.90 - w, 0.95 + w, dot(d, float2(0.94, -0.34)));
        s.room += u.tint[0].rgb * 0.55 * low * smoothstep(0.70 - w, 0.95 + w, dot(d, float2(-0.1, -1.0)));
        // 房間：上暗下更暗，留一點冷色的底。
        s.room += mix(float3(0.018, 0.021, 0.028), float3(0.085, 0.094, 0.112), saturate(r.y * 0.5 + 0.35 + 0.25 * r.z));
        return s;
    }

    """

    static let surfaces = """
    // 沿 across 方向散開的細刮痕：同一點看到一排不同傾斜的小鏡面。
    inline Studio watch_brushed(float3 p, float3 v, float3 n, float3 across, float spread, float rough, constant WatchScene &u) {
        Studio sum; sum.key = 0; sum.room = 0;
        int taps = int(u.fine.x);
        float total = 0;
        for (int i = 0; i < taps; i++) {
            float k = (float(i) + 0.5) / float(taps) * 2 - 1, w = 1 - 0.65 * abs(k);
            float3 m = normalize(n + across * (k * spread));
            Studio s = watch_studio(p, reflect(-v, m), rough, u);
            sum.key += s.key * w; sum.room += s.room * w; total += w;
        }
        sum.key /= total; sum.room /= total;
        return sum;
    }

    inline float watch_shadow(float3 p, float3 n, constant WatchScene &u, depth2d<float> map, float2 pixel) {
        constexpr sampler compare(filter::linear, address::clamp_to_edge, compare_func::less_equal);
        int taps = int(u.look.z);
        if (taps == 0) return 1;
        float3 q = p + n * 0.05;
        float2 uv = float2(dot(q, u.lightRight.xyz) * u.lightRight.w, -dot(q, u.lightUp.xyz) * u.lightUp.w) * 0.5 + 0.5;
        float z = 0.5 - 0.5 * dot(q, u.lightDir.xyz) * u.lightDir.w - 0.0012;
        float2 size = float2(u.lightRight.w, u.lightUp.w) * 0.5 * 0.16;
        float a = hash21(pixel) * TAU, lit = 0;
        for (int i = 0; i < taps; i++) {
            float r = sqrt((float(i) + 0.5) / float(taps)), t = a + float(i) * 2.39996;
            lit += map.sample_compare(compare, uv + float2(cos(t), sin(t)) * r * size, z);
        }
        return lit / float(taps);
    }

    inline float watch_occlusion(float3 p, float3 n, constant WatchScene &u, texture2d<float> heights) {
        if (u.look.w <= 0) return 1;
        float2 at = p.xy + n.xy * 0.22, uv = float2(at.x / HEIGHT_HALF.x, -at.y / HEIGHT_HALF.y) * 0.5 + 0.5;
        float2 near = heights.sample(mipClamp, uv, level(2.2)).rg, wide = heights.sample(mipClamp, uv, level(3.9)).rg;
        float z = p.z + 1;
        float o = max(0.0, near.r - z * near.g) * 0.95 + max(0.0, wide.r - z * wide.g) * 0.75;
        return mix(1.0, exp(-o * 1.7), u.look.w);
    }

    fragment WatchPixel watch_fragment(WatchOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]], constant WatchScene &u [[buffer(1)]],
                                       constant float4 *levels [[buffer(3)]], depth2d<float> shadows [[texture(0)]], texture2d<float> heights [[texture(1)]]) {
        float3 p = in.world, n = normalize(in.normal), v = normalize(u.eye.xyz - p);
        int mat = in.code / 4, facet = in.code % 4;
        float seed = in.pose.x, detail = u.fine.z;
        float2 rel = p.xy - in.center.xy, radial = normalize(rel + 1e-5);
        float3 f0 = float3(0.60, 0.61, 0.63), across = float3(radial, 0), emit = 0;
        float rough = 0.10, spread = 0, gain = 1, gleam = facet == 1 ? 1.0 : (facet == 2 ? 0.9 : 0.42);
        float amount = audio.clock.w, grain = detail * smoothstep(40.0, 72.0, u.fine.y);

        if (mat == MAT_BRIDGE || mat == MAT_COMB) {
            f0 = float3(0.66, 0.67, 0.69);
            if (facet == 0 && mat == MAT_BRIDGE) {
                // 日內瓦波紋：每一道是微微傾斜的圓弧切面，帶著細刷紋。
                float2 dir = float2(0.80, 0.60);
                float2 q = in.local.xy + 0.02 * in.local.yx * in.local.y;
                float s = dot(q, dir) / 0.46;
                float f = fract(s) - 0.5;
                n = normalize(n + float3(dir * f * 0.17 * detail, 0));
                gain = 0.92 + 0.16 * grain * (vnoise(float2(s * 34, dot(q, float2(-dir.y, dir.x)) * 0.8)) - 0.5);
                across = float3(dir, 0); spread = 0.10; rough = 0.16;
                float line = fwidth(s) + 0.03;
                gain *= 1 - 0.16 * detail * smoothstep(0.5 - line, 0.5, abs(f));
            } else if (facet == 2) { rough = 0.30; gain = 0.55; }
            else { rough = 0.035; }
            if (mat == MAT_COMB) {
                float level = seed;
                if (facet == 0) { rough = 0.14; spread = 0.10; across = float3(1, 0, 0); }
                // 齒尖回火的漸層，接著是配色的光。
                float hot = smoothstep(0.62, 1.0, in.t), x = saturate((p.x + 11.05) / 22.2);
                float3 tone = toLinear(palette3(audio.color, x));
                gain = mix(0.85, 0.55, in.t) * (0.45 + 0.55 * smoothstep(0.0, 0.3, in.t));
                f0 = mix(f0, float3(0.55, 0.57, 0.70), in.t * 0.6);
                float glow = pow(level, 1.25) * (0.75 + 0.25 * amount);
                emit = tone * glow * (0.05 + 2.6 * hot * hot + 0.30 * smoothstep(0.2, 1.0, in.t));
                gleam = 0.3;
            }
        } else if (mat == MAT_PLATE) {
            f0 = float3(0.165, 0.175, 0.20);
            if (facet == 0) {
                // 珍珠紋：一顆顆重疊的圓形磨痕，後磨的蓋在上面。
                const float pitch = 0.34, radius = 0.245;
                float2 cell = in.local.xy / float2(pitch, pitch * 0.87), best = 0;
                float2 id = floor(cell + 0.5);
                float order = -1, edge = 1;
                for (int j = -1; j <= 1; j++) for (int i = -1; i <= 1; i++) {
                    float2 g = id + float2(i, j);
                    float2 c = float2((g.x + fract(g.y * 0.5)) * pitch, g.y * pitch * 0.87);
                    float d = length(in.local.xy - c), rank = g.y * 100 + g.x + 1e4;
                    if (d < radius && rank > order) { order = rank; best = in.local.xy - c; edge = d / radius; }
                }
                across = float3(normalize(best + 1e-5), 0);
                spread = 0.26 * detail; rough = 0.24;
                gain = 1 - 0.12 * detail * smoothstep(0.86, 1.0, edge);
            } else if (facet == 1) { rough = 0.04; f0 = float3(0.55, 0.56, 0.59); }
            else { rough = 0.30; gain = 0.55; }
        } else if (mat == MAT_GILT || mat == MAT_DRUM) {
            f0 = mat == MAT_GILT ? float3(1.0, 0.53, 0.27) : float3(0.34, 0.25, 0.19);
            if (facet == 0) { spread = mat == MAT_GILT ? 0.24 : 0.30; rough = 0.08; gain = (mat == MAT_GILT ? 1.05 : 0.8) * (1 + 0.22 * grain * (vnoise(float2(length(rel) * 46, seed * 9)) - 0.5)); }
            else if (facet == 2) { rough = 0.20; gain = 0.60; }
            else { rough = 0.035; f0 = float3(1.0, 0.70, 0.46); gain = 1.25; }
        } else if (mat == MAT_STEEL) {
            f0 = float3(0.56, 0.57, 0.60);
            if (facet == 0) { spread = 0.30; rough = 0.10; gain = 0.95 + 0.25 * grain * (vnoise(float2(length(rel) * 60, seed * 9)) - 0.5); }
            else if (facet == 2) { rough = 0.18; gain = 0.7; }
        } else if (mat == MAT_BLUED) {
            float c = saturate(dot(n, v));
            f0 = mix(float3(0.20, 0.06, 0.46), float3(0.020, 0.095, 0.62), smoothstep(0.25, 0.95, c));
            rough = 0.06; gain = 1.35;
            if (facet == 0) {
                spread = 0.10;
                float slot = 0.038, y = abs(in.local.y), aa = fwidth(in.local.y) + 1e-4;
                float inside = smoothstep(slot + aa, slot - aa, y);
                float lip = smoothstep(slot + 0.03, slot + aa, y) * (1 - inside);
                gain *= 1 - 0.93 * inside; gain += lip * 0.9;
            }
        } else if (mat == MAT_RUBY) {
            f0 = float3(0.075, 0.045, 0.05); rough = 0.03;
        } else if (mat == MAT_GOLD) {
            f0 = float3(1.0, 0.72, 0.38);
            if (facet == 0) { spread = 0.26; rough = 0.10; } else if (facet == 2) { rough = 0.16; gain = 0.7; } else { rough = 0.04; }
        } else if (mat == MAT_SPRING) {
            f0 = float3(0.36, 0.46, 0.74); rough = 0.08; gain = 1.1; gleam = 0.5;
        }

        // 圓刷紋的扇形高光：刮痕垂直於主燈的那兩道扇面亮，其餘沉下去。
        if (facet == 0 && (mat == MAT_GILT || mat == MAT_STEEL || mat == MAT_GOLD || mat == MAT_DRUM)) {
            float fan = abs(dot(radial, float2(-0.60, 0.80)));
            gain *= 0.62 + 1.25 * pow(fan, 5.0) + 0.35 * pow(1 - fan, 4.0);
        }

        Studio s = spread > 0 ? watch_brushed(p, v, n, across, spread, rough, u) : watch_studio(p, reflect(-v, n), rough, u);
        float shadow = watch_shadow(p, normalize(in.normal), u, shadows, in.position.xy), open = watch_occlusion(p, normalize(in.normal), u, heights);
        float nv = saturate(dot(n, v));
        float3 fresnel = f0 + (1 - f0) * pow(1 - nv, 5.0) * 0.8;
        float3 light = s.key * mix(0.16, 1.0, shadow) * mix(0.45, 1.0, open) + s.room * open;
        float3 c = light * fresnel * gain;

        if (mat == MAT_RUBY) {
            // 光從左上進去，在對面的內壁聚成一彎亮紅。
            float2 side = normalize(n.xy + 1e-5);
            float inner = pow(saturate(0.5 - 0.5 * dot(side, float2(-0.60, 0.80))), 2.0) * (1 - n.z * n.z);
            float flash = u.balance.w * smoothstep(0.30, 0.65, fract(in.center.x * 0.371 + audio.snaps[0].w));
            float3 body = float3(0.62, 0.012, 0.055);
            c += body * (0.16 + 0.95 * inner) * mix(0.35, 1.0, open) + body * flash * 1.6;
            emit += float3(1.0, 0.05, 0.13) * flash * 0.9;
        }

        // 音梳的光照在上方的金屬。
        if (mat != MAT_COMB && u.balance.z > 0) {
            float x = saturate((p.x + 11.05) / 22.2), at = x * 55;
            int i = int(at), j = min(i + 1, 55);
            float l = mix(levels[i / 4][i % 4], levels[j / 4][j % 4], fract(at));
            float tip = -4.1 + 2.9 * l, d = max(0.0, p.y - tip);
            float catchLight = facet == 0 ? 0.34 : 0.34 + 1.1 * saturate(-n.y);
            c += toLinear(palette3(audio.color, x)) * fresnel * l * l * catchLight * exp(-d * 0.85) * open;
        }

        // 沿輪系奔跑的反光：像有人提著一盞窄燈走過。
        float run = 0;
        for (int k = 0; k < 4; k++) { float d = p.x - u.glintX[k] + 0.12 * p.y; run += u.glintS[k] * (exp(-d * d * 2.4) + 0.45 * exp(-abs(d) * (d < 0 ? 0.55 : 3.0))); }
        float3 gleamTone = mix(float3(1.0), u.tint[2].rgb, 0.35);
        c += gleamTone * fresnel * run * gleam * 3.2 * mix(0.4, 1.0, open);
        // hi-hat：齒輪的齒上零星的一點光，每一點都是柔邊的。
        if (facet != 0 && detail > 0 && (mat == MAT_GILT || mat == MAT_STEEL || mat == MAT_GOLD)) {
            float2 grid = p.xy * 3.2, inCell = fract(grid) - 0.5;
            float falloff = exp(-dot(inCell, inCell) * 9);
            for (int k = 0; k < 6; k++) {
                float e = audio.snaps[k].y * exp(-audio.snaps[k].x / 0.05);
                if (e < 0.02) continue;
                float spark = step(0.90, hash21(floor(grid) + audio.snaps[k].w * 91)) * falloff;
                c += spark * e * amount * 4.5 * (f0 + 0.15);
            }
        }

        // 張力：燈光收到擺輪上；爆點的瞬間全部打開。
        float spot = smoothstep(4.6, 1.6, length(p.xy - u.balance.xy));
        c *= mix(1.0, 0.045 + 1.15 * spot, u.look.y) * (1 + u.fine.w);
        c += emit * mix(1.0, 0.35, u.look.y);

        float peak = max(c.r, max(c.g, c.b));
        float3 over = c * smoothstep(1.1, 3.0, peak) * 0.34 + emit * 0.42;
        // 大部分依最亮的通道壓縮：金與藍的高光才不會洗成灰白；再壓一點暗部，讓深處沉下去。
        float3 even = 1 - exp(-c * 1.12);
        float3 kept = c * ((1 - exp(-peak * 1.12)) / max(peak, 1e-4));
        c = mix(even, kept, 0.72);
        c = toSRGB(c * mix(0.62, 1.0, smoothstep(0.0, 0.34, max(c.r, max(c.g, c.b)))));
        float2 view = audio.view.xy / audio.view.z;
        float m = edge_mask(in.position.xy / audio.view.z, view, 5);
        WatchPixel out;
        out.color = dither(float4(c, 1) * m, in.position.xy);
        out.glow = float4(min(over, 6.0) * m, 1);
        return out;
    }
    """
}
