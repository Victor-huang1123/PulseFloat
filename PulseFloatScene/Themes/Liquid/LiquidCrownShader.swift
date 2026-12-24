/// 爆點王冠的 MSL：接在 `LiquidShader` 的後面，共用同一個攝影棚、反射率與液滴的距離場。
/// 視角稍微抬高，仍是平行投影；視角歸零、水池消失時畫面與平常的 shader 相同，切換看不出來。
enum LiquidCrownShader {
    static let source = """

    // MARK: - 爆點：王冠水花
    struct LiquidCrown {
        float4 camera;  // 視角 sin、cos，水池液面高度，融合寬度
        float4 pool;    // 半寬、半深、半厚、波紋比例
        float4 wall;    // 底部半徑、高度、外張、厚度
        float4 finger;  // 手指數、長度、粗細、左右放寬
        float4 jet;     // 中央水柱高度、半徑、是否存在；w 是王冠較高那一側的方向
        float4 wave;    // 波前半徑、振幅、弧度／長度、細浪振幅
        float4 kick[2]; // 同上：最近兩下大鼓；第一格的 w 是細浪的相位
    };

    inline float crownWave(float rho, constant LiquidCrown &c) {
        float a = rho - c.wave.x, b = rho - c.kick[0].x, d = rho - c.kick[1].x;
        return c.pool.w * (c.wave.y * exp(-a * a * 34) * cos(a * c.wave.z)
                         + c.kick[0].y * exp(-b * b * 55) * cos(b * c.kick[0].z) + c.kick[1].y * exp(-d * d * 55) * cos(d * c.kick[1].z));
    }

    // 水池＋王冠＋中央水柱。近似距離（左右放寬、波紋），步進時再乘安全係數。
    inline float crownField(float3 p, constant LiquidCrown &c, constant float4 *fingers) {
        float3 q = p - float3(0, c.camera.z, 0);
        float2 ab = c.pool.xy, e = q.xz / ab;
        float k0 = length(e), k1 = max(length(e / ab), 1e-3);
        float rim = k0 * (k0 - 1) / k1;
        float x = q.x / c.finger.w, rho = length(float2(x, q.z));
        float swell = 0;
        if (abs(q.y) < 0.16) {
            float chop = sin(q.x * 11 + q.z * 5 + c.kick[0].w) + sin(q.x * -7 + q.z * 17 + 2 * c.kick[0].w);
            swell = (crownWave(rho, c) + c.pool.w * c.wave.w * chop) * saturate(-rim * 9);
        }
        float d = length(float2(max(rim + c.pool.z, 0.0), q.y - swell)) - c.pool.z;

        if (c.jet.z > 0) {
            float y = clamp(q.y, 0.0, c.jet.x);
            float body = length(float2(rho, q.y - y)) - c.jet.y * (1 - 0.35 * y / max(c.jet.x, 1e-3));
            d = smin(d, body, 0.20);
        }
        float height = c.wall.y;
        if (height > 0.004) {
            // 離王冠還遠時用外框的距離就好，省下整段三角函數。
            float inner = c.wall.x - 0.03, outer = c.wall.x + c.wall.z + c.finger.y * 0.95 + 0.05, tall = height * 1.2 + c.finger.y * 1.65 + 0.03;
            float2 box = max(abs(float2(rho - 0.5 * (inner + outer), q.y - 0.5 * tall)) - 0.5 * float2(outer - inner, tall), 0.0);
            float away = length(box);
            if (away > 0.07) return min(d, away);
            float n = c.finger.x, angle = atan2(q.z, x);
            if (angle < 0) angle += TAU;
            float cell = angle * n / TAU;
            uint i = min(uint(cell), uint(n) - 1);
            float4 f = fingers[i];
            float off = angle - f.x;
            // 跨到隔壁的手指比較近就換它：最多偏半格。
            uint j = off > 0 ? (i + 1 == uint(n) ? 0 : i + 1) : (i == 0 ? uint(n) - 1 : i - 1);
            float4 g = fingers[j];
            float far = angle - g.x;
            far -= TAU * round(far / TAU);
            float w0 = off * n / TAU, w1 = far * n / TAU;
            float ridge = exp(-w0 * w0 * 14) + exp(-w1 * w1 * 14);
            // 牆：越高越往外張；手指底下是一道道隆起的肋，邊緣呈扇貝形。
            float top = height * (0.86 + 0.16 * ridge) * (0.94 + 0.11 * cos(angle - c.jet.w));
            float y = clamp(q.y, 0.0, top), t = y / height;
            float wallAt = c.wall.x + c.wall.z * t * t + 0.010 * (ridge - 0.5) * t;
            float2 v = float2(rho - wallAt, q.y - y);
            float slope = 2 * c.wall.z * t / height;
            float thick = c.wall.w * (1.5 - 0.7 * t);
            float side = q.y > 0 && q.y < top ? abs(v.x) / sqrt(1 + slope * slope) : length(v);
            float crown = side - thick;
            // 冠緣：一圈較粗的水柱。
            float t1 = top / height;
            float lip = c.wall.x + c.wall.z * t1 * t1 + 0.010 * (ridge - 0.5) * t1;
            float2 r = float2(rho - lip, q.y - top);
            crown = smin(crown, length(r) - c.wall.w * 1.75, 0.030);
            if (c.finger.y > 0.004) {
                float best = 10;
                for (int k = 0; k < 2; k++) {
                    float4 h = k == 0 ? f : g;
                    float delta = k == 0 ? off : far;
                    float3 local = float3(rho * cos(delta) - lip, q.y - top, rho * sin(delta));
                    float2 direction = normalize(float2(h.z, 1));
                    float reach = c.finger.y * h.y;
                    float along = clamp(dot(local.xy, direction), 0.0, reach), u = along / reach;
                    float3 off3 = local - float3(direction * along, 0);
                    float shaft = length(off3) - c.finger.z * (1.45 - 0.75 * u);
                    float tip = length(local - float3(direction * reach, 0)) - h.w * saturate(reach * 14);
                    best = min(best, smin(shaft, tip, 0.030));
                }
                crown = smin(crown, best, 0.034);
            }
            // 坐回水裡時整圈往內削薄，高度歸零之前就已經沒入液面，不會憑空消失。
            float sunk = saturate(1 - height * 10);
            crown += 0.10 * sunk * sunk;
            d = smin(d, crown, 0.085);
        }
        return d;
    }

    inline LiquidField crownScene(float3 p, uint mask, constant LiquidBall *balls, constant LiquidUniforms &u, constant LiquidCrown &c,
                                  constant float4 *fingers) {
        LiquidField f;
        f.d = 10; f.g = 0; f.look = float3(0.5 + 0.42 * p.x, 0, 0); f.curve = 0;
        if (c.pool.z > -0.049) f.d = crownField(p, c, fingers);
        if (mask != 0) {
            LiquidField b = liquidField(p, mask, balls, u.surface.x);
            float k = c.camera.w, h = saturate(0.5 + 0.5 * (f.d - b.d) / k);
            f.look = mix(f.look, b.look, h);
            f.d = smin(f.d, b.d, k);
        }
        return f;
    }

    // 四面體差分：同時得到法線與平均曲率（決定反射的濾波寬度）。
    inline float4 crownNormal(float3 p, float d, uint mask, constant LiquidBall *balls, constant LiquidUniforms &u, constant LiquidCrown &c,
                              constant float4 *fingers, float e) {
        float a = crownScene(p + e * float3(1, -1, -1), mask, balls, u, c, fingers).d;
        float b = crownScene(p + e * float3(-1, -1, 1), mask, balls, u, c, fingers).d;
        float f = crownScene(p + e * float3(-1, 1, -1), mask, balls, u, c, fingers).d;
        float g = crownScene(p + e, mask, balls, u, c, fingers).d;
        float3 n = normalize(float3(a - b - f + g, -a - b + f + g, -a + b - f + g) + 1e-6);
        return float4(n, clamp((a + b + f + g - 4 * d) / (2 * e * e), 1.0, 80.0));
    }

    // 六點差分：三個方向的彎曲分開取絕對值，王冠根部的馬鞍面（兩個方向彎曲相反）才不會被誤認成平面。
    inline float4 crownBend(float3 p, float d, uint mask, constant LiquidBall *balls, constant LiquidUniforms &u, constant LiquidCrown &c,
                            constant float4 *fingers, float e) {
        float3 up, down;
        for (int i = 0; i < 3; i++) {
            float3 o = i == 0 ? float3(e, 0, 0) : (i == 1 ? float3(0, e, 0) : float3(0, 0, e));
            up[i] = crownScene(p + o, mask, balls, u, c, fingers).d;
            down[i] = crownScene(p - o, mask, balls, u, c, fingers).d;
        }
        float3 bend = abs(up + down - 2 * d) / (e * e);
        return float4(normalize(up - down + 1e-6), clamp(bend.x + bend.y + bend.z, 1.0, 80.0));
    }

    inline LiquidOut crownSample(float2 pixel, float px, constant LiquidUniforms &u, constant LiquidBall *balls, constant LiquidCrown &c,
                                 constant float4 *fingers, thread bool &plain) {
        plain = false;
        uint count = uint(u.surface.y);
        int quality = int(u.surface.w);
        float2 w = (pixel - u.view.xy) * float2(1, -1) * u.view.z;
        float s = c.camera.x, co = c.camera.y;
        float3 ray = float3(0, -s, -co), origin = float3(w.x, w.y * co, -w.y * s);
        LiquidOut out;
        out.light = 0;

        float margin = u.view.w;
        float2 extent = u.view.xy * u.view.z;
        float fade = smoothstep(0.0, margin, -sdBox(w, extent, margin * 1.4));

        // 視線範圍：水池與王冠的外框，加上每顆水珠各自的外接球。
        uint mask = 0;
        float shadow = 0, enter = 10, leave = -10;
        for (uint i = 0; i < count; i++) {
            constant LiquidBall &b = balls[i];
            float3 q = b.body.xyz - origin;
            float along = dot(q, ray), reach = b.look.z + 0.018, gap = reach * reach - (dot(q, q) - along * along);
            if (gap > 0) {
                mask |= 1u << i;
                enter = min(enter, along - sqrt(gap));
                leave = max(leave, along + sqrt(gap));
            }
            float high = max(0.0, b.body.y + 0.455 - b.look.z), spread = b.look.z * (0.9 + 0.7 * high) + 0.01;
            float2 h = float2(w.x - b.body.x, (w.y + 0.440) * 7.5) / spread;
            shadow += exp(-dot(h, h) * 1.4) * b.look.z / (b.look.z + 0.55 * high);
        }
        if (c.pool.z > 0) {
            float2 h = float2(w.x / c.pool.x, (w.y - c.camera.z * co + 0.06 + c.pool.y * s) * 9);
            shadow += 0.9 * exp(-pow(abs(h.x), 4.0) * 1.6 - h.y * h.y) * saturate(c.pool.z * 40);
        }
        bool pool = c.pool.z > -0.049;
        if (pool) {
            // 上下界是水平面，前後界是水池深度（冠緣可能比水池更深）。
            float deep = max(c.pool.y, c.wall.y > 0.004 ? c.wall.x + c.wall.z + 0.14 : 0.0) + 0.02;
            float high = c.camera.z + max(0.09, max(c.wall.y * 1.03 + (c.wall.y > 0.004 ? c.finger.y * 1.7 : 0.0) + 0.04, c.jet.x + 0.05)), low = c.camera.z - 0.09;
            float a = max((origin.y - high) / max(s, 1e-3), (origin.z - deep) / co), b = min((origin.y - low) / max(s, 1e-3), (origin.z + deep) / co);
            if (a < b && abs(w.x) < max(c.pool.x, (c.wall.x + c.wall.z + 0.14) * c.finger.w) + 0.02) {
                enter = min(enter, a);
                leave = max(leave, b);
            }
        }
        float4 base = float4(0, 0, 0, u.material.w * (1 - exp(-1.5 * shadow))) * fade;
        out.color = base;
        if (enter >= leave) { plain = true; return out; }

        // 找表面；沒打中時記下最接近的距離，輪廓的反鋸齒用它。
        float t = enter, closest = 10, at = enter;
        int limit = quality == 0 ? 30 : 46;
        LiquidField f;
        bool hit = false;
        for (int i = 0; i < limit && t < leave; i++) {
            f = crownScene(origin + ray * t, mask, balls, u, c, fingers);
            if (f.d < closest) { closest = f.d; at = t; }
            if (f.d < px * 0.15) { hit = true; break; }
            t += max(f.d * 0.85, px * 0.5);
        }
        // 掠過水池邊緣的視線可能用完步數：那時也算打中，否則輪廓會變成虛線。
        float cover = hit || (t < leave && closest < px * 2) ? 1.0 : saturate(1.0 - closest / px);
        if (cover <= 0) return out;
        float3 p = origin + ray * at;
        f = crownScene(p, mask, balls, u, c, fingers);
        float4 bent = crownBend(p, f.d, mask, balls, u, c, fingers, max(0.003, 1.3 * px));
        float3 n = bent.xyz;
        float3 v = normalize(ray + float3(w.x * 0.10, w.y * 0.10, 0));
        float nv = saturate(-dot(v, n));
        float3 r = reflect(v, n);
        float fw = min(0.6, 2.2 * px * bent.w * 0.5 / max(nv, 0.10));
        float3 light = studio(p, r, fw, u);

        plain = hit && nv > 0.28 && fw < 0.035;

        // 金屬互相映照：王冠倒映在水池裡，水珠映在王冠上。
        // 曲率大的細水柱與小水珠一個 px 就映照大半個空間，追蹤只會得到雜點，直接反射攝影棚。
        float occlusion = 1, sharp = 1 - smoothstep(0.035, 0.11, fw);
        if (quality > 0 && sharp > 0) {
            float ahead = 0.02 + 0.02 * (1 - nv), narrow = 10, best = ahead, previous = -1;
            uint near = 0;
            for (uint i = 0; i < count; i++) {
                float3 q = balls[i].body.xyz - p;
                float along = dot(q, r), reach = balls[i].look.z + 0.03;
                if (along > 0 && reach * reach - dot(q, q) + along * along > 0) near |= 1u << i;
            }
            near |= mask;
            for (int i = 0; i < 13; i++) {
                float d = crownScene(p + r * ahead, near, balls, u, c, fingers).d, angle = d / ahead;
                if (d < previous && angle < narrow) { narrow = angle; best = ahead; }
                if ((d < 0.002 && previous > d) || ahead > 1.1) break;
                previous = d;
                ahead += max(d * 0.85, 0.012);
            }
            float seen = sharp * (1 - smoothstep(0.0, 0.05 + fw, narrow - 0.006));
            if (seen > 0.01) {
                float3 p2 = p + r * best;
                float d2 = crownScene(p2, near, balls, u, c, fingers).d;
                float4 b2 = crownNormal(p2, d2, near, balls, u, c, fingers, 0.005);
                seen *= 1 - smoothstep(35.0, 75.0, b2.w);
                float back = max(0.0, -dot(r, b2.xyz));
                float wide = min(0.9, fw + 0.03 + 1.3 * b2.w * best * fw / max(back, 0.12));
                light = mix(light, studio(p2, reflect(r, b2.xyz), wide, u) * mix(float3(1), u.metal.rgb, 0.5 + 0.5 * back), seen);
            }
            occlusion = mix(1.0, 0.78, sharp * (1 - smoothstep(0.0, 0.35, narrow)));
        }

        float3 color = light * liquidFresnel(nv, u) * occlusion;
        float tone = saturate(f.look.x);
        float3 tint = tone < 0.5 ? mix(u.key.rgb, u.fill.rgb, tone * 2) : mix(u.fill.rgb, u.rim.rgb, tone * 2 - 1);
        color *= mix(float3(1), tint, u.material.z);
        // 輪廓的深色細線：掠射角與薄邊。
        color *= mix(0.42, 1.0, smoothstep(0.02, 0.24, nv));
        color *= u.material.y;
        out.color = float4(toSRGB(liquidTone(color)), 1) * cover * fade + base * (1 - cover);
        out.light = float4(max(color - 1.15, 0.0) * cover * fade, 0);
        return out;
    }

    fragment LiquidOut liquid_crown(FullscreenOut in [[stage_in]], constant LiquidUniforms &u [[buffer(0)]],
                                    constant LiquidBall *balls [[buffer(1)]], constant LiquidCrown &c [[buffer(2)]],
                                    constant float4 *fingers [[buffer(3)]]) {
        float2 pixel = in.position.xy;
        bool plain = false;
        LiquidOut out;
        if (u.surface.w < 2.5) {
            out = crownSample(pixel, u.view.z, u, balls, c, fingers, plain);
        } else {
            // 平緩的液面一次取樣就夠；輪廓、細水柱與掠射的地方才補第二次。
            float px = u.view.z * 0.75;
            out = crownSample(pixel + float2(-0.25, -0.25), px, u, balls, c, fingers, plain);
            if (!plain) {
                LiquidOut next = crownSample(pixel + float2(0.25, 0.25), px, u, balls, c, fingers, plain);
                out.color = 0.5 * (out.color + next.color);
                out.light = 0.5 * (out.light + next.light);
            }
        }
        out.color = dither(out.color, pixel);
        return out;
    }
    """
}
