/// 爆點的座頭鯨：由光點組成的立體身體（脊線＋剖面＋鰭），底下墊一層很淡的半透明身體。
/// 鯨魚座標：長度 1，x 由尾 −0.5 到吻端 +0.5，y 向上，z 朝牠的左側。
enum JellyfishWhaleShader {
    static let source = """

    constant float WHALE_TOP[13]    = {0.006, 0.030, 0.043, 0.055, 0.070, 0.080, 0.084, 0.080, 0.070, 0.054, 0.038, 0.027, 0.021};
    constant float WHALE_BOTTOM[13] = {-0.028, -0.072, -0.100, -0.118, -0.126, -0.122, -0.108, -0.088, -0.066, -0.046, -0.032, -0.023, -0.018};
    constant float WHALE_WIDE[13]   = {0.022, 0.050, 0.068, 0.082, 0.092, 0.095, 0.091, 0.080, 0.064, 0.045, 0.028, 0.017, 0.011};
    inline float whale_curve(constant float *v, float t) {
        float x = saturate(t) * 12.0;
        int i = min(int(x), 11);
        float f = x - float(i);
        float a = v[max(0, i - 1)], b = v[i], c = v[i + 1], d = v[min(12, i + 2)];
        return b + 0.5 * f * (c - a + f * (2.0 * a - 5.0 * b + 4.0 * c - d + f * (3.0 * (b - c) + d - a)));
    }
    // t 0 吻端…1 尾柄；a 繞身體一圈，0 在背脊。
    inline float3 whale_body(float t, float a) {
        float top = whale_curve(WHALE_TOP, t), bottom = whale_curve(WHALE_BOTTOM, t), wide = whale_curve(WHALE_WIDE, t);
        float c = cos(a), mid = (top + bottom) * 0.5;
        // 吻端圓鈍。
        float nose = sqrt(saturate(t / 0.035)) * 0.6 + 0.4;
        float hump = (jelly_bump((t - 0.655) / 0.024) * 0.034 + jelly_bump((t - 0.72) / 0.05) * 0.008) * jelly_pow(max(c, 0.0), 14.0);
        return float3(0.5 - t, mid + (top - bottom) * 0.5 * c * nose + hump, wide * sin(a) * nose);
    }
    // 胸鰭：u 根部…1 尖端，v −1 前緣…1 後緣。長度約體長的三分之一，前緣有瘤。
    inline float3 whale_flipper(float u, float v, float side, float flap) {
        // 近側的往後掃，遠側的往下張開，兩片才分得清楚。
        float3 out = side < 0 ? float3(-0.80 - 0.35 * u, -0.30 - 0.20 * u + flap * (0.4 + u), 0.62)
                              : float3(-0.10 - 0.55 * u, -0.80 - 0.10 * u + flap * (0.4 + u), 0.45);
        float3 span = normalize(out) * u * 0.335;
        float chord = 0.040 * (1.0 - 0.50 * u) * jelly_pow(saturate(1.0 - jelly_pow(u, 5.0)), 0.6) * (0.75 + 0.45 * smoothstep(0.0, 0.25, u));
        float knob = v < 0 ? 0.0045 * sin(u * 34.0) * smoothstep(0.1, 0.3, u) : 0.0;
        float3 p = float3(0.215, -0.072, 0.072) + span + float3(0.86, -0.46, 0.15) * (-v * chord + knob);
        p.z *= side;
        return p;
    }
    // 尾鰭：w −1…1 左右，v 0 前緣…1 後緣；中央有缺口。
    inline float3 whale_fluke(float w, float v) {
        float b = abs(w);
        float lead = -0.475 - 0.115 * jelly_pow(b, 1.45);
        float trail = -0.558 - 0.012 * jelly_bump((b - 0.32) / 0.2) * 2.4 - 0.055 * b + 0.030 * exp(-b * b * 90.0);
        trail = min(trail, lead - 0.001);
        trail = mix(trail, lead, smoothstep(0.80, 1.0, b));
        return float3(mix(lead, trail, v), 0.0015 + 0.012 * b, w * 0.205);
    }
    // 尾巴慢慢上下擺：越靠尾端幅度越大，也越晚。
    inline float3 whale_swim(float3 p, float phase) {
        float t = 0.5 - p.x;
        float bend = jelly_pow(max(t - 0.12, 0.0), 2.1);
        p.y += 0.115 * bend * sin(phase - 2.6 * t) - 0.05 * bend;
        return p;
    }
    // 鯨魚座標 → 畫面座標（z 朝觀眾，保留給明暗與透視）。
    inline float3 whale_view(constant JellyFrame &f, float3 p) {
        float yaw = f.whale.z, roll = f.whale.w, nose = f.whale2.w;
        float2 yz = float2x2(cos(roll), sin(roll), -sin(roll), cos(roll)) * p.yz;
        p = float3(p.x, yz);
        float2 xy = float2x2(cos(nose), sin(nose), -sin(nose), cos(nose)) * p.xy;
        p = float3(xy, p.z);
        // 頭朝左：x 反向，z 跟著翻面，左右手系不變。
        return float3(-p.x * cos(yaw) - p.z * sin(yaw), p.y, p.x * sin(yaw) - p.z * cos(yaw));
    }
    constant float WHALE_SIZE = 1.86;
    inline float4 whale_place(constant JellyFrame &f, float3 p) {
        float near = 1.0 / (1.0 - p.z * 0.45);
        return jelly_place(f, f.whale.xy, p.xy * near * WHALE_SIZE);
    }
    struct WhalePoint { float3 p, n; float light; };
    // part 0 身體、1 近側胸鰭、2 遠側胸鰭、3 尾鰭。
    inline float3 whale_surface(constant JellyFrame &f, int part, float u, float v) {
        float phase = f.whale2.x, flap = 0.16 * sin(phase * 0.5 + 0.6);
        float3 p = part == 0 ? whale_body(u, v * TAU) : part == 3 ? whale_fluke(u * 2.0 - 1.0, v) : whale_flipper(u, v * 2.0 - 1.0, part == 1 ? -1.0 : 1.0, flap);
        return whale_view(f, whale_swim(p, phase));
    }
    inline float3 whale_normal(constant JellyFrame &f, int part, float u, float v) {
        const float e = 0.006;
        float3 a = whale_surface(f, part, min(1.0, u + e), v) - whale_surface(f, part, max(0.0, u - e), v);
        float3 b = whale_surface(f, part, u, v + e) - whale_surface(f, part, u, v - e);
        float3 n = cross(b, a);
        n = part == 0 ? n : n * sign(n.z + 1e-9);
        return normalize(n + float3(0, 0, 1e-9));
    }
    // 喉腹褶：下巴到肚臍，沿身體的平行溝。
    inline float whale_groove(float t, float v) {
        float a = abs(fract(v) - 0.5);          // 0 在腹中線
        float lane = 0.5 + 0.5 * cos(a * TAU * 22.0);
        return jelly_pow(lane, 4.0) * smoothstep(0.235, 0.205, a) * smoothstep(0.015, 0.05, t) * smoothstep(0.56, 0.44, t);
    }
    // 光由傘頂方向的上方照下來，加上側面的輪廓光。
    inline float whale_light(float3 n) {
        float rim = jelly_pow(saturate(1.0 - abs(n.z)), 1.7);
        float top = saturate(dot(n, normalize(float3(0.25, 0.85, 0.35))));
        return 0.16 + 0.95 * rim + 0.42 * top;
    }
    inline float whale_ignite(constant JellyFrame &f, float2 p, float jitter) {
        float since = f.front.w - jelly_arrival(length(p - f.front.xy)) - jitter;
        return since <= 0 ? 0.0 : (1.0 - exp(-since * 16.0)) * (1.0 + 1.3 * exp(-since * 5.0));
    }

    vertex SnowOut whale_point_vertex(uint vid [[vertex_id]], uint inst [[instance_id]], constant JellyFrame &f [[buffer(1)]], constant uint4 &draw [[buffer(3)]]) {
        float3 h = hash31(float(inst) * 1.193 + 0.7), g = hash31(float(inst) * 0.737 + 31.3);
        // R2 低差異序列：點分布均勻，不會結塊。
        float2 r = fract(float2(0.7548776662, 0.5698402910) * float(inst % 40000u) + h.xy * 0.02);
        float pick = float(inst % 100u) / 100.0;
        int part = pick < 0.66 ? 0 : pick < 0.77 ? 1 : pick < 0.86 ? 2 : 3;
        float u = r.x, v = r.y, light = 1, size = 1;
        if (part == 0) {
            u = jelly_pow(r.x, 1.12);
            float mark = whale_groove(u, v);
            if (g.x < 0.05) {
                // 嘴線與眼睛。
                u = g.y < 0.12 ? 0.200 : 0.012 + 0.185 * g.z;
                float bend = u < 0.15 ? 0.0 : (u - 0.15) * 0.65;
                v = (g.x < 0.025 ? 0.262 : 0.738) + (g.x < 0.025 ? bend : -bend);
                if (g.y < 0.12) { v += (h.z - 0.5) * 0.008 - (g.x < 0.025 ? 0.012 : -0.012); u += (h.y - 0.5) * 0.006; }
                light = g.y < 0.12 ? 2.4 : 1.5;
            } else {
                light = 0.72 + 2.2 * mark;
                // 溝與溝之間留暗。
                float belly = smoothstep(0.24, 0.20, abs(v - 0.5)) * smoothstep(0.55, 0.45, u);
                light *= mix(1.0, 0.35 + mark, belly);
                // 背上的光斑。
                light *= 0.75 + 0.6 * vnoise(float2(u * 26.0, v * 30.0));
            }
        } else {
            // 三分之一的點集中在鰭的邊緣，輪廓才清楚。
            if (g.x < 0.42) { v = part == 3 ? (g.y < 0.55 ? 0.99 : 0.01) : (g.y < 0.62 ? 0.015 : 0.985); light = 1.7; }
            else { light = 0.75; }
        }
        float3 p = whale_surface(f, part, u, v), n = whale_normal(f, part, u, v);
        SnowOut o;
        o.soft = 0;
        o.p = 0;
        o.color = 0;
        o.position = float4(-9, -9, 0, 1);
        if (part == 0 && n.z < -0.02) return o;
        float near = 1.0 / (1.0 - p.z * 0.45);
        float2 at = p.xy * near * WHALE_SIZE;
        float power = whale_light(part == 0 ? n : normalize(n + float3(0, 0, -0.35) * sign(n.z))) * light;
        if (part == 2) power *= 0.62;
        power *= whale_ignite(f, f.whale.xy + at, 0.10 * g.z);
        // 散開：由尾到頭、隨機早晚，順著水流飄成海雪。
        float loose = saturate(f.whale2.z * 1.9 - 0.55 * h.z - 0.35 * saturate(0.5 + p.x));
        float2 away = curl(at * 2.3 + 4.0, 0.7) * 0.16 + (g.xy - 0.5) * 0.16 + float2(0.05, 0.03);
        at += away * loose * loose * 1.5;
        power *= (1.0 - smoothstep(0.35, 1.0, loose)) * f.whale2.y;
        float shimmer = 0.80 + 0.40 * hash11(floor(g.y * 40.0) + floor(f.front.w * 14.0 + g.x * 9.0) * 1.7);
        power *= mix(1.0, shimmer, 0.7);
        float px = f.map.z / 310.0;
        float want = (0.56 + 0.62 * h.z * h.z) * px * size * near, radius = max(want, 0.5);
        if (power < 0.01) return o;
        float2 q = float2(vid & 1, vid >> 1) * 2.0 - 1.0;
        o.position = jelly_place(f, f.whale.xy, at + q * radius * 2.0 / f.map.z);
        o.p = q * 2.0;
        float3 tone = palette3(f.tint, saturate(0.32 + 0.45 * (part == 0 ? n.y : 0.15) + 0.25 * at.x));
        o.color = float4(mix(tone, float3(1), 0.18 * saturate(power - 0.6)) * power * min(1.0, want / radius) * 0.82, saturate(power * 0.55));
        return o;
    }

    struct WhaleOut { float4 position [[position]]; float3 n; float2 uv; float2 look; };
    // 身體 row 為繞圈的帶，鰭為展向的帶；draw.x 是部位。
    vertex WhaleOut whale_skin_vertex(uint vid [[vertex_id]], uint row [[instance_id]], constant JellyFrame &f [[buffer(1)]], constant uint4 &draw [[buffer(3)]]) {
        int part = int(draw.x);
        float u = float(vid >> 1) / float(draw.y), v = float(row + (vid & 1)) / float(draw.z);
        float3 p = whale_surface(f, part, u, v);
        WhaleOut o;
        o.n = whale_normal(f, part, clamp(u, 0.01, 0.99), v);
        o.position = whale_place(f, p);
        o.uv = float2(u, v);
        float near = 1.0 / (1.0 - p.z * 0.45);
        o.look = float2(whale_ignite(f, f.whale.xy + p.xy * near * WHALE_SIZE, 0.04) * f.whale2.y * (1.0 - smoothstep(0.05, 0.55, f.whale2.z)), part == 2 ? 0.6 : 1.0);
        return o;
    }
    fragment JellyOut whale_skin_fragment(WhaleOut in [[stage_in]], constant JellyFrame &f [[buffer(1)]], constant uint4 &draw [[buffer(3)]]) {
        float3 n = normalize(in.n);
        JellyOut o;
        o.color = 0;
        o.light = 0;
        if (draw.x == 0 && n.z < 0) discard_fragment();
        float groove = draw.x == 0 ? whale_groove(in.uv.x, in.uv.y) : 0.0;
        float light = whale_light(n) * (1.0 + 1.3 * groove);
        float rim = jelly_pow(saturate(1.0 - abs(n.z)), 1.9);
        float a = saturate(0.17 + 0.60 * rim + 0.18 * groove) * saturate(in.look.x) * in.look.y;
        float3 body = mix(f.deep.rgb * 1.2, palette3(f.tint, 0.35 + 0.35 * n.y), saturate(light * 0.55));
        // 輪廓用飽和的深水色：淺色桌布上才有清楚的邊。
        body = mix(body, f.deep.rgb * 1.6, 0.65 * rim);
        o.color = jelly_solid(body * (0.78 + 0.35 * light) * a, a);
        return o;
    }

    """
}
