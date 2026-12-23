/// 液態金屬的 MSL。幾何、攝影棚與材質都是解析函數，沒有任何貼圖。
enum LiquidShader {
    static let source = GPUShader("""
    // 與 Swift 的 LiquidBall 逐位元相同。長度單位：視窗高度 = 1，y 向上，z 朝向觀看者。
    struct LiquidBall {
        float4 body;    // x、y、z、半徑
        float4 shape;   // 長軸方向 cos、sin，1 / 長軸半徑，1 / 短軸半徑
        float4 look;    // 配色位置、毛細波幅度、外接球半徑、漣漪在這顆上的比例
    };
    struct LiquidRipple {
        float4 ring;    // 中心 x、y、波前半徑、振幅
        float4 wave;    // 弧度／長度、波包往內的寬度、波包往外的寬度、保留
    };
    struct LiquidUniforms {
        float4 view;     // 中心 px x、y、每 px 的長度、邊緣淡出寬度
        float4 surface;  // 融合寬度 k、液滴數、漣漪數、畫質（0 低、1 中、2 高、3 高＋4 倍取樣）
        float4 lights;   // 主燈左右擺動、前後擺動、鼓點增亮、薄膜干涉強度
        float4 material; // 粗糙度、曝光、金屬染色、陰影強度
        float4 phase0;   // 毛細駐波的時間係數（−1…1）；w 是張力讓波紋變細的比例
        float4 phase1;
        float4 key, fill, rim, metal; // 線性色彩：主燈、側燈與地板、背光、金屬本色
        LiquidRipple ripples[8];
    };

    struct LiquidField { float d; float3 g; float3 look; float curve; };

    // 指數 smooth union：和順序無關，靠近時先互相隆起再長出頸部；梯度直接由權重得到，不必差分。
    inline LiquidField liquidField(float3 p, uint mask, constant LiquidBall *balls, float k) {
        float sum = 1e-30, curve = 0, inverse = 1 / k;
        float3 g = 0, look = 0;
        while (mask != 0) {
            uint i = ctz(mask);
            mask &= mask - 1;
            constant LiquidBall &b = balls[i];
            float3 q = p - b.body.xyz;
            float2 ax = b.shape.xy, ay = float2(-ax.y, ax.x);
            float3 r = float3(b.shape.z, b.shape.w, b.shape.w);
            float3 e = float3(dot(q.xy, ax), dot(q.xy, ay), q.z) * r;
            float3 n = e * r;
            float k0 = length(e), k1 = max(length(n), 1e-5);
            float d = k0 * (k0 - 1) / k1;
            n /= k1;
            float w = exp2(clamp(-d * inverse, -96.0, 60.0));
            sum += w;
            g += w * float3(n.x * ax + n.y * ay, n.z);
            look += w * float3(b.look.xy, 0);
            curve += w * b.shape.w;
        }
        LiquidField f;
        f.d = -k * log2(sum);
        f.g = g / sum;
        f.look = look / sum;
        f.curve = curve / sum;
        return f;
    }

    // MARK: 攝影棚。所有燈都在有限距離，所以每顆液滴看到的角度不同；fw 是反射方向在一個 px 內的變化量，
    // 用來把燈的邊緣濾寬，曲率很大的邊緣也不會閃爍。
    inline float softRect(float2 p, float2 size, float radius, float w) {
        return 1 - smoothstep(-w, w, sdBox(p, size, radius));
    }

    inline float3 studio(float3 p, float3 r, float fw, constant LiquidUniforms &u) {
        float rough = u.material.x, up = r.y;
        // 暗房：正前方（觀看者那一側）最暗，往上略亮；對比全部留給燈。
        float3 c = mix(float3(0.020), float3(0.27), smoothstep(-0.02, 1.0, up)) * mix(float3(1), u.fill.rgb, 0.30);
        c += 0.13 * smoothstep(0.35, -0.75, r.z) * smoothstep(-0.55, 0.7, up);
        if (up < 0) {
            // 地板上一塊被打亮的無縫背景：近處最亮，越靠近水平線越暗，因此水平線永遠是一道深色帶。
            float t = (-0.80 - p.y) / min(up, -1e-3);
            float2 h = (p.xz + r.xz * t - float2(-0.12, 0.42)) * float2(0.60, 1.05);
            float d2 = dot(h, h);
            c += mix(float3(1), u.fill.rgb, 0.70) * (0.62 * exp(-1.25 * d2) + 0.10 * exp(-0.12 * d2));
            // 前方地上的一支燈管：在水平線下方拉出一條細而銳利的弧線。
            float line = softRect(p.xz + r.xz * t - float2(0.25, 2.1), float2(2.6, 0.08), 0.07, 0.05 + rough * 2 + fw * t);
            c += mix(float3(1), u.fill.rgb, 0.45) * 0.85 * line * (0.13 / (0.10 + rough * 2 + fw * t));
        } else {
            // 主燈：頭頂的大型柔光箱，後緣銳利、前緣漸暗。
            float t = (1.55 - p.y) / max(up, 1e-3);
            float2 h = p.xz + r.xz * t - float2(-0.25 + u.lights.x, 0.62 + u.lights.y);
            float w = 0.02 + rough * 1.4 + fw * t;
            float box = softRect(h, float2(1.32, 0.56), 0.12, w);
            float grade = mix(1.0, 0.16, smoothstep(-0.50, 0.62, h.y)) * exp(-0.55 * (h.x + 0.35) * (h.x + 0.35));
            c += mix(float3(1), u.key.rgb, 0.40) * (2.5 + u.lights.z) * box * grade;
            // 後方一支細長燈管，在主燈上緣再畫一條線。
            float tube = softRect(h - float2(0.30, -1.10), float2(1.9, 0.05), 0.045, w);
            c += mix(float3(1), u.key.rgb, 0.25) * 2.4 * tube * (0.13 / (0.10 + w));
        }
        // 左右兩支直立燈條。
        if (r.x < -0.05) {
            float t = (-2.3 - p.x) / r.x;
            float2 h = p.yz + r.yz * t - float2(0.10, 0.42 + 0.5 * u.lights.x);
            float w = 0.03 + rough * 1.4 + fw * t;
            c += mix(float3(1), u.fill.rgb, 0.70) * 2.1 * softRect(h, float2(1.15, 0.15), 0.10, w) * (0.25 / (0.22 + w));
        } else if (r.x > 0.05) {
            float t = (2.3 - p.x) / r.x;
            float2 h = p.yz + r.yz * t - float2(-0.10, -0.05 - 0.5 * u.lights.x);
            float w = 0.03 + rough * 1.4 + fw * t;
            c += mix(float3(1), u.rim.rgb, 0.88) * 2.0 * softRect(h, float2(0.95, 0.24), 0.10, w) * (0.25 / (0.22 + w));
        }
        // 背光：後方上、下兩片長條色光板，在輪廓內側勾出細而銳利的弧線；其餘背景保持深色，輪廓才有重量。
        if (r.z < -0.05) {
            float t = (-1.7 - p.z) / r.z;
            float2 h = p.xy + r.xy * t;
            float w = 0.05 + rough * 1.4 + fw * t;
            c += mix(float3(1), u.fill.rgb, 0.65) * 1.25 * softRect(h - float2(-0.55, 1.55), float2(1.5, 0.34), 0.2, w);
            c += mix(float3(1), u.rim.rgb, 0.92) * 1.15 * softRect(h - float2(0.75, -1.45), float2(1.5, 0.30), 0.2, w);
            c += mix(float3(1), u.rim.rgb, 0.6) * 0.055 * smoothstep(-0.3, -0.95, r.z);
        }
        return c;
    }

    // 金屬反射率：正視為本色，掠射趨近 1；再加上掠射角才看得見的薄膜干涉。
    inline float3 liquidFresnel(float nv, constant LiquidUniforms &u) {
        float m = 1 - saturate(nv);
        float m2 = m * m;
        float3 f = mix(u.metal.rgb, float3(1), m2 * m2 * m);
        float3 film = 0.5 + 0.5 * cos(TAU * (float3(1.0, 1.17, 1.38) * (0.35 + 1.25 * nv) + float3(0.02, 0.33, 0.62)));
        return f * mix(float3(1), 0.45 + 1.1 * film, u.lights.w * m2 * 1.5 * smoothstep(0.0, 0.45, nv));
    }

    inline float3 liquidTone(float3 c) {
        // ACES 近似：高光收得住、暗部保留對比。
        return saturate((c * (2.51 * c + 0.03)) / (c * (2.43 * c + 0.59) + 0.14));
    }

    struct LiquidOut {
        float4 color [[color(0)]];
        float4 light [[color(1)]];
    };

    // 一個取樣點；px 是它代表的寬度（決定反鋸齒與反射的濾波），edge 回傳到輪廓的距離。
    inline LiquidOut liquidSample(float2 pixel, float px, constant LiquidUniforms &u, constant LiquidBall *balls, thread float &edge) {
        float k = u.surface.x;
        uint count = uint(u.surface.y);
        int quality = int(u.surface.w);
        float2 w = (pixel - u.view.xy) * float2(1, -1) * u.view.z;
        LiquidOut out;

        // 1. 漣漪只和 xy 有關，視線平行 z 軸，所以整條視線共用同一個高度與斜率。
        float height = 0, bend = 0;
        float2 slope = 0;
        int rippleCount = int(u.surface.z);
        for (int i = 0; i < rippleCount; i++) {
            float4 ring = u.ripples[i].ring, wave = u.ripples[i].wave;
            float2 v = w - ring.xy;
            float dist = max(length(v), 1e-4), x = dist - ring.z;
            float width = x > 0 ? wave.z : wave.y;
            // 中心附近不畫，避免看起來像靶心；只留往外跑的波前。
            float envelope = exp(-(x * x) / (width * width)) * ring.w * smoothstep(0.0, wave.w, dist) / (1 + 1.6 * dist);
            float s = sin(x * wave.x), c = cos(x * wave.x);
            height += envelope * c;
            bend += abs(envelope * c) * wave.x * wave.x;
            slope += envelope * (-s * wave.x - 2 * x / (width * width) * c) * v / dist;
        }

        // 2. 平行投影而且球心都在 z ≈ 0：xy 平面上的 2D 場就是輪廓（反鋸齒用它），也順便挑出這個 px 需要的液滴。
        uint mask = 0;
        float sum = 1e-30, front = 0, heavy = 0, bound = k * 2.0 + abs(height) + 0.004;
        float2 flat = 0;
        float shadow = 0;
        for (uint i = 0; i < count; i++) {
            constant LiquidBall &b = balls[i];
            float2 q = w - b.body.xy, ax = b.shape.xy, ay = float2(-ax.y, ax.x);
            float2 e = float2(dot(q, ax), dot(q, ay)) * b.shape.zw;
            float2 n = e * b.shape.zw;
            float k0 = length(e), k1 = max(length(n), 1e-5), d = k0 * (k0 - 1) / k1;
            n /= k1;
            float weight = exp2(clamp(-d / k, -96.0, 60.0));
            sum += weight;
            flat += weight * (n.x * ax + n.y * ay);
            heavy += weight * b.look.w;
            if (d < 10 * k + 0.01) {
                mask |= 1u << i;
                float reach = b.look.z + bound, lift = reach * reach - dot(q, q);
                if (lift > 0) front = max(front, b.body.z + sqrt(lift));
            }
            // 落在下方玻璃檯面上的接觸陰影：越高越淡越散。
            float high = max(0.0, b.body.y + 0.455 - b.look.z), spread = b.look.z * (0.9 + 0.7 * high) + 0.01;
            float2 s = float2(w.x - b.body.x, (w.y + 0.440) * 7.5) / spread;
            shadow += exp(-dot(s, s) * 1.4) * b.look.z / (b.look.z + 0.55 * high);
        }
        // 漣漪只在大塊的液面上：空中的小水珠和最小的液滴不跟著變形。
        heavy /= sum;
        height *= heavy;
        slope *= heavy;
        edge = (-k * log2(sum) - height) / max(length(flat / sum), 0.35);

        // 視窗邊緣（圓角 14 pt）之前全部柔和淡出。
        float margin = u.view.w;
        float2 extent = u.view.xy * u.view.z;
        float inside = -sdBox(w, extent, margin * 1.4);
        float fade = smoothstep(0.0, margin, inside);

        float shade = u.material.w * (1 - exp(-1.5 * shadow));
        float4 base = float4(0, 0, 0, shade) * fade;
        out.color = base;
        out.light = 0;
        if (edge > px) return out;

        // 3. 沿視線找表面：梯度已知，用牛頓法；凸面從外側逼近不會越過，五步內就收斂到次像素。
        float3 p = float3(w, front);
        LiquidField f = liquidField(p, mask, balls, k);
        int steps = quality == 0 ? 6 : (quality == 1 ? 8 : 11);
        for (int i = 0; i < steps; i++) {
            float d = f.d - height;
            if (abs(d) < px * 0.05) break;
            float gz = f.g.z < 0 ? min(f.g.z, -0.12) : max(f.g.z, 0.12);
            p.z -= clamp(d / gz, -0.12, 0.12);
            p.z = max(p.z, -0.02);
            f = liquidField(p, mask, balls, k);
        }
        float rest = f.d - height;
        float cover = saturate(0.5 - edge / px) * (rest > px * 0.5 ? saturate(1.5 - rest / px) : 1.0);
        if (cover <= 0) return out;

        // 4. 法線：SDF 梯度＋漣漪斜率＋毛細駐波。
        float3 n = normalize(float3(f.g.xy - slope, f.g.z) + float3(0, 0, 1e-4));
        float fine = f.look.y;
        if (fine > 0.001) {
            // 六個方向的駐波疊加（法拉第波紋），直接用 3D 座標，沒有貼圖接縫。
            const float3 a0 = float3(0.85, 0.53, 0.0), a1 = float3(-0.53, 0.70, 0.48), a2 = float3(0.36, -0.79, 0.50);
            const float3 a3 = float3(-0.93, -0.12, 0.35), a4 = float3(0.10, 0.98, -0.17), a5 = float3(0.60, 0.10, 0.79);
            const float coarse = 58 * (1 + u.phase0.w), dense = 96 * (1 + u.phase0.w);
            float3 t = a0 * sin(dot(p, a0) * coarse) * u.phase0.x + a1 * sin(dot(p, a1) * coarse) * u.phase0.y
                     + a2 * sin(dot(p, a2) * coarse) * u.phase0.z;
            t += 0.8 * (a3 * sin(dot(p, a3) * dense) * u.phase1.x + a4 * sin(dot(p, a4) * dense) * u.phase1.y
                     + a5 * sin(dot(p, a5) * dense) * u.phase1.z);
            n = normalize(n + (t - n * dot(t, n)) * fine);
        }
        n.z = max(n.z, 0.0);
        n = normalize(n);

        // 5. 反射。視線略帶透視，讓整排液滴的反射不會一模一樣。
        float3 v = normalize(float3(w * 0.10, -1));
        float nv = saturate(-dot(v, n));
        float3 r = reflect(v, n);
        float fw = min(0.6, 2.2 * px * f.curve / max(nv, 0.10) + fine * 0.10 + 30 * px * length(slope));
        // 漣漪的彎曲讓反射變得更快：單一取樣時把細燈管濾寬，才不會斷成一截一截。
        if (quality < 2) fw = min(0.6, fw + 1.3 * px * bend * heavy / max(nv, 0.25));
        float3 light = studio(p, r, fw, u);

        // 6. 液滴互相映照：只有反射方向真的經過其他液滴時才追蹤。
        float occlusion = 1, entry = 10;
        uint near = 0;
        for (uint i = 0; i < count; i++) {
            float3 q = balls[i].body.xyz - p;
            float along = dot(q, r), reach = balls[i].look.z + 1.5 * k;
            float inside = reach * reach - dot(q, q) + along * along;
            if (along > 0 && inside > 0) {
                near |= 1u << i;
                entry = min(entry, along - sqrt(inside));
            }
        }
        if (near != 0) {
            uint both = near | mask;
            int limit = quality == 0 ? 7 : (quality == 1 ? 12 : 20);
            float t = max(entry, 0.010 + 0.02 * (1 - nv)), closest = 10, best = t;
            // 只在距離變小（正在接近某個表面）時才算：剛離開自己的表面時距離也很小，那不是碰撞。
            LiquidField s;
            float previous = -1;
            for (int i = 0; i < limit; i++) {
                s = liquidField(p + r * t, both, balls, k);
                float angle = s.d / t;
                if (s.d < previous && angle < closest) { closest = angle; best = t; }
                if ((s.d < 0.0012 && previous > s.d) || t > 1.4) break;
                previous = s.d;
                t += max(s.d, 0.010);
            }
            LiquidField s2 = liquidField(p + r * best, both, balls, k);
            if (closest < 10 && s2.d > 0.0012) {
                // 擦邊而過：由法線與曲率直接推算最近點，否則取樣點跳動會讓倒影邊緣出現斷點。
                best = max(0.004, best - dot(normalize(s2.g), r) * (1 / s2.curve + s2.d));
                s2 = liquidField(p + r * best, both, balls, k);
                closest = min(closest, s2.d / best);
            }
            float hit = 1 - smoothstep(0.0, 0.03 + fw * 1.5, closest - 0.004);
            if (hit > 0.001) {
                float3 p2 = p + r * best;
                float3 n2 = normalize(s2.g + float3(0, 0, 1e-4));
                float back = max(0.0, -dot(r, n2));
                // 第二次反射的變化量＝第一次的加上落點曲率放大的部分；越擦邊放大越多。
                float wide = min(0.9, fw + 0.02 + 2.6 * s2.curve * best * fw / max(back, 0.10));
                float3 second = studio(p2, reflect(r, n2), wide, u) * mix(float3(1), u.metal.rgb, 0.5 + 0.5 * back);
                light = mix(light, second, hit);
            }
            occlusion = mix(1.0, 0.80, 1 - smoothstep(0.0, 0.35, closest));
        }

        float3 color = light * liquidFresnel(nv, u) * occlusion;
        // 金屬染色隨頻率位置改變：左低右高，跟配色一致。
        float tone = f.look.x;
        float3 tint = tone < 0.5 ? mix(u.key.rgb, u.fill.rgb, tone * 2) : mix(u.fill.rgb, u.rim.rgb, tone * 2 - 1);
        color *= mix(float3(1), tint, u.material.z);
        // 最外緣收成一道深色細線：淺色桌布靠它定義輪廓，深色桌布則由內側的背光定義。
        float rimWidth = 1 - smoothstep(0.0, max(2.2 * u.view.z, 0.010), -edge);
        color *= 1 - 0.72 * rimWidth;
        color *= u.material.y;

        float3 shown = toSRGB(liquidTone(color));
        out.color = float4(shown, 1) * cover * fade + base * (1 - cover);
        out.light = float4(max(color - 1.15, 0.0) * cover * fade, 0);
        return out;
    }

    fragment LiquidOut liquid_fragment(FullscreenOut in [[stage_in]], constant LiquidUniforms &u [[buffer(0)]],
                                       constant LiquidBall *balls [[buffer(1)]]) {
        float2 pixel = in.position.xy;
        float edge = 0;
        LiquidOut out;
        if (u.surface.w == 1) {
            // 中畫質：對角兩點取樣，只補在液面上。
            float px = u.view.z * 0.75;
            out = liquidSample(pixel + float2(-0.25, -0.25), px, u, balls, edge);
            if (edge < 3 * u.view.z) {
                LiquidOut next = liquidSample(pixel + float2(0.25, 0.25), px, u, balls, edge);
                out.color = 0.5 * (out.color + next.color);
                out.light = 0.5 * (out.light + next.light);
            }
        } else if (u.surface.w < 2.5) {
            out = liquidSample(pixel, u.view.z, u, balls, edge);
        } else {
            // 旋轉格 4 倍取樣，細燈管與互相映照的邊緣更乾淨；完全在液面外的 px 只算一次。
            const float2 offsets[4] = { float2(-0.125, -0.375), float2(0.375, -0.125), float2(-0.375, 0.125), float2(0.125, 0.375) };
            float px = u.view.z * 0.6;
            out = liquidSample(pixel + offsets[0], px, u, balls, edge);
            if (edge < 3 * u.view.z) {
                for (int i = 1; i < 4; i++) {
                    LiquidOut next = liquidSample(pixel + offsets[i], px, u, balls, edge);
                    out.color += next.color;
                    out.light += next.light;
                }
                out.color *= 0.25;
                out.light *= 0.25;
            }
        }
        out.color = dither(out.color, pixel);
        return out;
    }

    // 高光縮到 1/4 解析度（4 個雙線性取樣＝8×8 之內的平均），再交給 GlowPass。
    fragment float4 liquid_highlights(FullscreenOut in [[stage_in]], texture2d<float> src [[texture(0)]]) {
        float2 t = 1.0 / float2(src.get_width(), src.get_height());
        float3 c = src.sample(linearZero, in.uv + t * float2(-1, -1)).rgb + src.sample(linearZero, in.uv + t * float2(1, -1)).rgb
                 + src.sample(linearZero, in.uv + t * float2(-1, 1)).rgb + src.sample(linearZero, in.uv + t * float2(1, 1)).rgb;
        c = min(c * 0.25, 4.0);
        return float4(toSRGB(c / (1 + 0.35 * c)), 0);
    }
    """ + LiquidCrownShader.source)
}
