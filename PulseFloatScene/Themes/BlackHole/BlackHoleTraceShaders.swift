/// 每個像素沿著史瓦西時空的零測地線往回走：u = 1/r 在自己的軌道平面裡滿足 u″ = 1.5u² − u。
///
/// 盤面、噴流、恆星的軌道都是通過黑洞中心的平面，光線每轉半圈（φ、φ + π、φ + 2π）穿過一次，
/// 所以遠側拱過陰影上方的盤、下方的第二個像、貼著光子環的第三個像都是同一份計算，不是另外畫的。
extension BlackHoleShaders {
    static let trace = """
    inline float hole_crossing(float a, float b) {
        float phi = atan2(-a, b);
        return phi <= 1e-4 ? phi + PI : phi;
    }
    // 兩步之間的 u：三次 Hermite。
    inline float2 hole_between(float u0, float w0, float u1, float w1, float h, float t) {
        float t2 = t * t, t3 = t2 * t;
        float u = u0 * (2 * t3 - 3 * t2 + 1) + w0 * h * (t3 - 2 * t2 + t) + u1 * (3 * t2 - 2 * t3) + w1 * h * (t3 - t2);
        float w = (u0 - u1) * (6 * t2 - 6 * t) / h + w0 * (3 * t2 - 4 * t + 1) + w1 * (3 * t2 - 2 * t);
        return float2(u, w);
    }

    fragment float4 hole_trace(FullscreenOut in [[stage_in]], constant HoleFrame &f [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]],
                               constant float *levels [[buffer(2)]], texture2d<float> noise [[texture(0)]],
                               texture2d<float> now [[texture(1)]], texture2d<float> last [[texture(2)]]) {
        float2 ndc = float2(in.uv.x * 2 - 1, 1 - in.uv.y * 2) - f.view.xy;
        float2 lens = ndc * float2(f.right.w, f.up.w);
        float camera = f.eye.w;

        // 重力波：一圈圈往外走，把整個影像往徑向推擠。
        float2 plate = lens * camera;
        float far = length(plate);
        float push = 0;
        for (int i = 0; i < 6; i++) {
            float4 k = audio.kicks[i];
            if (k.y <= 0 || k.x > 0.9) continue;
            float d = far - 3.2 - k.x * 21.0;
            push += k.y * k.y * f.ripple.z * 0.34 * sin(d * 1.9) * exp(-d * d * 0.13) * exp(-k.x * 2.2);
        }
        if (f.ripple.y > 0) {
            float d = far - 1.5 - f.ripple.x * 24.0;
            push += f.ripple.y * 0.85 * sin(d * 1.5) * exp(-d * d * (d > 0 ? 0.3 : 0.018)) * exp(-f.ripple.x * 2.0);
        }
        lens += plate / max(far, 1e-3) * push * smoothstep(1.5, 4.5, far) * smoothstep(5.0, 10.0, camera) / camera;

        float3 dir = normalize(f.forward.xyz + f.right.xyz * lens.x + f.up.xyz * lens.y);
        float3 e1 = f.eye.xyz;
        float cosine = dot(dir, e1);
        float3 cross1 = dir - cosine * e1;
        float sine = max(length(cross1), 2e-4);
        float3 e2 = cross1 / sine;
        float u = 1 / camera, still = sqrt(1 - u);
        float b = camera * sine / still;
        float w = -u * cosine / sine * still;
        // 離陰影邊緣多遠（往外為正）。由角度算，鏡頭落進光子球之後也連續；遠處就是 b − 臨界值。
        float limb = asin(min(1.0, CRITICAL * still / camera)), scale = camera / still;
        bool deep = camera < 1.5;
        float over = ((deep ? limb : PI - limb) - acos(clamp(cosine, -1.0, 1.0))) * scale;
        float blur = fwidth(over);

        float3 n = f.axisY.xyz;
        float nextDisk = hole_crossing(dot(e1, n), dot(e2, n));
        float2 upright = float2(dot(e1, n), dot(e2, n));
        bool jets = f.jet.z > 0;
        float nextJet = jets ? hole_crossing(dot(e1, f.axisZ.xyz), dot(e2, f.axisZ.xyz)) : 1e3;
        float3 orbit[3];
        float nextStar[3];
        for (int k = 0; k < 3; k++) {
            orbit[k] = cross(f.starZ[k].xyz, f.starX[k].xyz);
            nextStar[k] = f.star[k].z > 0 ? hole_crossing(dot(e1, orbit[k]), dot(e2, orbit[k])) : 1e3;
        }
        // 光子的角動量在盤軸上的分量，決定都卜勒的正負。
        float spin = -b * dot(cross(e1, e2), n);

        float3 color = 0;
        float through = 1, phi = 0, exitAngle = 0;
        bool captured = false, escaped = false;
        int image = 0;
        float rho = sqrt(max(0.0, 1 - upright.x * upright.x)) / u;
        const float sheets[2] = { 11.2 / f.shape.z, 8.6 / f.shape.z };
        int budget = int(f.axisZ.w);
        for (int i = 0; i < budget; i++) {
            float h = min(0.16, 0.11 / (abs(w) + 0.05));
            // RK4；u″ 不含 u′，所以很便宜。
            float k1 = u * (1.5 * u - 1);
            float ua = u + 0.5 * h * w, k2 = ua * (1.5 * ua - 1);
            float ub = ua + 0.25 * h * h * k1, k3 = ub * (1.5 * ub - 1);
            float uc = u + h * w + 0.5 * h * h * k2, k4 = uc * (1.5 * uc - 1);
            float u1 = u + h * w + h * h / 6 * (k1 + k2 + k3);
            float w1 = w + h / 6 * (k1 + 2 * k2 + 2 * k3 + k4);
            float end = phi + h;

            // 火舌：穿過兩個圓柱面。
            float s = sin(end), c = cos(end);
            float lean = c * upright.x + s * upright.y;
            float rho1 = u1 > 0.02 ? sqrt(max(0.0, 1 - lean * lean)) / u1 : 60.0;
            // 同一步裡在盤面後面的火舌要等盤面畫完再疊。
            float4 hidden = 0;
            if (f.light.w > 0) for (int k = 0; k < 2; k++) {
                float at = sheets[k];
                if ((rho - at) * (rho1 - at) >= 0) continue;
                float t = saturate((at - rho) / (rho1 - rho));
                float2 p = hole_between(u, w, u1, w1, h, t);
                float angle = phi + t * h, lift = cos(angle) * upright.x + sin(angle) * upright.y;
                float miss = sqrt(max(0.0, 1 - lift * lift)) / max(p.x, 0.02) - at;
                t = saturate(t - miss / (rho1 - rho));
                p = hole_between(u, w, u1, w1, h, t);
                angle = phi + t * h;
                float r = 1 / max(p.x, 0.02);
                float3 spot = r * (cos(angle) * e1 + sin(angle) * e2);
                float y = dot(spot, n);
                if (abs(y) > f.shape.w * 2.2) continue;
                float omega = sqrt(0.5 / (at * at * at));
                float4 flame = hole_flame(f, audio, levels, noise, y, dot(spot, f.axisX.xyz) / at, 1 / (1 - omega * spin), k);
                if (angle > nextDisk) {
                    hidden += (1 - hidden.a) * flame;
                } else {
                    color += through * flame.rgb;
                    through *= 1 - flame.a;
                }
            }

            // 噴流與恆星：這一步裡比盤面先遇到的先疊。
            for (int order = 0; order < 2; order++) {
                float until = order == 0 ? min(end, nextDisk) : end;
                if (nextJet <= until) {
                    float2 p = hole_between(u, w, u1, w1, h, (nextJet - phi) / h);
                    if (p.x > 0.02) {
                        float3 spot = (cos(nextJet) * e1 + sin(nextJet) * e2) / p.x;
                        color += through * hole_jet(f, noise, dot(spot, n), dot(spot, f.axisX.xyz));
                    }
                    nextJet += PI;
                }
                for (int k = 0; k < 3; k++) if (nextStar[k] <= until) {
                    float2 p = hole_between(u, w, u1, w1, h, (nextStar[k] - phi) / h);
                    if (p.x > 0.02) {
                        float3 er = cos(nextStar[k]) * e1 + sin(nextStar[k]) * e2, ep = -sin(nextStar[k]) * e1 + cos(nextStar[k]) * e2;
                        float3 travel = normalize(-p.y / (p.x * p.x) * er + ep / p.x);
                        float angle = atan2(dot(er, f.starZ[k].xyz), dot(er, f.starX[k].xyz));
                        // 路徑沿著 θ 增加的方向走（X → Z）。
                        float3 local = float3(dot(travel, er), dot(travel, cross(er, orbit[k])), dot(travel, orbit[k]));
                        float4 strand = hole_star(f, noise, k, 1 / p.x, angle < 0 ? angle + TAU : angle, local);
                        color += through * strand.rgb;
                        through *= 1 - strand.a;
                    }
                    nextStar[k] += PI;
                }
                if (order == 1 || nextDisk > end) continue;
                float2 p = hole_between(u, w, u1, w1, h, (nextDisk - phi) / h);
                float r = 1 / max(p.x, 1e-3);
                if (p.x > 0.02 && r > 1.05 && image < 2) {
                    float3 er = cos(nextDisk) * e1 + sin(nextDisk) * e2, ep = -sin(nextDisk) * e1 + cos(nextDisk) * e2;
                    float3 travel = normalize(-p.y / (p.x * p.x) * er + r * ep);
                    DiskPoint d;
                    d.r = r;
                    d.angle = atan2(dot(er, f.axisX.xyz), dot(er, f.axisZ.xyz));
                    float omega = sqrt(0.5 / (r * r * r));
                    d.shift = sqrt(max(0.05, 1 - 1.5 / r)) / max(0.15, 1 - omega * spin);
                    // 一個像素在盤面上的大小：掠射的方向被拉長，之後的像每一個都再壓扁很多倍。
                    float reach = length(camera * e1 - r * er) * f.forward.w * (image == 0 ? 1.3 : 8.0);
                    float3 round = cross(n, er);
                    float2 flat = float2(dot(travel, round) / (r * TAU), dot(travel, er) / 12.0);
                    float2 wide = float2(-dot(travel, er) / (r * TAU), dot(travel, round) / 12.0);
                    d.across = wide * reach;
                    d.along = flat * reach / max(abs(dot(travel, n)), 0.03);
                    float4 glow = hole_disk(f, audio, levels, noise, d);
                    color += through * glow.rgb;
                    through *= 1 - glow.a;
                }
                nextDisk += PI;
                image++;
            }
            color += through * hidden.rgb;
            through *= 1 - hidden.a;

            if (u1 >= 1) { captured = true; break; }
            if (u1 <= 0) { escaped = true; exitAngle = phi + h * saturate(u / max(u - u1, 1e-6)); break; }
            if (through < 0.01) break;
            u = u1; w = w1; phi = end; rho = rho1;
        }

        // 陰影：b 小於臨界值而且往裡面走；已經在光子球裡面時剛好相反。
        float open = smoothstep(-0.6, 0.6, over / max(blur, 1e-4));
        float shadow = captured ? 1.0 : (escaped ? 1 - open : 0.0);
        if (escaped) {
            float3 s = cos(exitAngle) * e1 + sin(exitAngle) * e2;
            float edge = smoothstep(14.5, 6.0, far * (camera > 20 ? 1.0 : camera / 20));
            color += through * open * edge * hole_sky(f, noise, s, f.forward.w * (1 + 2.0 * camera / (b * max(over, 0.1))));
        } else if (captured && f.cover.x + f.cover.y > 0) {
            float2 q = lens / max(length(lens), 1e-5) * b / CRITICAL;
            color += through * hole_cover(f, now, last, q, blur / CRITICAL);
        }
        float alpha = 1 - through * (1 - shadow);

        // 光子環：繞了好幾圈才逃出來的光擠在臨界曲線上，比一個像素還細，用解析的線補足。
        if (over > -3.0 && f.light.y > 0) {
            float line = max(0.042, 0.62 * blur), halo = 0.24;
            float thin = over > 0 ? exp(-over / line) : exp(-over * over / (line * line * 0.35));
            float soft = (over > 0 ? exp(-over / halo) : exp(over / (halo * 0.55))) * 0.13;
            float lean = 1 + 0.32 * f.light.z * clamp(spin / CRITICAL, -1.0, 1.0);
            float ring = (thin * 1.55 + soft) * f.light.y * lean;
            // 高頻打擊：環上爆出幾顆火花，每一下換一批位置。
            float sparks = 0;
            if (f.ripple.w > 0.01) {
                float around = atan2(lens.y, lens.x) / TAU * 34.0, cell = floor(around);
                for (int j = -1; j <= 1; j++) {
                    float id = fmod(cell + j + 34.0, 34.0);
                    float2 h = hash22(float2(id, f.mood.w * 13.7));
                    if (h.x > 0.30) continue;
                    float along = (around - (cell + j) - 0.3 - 0.4 * h.y) * 0.48;
                    float d2 = along * along + over * over;
                    sparks += (exp(-d2 * 90.0) * 4.0 + 0.8 * exp(-abs(along) * 7.0 - over * over * 300) + 0.5 * exp(-abs(over) * 8.0 - along * along * 500)) * (0.3 + h.y);
                }
            }
            float3 hue = mix(f.hot.rgb, float3(1), 0.35 + 0.4 * f.hot.w);
            float veil = through * through;
            color += (hue * ring + mix(f.hot.rgb, float3(1), 0.7) * sparks * f.ripple.w) * veil;
        }
        return float4(clamp(color, 0.0, 24.0), saturate(alpha));
    }
    """

    static let finish = """
    fragment float4 hole_emit(FullscreenOut in [[stage_in]], texture2d<float> scene [[texture(0)]]) {
        float3 c = scene.sample(linearClamp, in.uv).rgb;
        float m = max(c.r, max(c.g, c.b));
        return float4(c * smoothstep(0.25, 1.4, m), 1);
    }

    // 曝光：亮部壓縮時保留色相，最亮的地方才走向白。
    inline float3 hole_expose(float3 c) {
        float m = max(c.r, max(c.g, c.b));
        if (m <= 1e-5) return 0;
        float t = 1 - exp(-m * 1.25);
        return mix(c * (t / m), float3(t), saturate((m - 1.6) * 0.13));
    }

    fragment float4 hole_finish(FullscreenOut in [[stage_in]], constant HoleFrame &f [[buffer(0)]],
                                texture2d<float> scene [[texture(0)]], texture2d<float> glow [[texture(1)]]) {
        float4 c = scene.sample(linearClamp, in.uv);
        float3 halo = glow.sample(linearClamp, in.uv).rgb;
        float2 size = f.view.zw, at = in.uv * size;
        if (f.iris.z > 0) {
            // 落到底之後，外面的宇宙從一個光點重新打開。
            float2 q = float2(in.uv.x * 2 - 1 - f.view.x, 1 - in.uv.y * 2 - f.view.y) * float2(size.x / size.y, 1);
            float d = length(q), soft = 0.03 + 0.10 * f.iris.x;
            float seen = smoothstep(f.iris.x + soft, f.iris.x - soft, d);
            float edge = (d - f.iris.x) / (0.03 + 0.07 * f.iris.x);
            c.rgb *= seen;
            halo *= seen;
            c.a = mix(1.0, c.a, seen);
            float3 light = mix(f.hot.rgb, float3(1), 0.55);
            c.rgb += light * (exp(-edge * edge) + 0.25 * exp(-abs(edge) * 0.55)) * f.iris.y;
            // 光點炸開時的光芒：長短不一的細絲。
            float2 way = q / max(d, 1e-4);
            float ray = pow(vnoise(way * 15.0 + 40.0) * vnoise(way * 5.0 + 9.0), 1.8);
            float reach = d / (0.10 + 5.0 * ray * f.iris.w);
            c.rgb += light * f.iris.w * (exp(-d * d * 160.0) * 3.0 + 0.018 / (d + 0.02) + 0.9 * exp(-reach * 1.6) * mix(1.0, 1 - seen, saturate(f.iris.x * 4 - 0.4) * step(f.iris.x, 8.9)));
        }
        c.rgb = hole_expose(c.rgb);
        halo = 1 - exp(-halo * 0.26);
        c.rgb = softClip(c.rgb + halo * (1 - 0.6 * c.rgb));
        c.a = saturate(max(c.a + max(halo.r, max(halo.g, halo.b)) * (1 - c.a), max(c.r, max(c.g, c.b))));
        float2 gap = min(at, size - at);
        float soft = min(24.0, size.y * 0.15) * f.cool.w;
        float mask = smoothstep(0.0, min(soft * 1.5, size.x * 0.25), gap.x) * smoothstep(0.0, soft, gap.y) * edge_mask(at, size, min(14.0, size.x * 0.25));
        return dither(c * mask, in.position.xy);
    }
    """
}
