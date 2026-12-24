/// 吸積盤與盤緣的火舌：在光線穿過盤面、穿過圓柱面的那一點著色。
extension BlackHoleShaders {
    static let disk = """
    // 溫度 → 顏色：外圍的冷色、主體、內緣，再往上是白熱。
    inline float3 hole_heat(constant HoleFrame &f, float t) {
        float3 c = mix(f.cool.rgb * 0.55, f.cool.rgb, smoothstep(0.0, 0.22, t));
        c = mix(c, f.mid.rgb, smoothstep(0.16, 0.58, t));
        c = mix(c, f.hot.rgb, smoothstep(0.54, 0.98, t));
        return mix(c, mix(f.hot.rgb, float3(1), f.hot.w), smoothstep(0.94, 1.45, t));
    }

    struct DiskPoint {
        float r, angle;      // 盤面極座標：0 朝向鏡頭、往右為正
        float shift;         // 都卜勒與重力紅移：大於 1 是朝我們來
        float2 across, along; // 一個像素在貼圖座標的大小
    };

    // 兩個錯開半週期的相位輪流接手，差速轉動的花紋才不會越捲越緊。
    inline float4 hole_weave(constant HoleFrame &f, texture2d<float> noise, DiskPoint p, float radius) {
        float omega = pow(3.0 / max(p.r, 1.2), 1.5);
        float v = (radius - 2.0) / 12.0;
        float4 sum = 0;
        for (int k = 0; k < 2; k++) {
            float phase = f.flow[k], weight = 1 - abs(2 * phase - 1);
            float turn = p.angle - f.flow.z - omega * (phase - 0.5) * f.seeds.z;
            // 紋路微微捲成螺旋，看得出在往裡面流。
            float2 uv = float2(turn / TAU + 0.35 * v, v + f.seeds[k]);
            sum += weight * noise.sample(holeNoise, uv, gradient2d(p.across, p.along));
        }
        // 兩張疊起來會變平，把對比拉回來。
        float even = f.flow.x, w = 1 - abs(2 * even - 1);
        float keep = 1 / sqrt(w * w + (1 - w) * (1 - w));
        return saturate((sum - 0.5) * keep + 0.5);
    }

    // 回傳 premultiplied 的發光色與不透明度。
    inline float4 hole_disk(constant HoleFrame &f, constant GPUAudio &audio, constant float *levels, texture2d<float> noise, DiskPoint p) {
        float inner = f.shape.x, outer = f.shape.y;
        float radius = inner + (p.r - inner) * f.shape.z;
        if (radius > outer * 1.12 || p.r < inner * 0.7) return 0;
        float4 n = hole_weave(f, noise, p, radius);
        float t = (radius - inner) / (outer - inner);
        float body = smoothstep(inner * 0.76, inner * 1.06, p.r + 0.35 * (n.b - 0.5));
        float rim = (1 - smoothstep(0.62, 1.03, t + 0.26 * (n.b - 0.5) + 0.12 * (n.r - 0.5))) * (1 - smoothstep(0.90, 1.04, t));
        float density = body * rim;
        if (density < 0.002) return 0;

        float place = p.r * sin(p.angle) / 11.0;
        float band = hole_band(levels, 0.5 + 0.5 * place) * smoothstep(1.35, 0.95, abs(place));
        float lane = mix(n.r, n.g, 0.3);
        // 越往外條紋越分明，內緣是一整片白熱。
        float carve = mix(0.45, 1.25, smoothstep(0.0, 0.5, t));
        float weave = saturate(1 + (lane - 0.66) * 1.9 * carve) * (0.55 + 0.8 * n.b);

        float shift = mix(1.0, p.shift, f.light.z);
        float glow = pow(inner / max(p.r, inner * 0.8), 1.6);
        float heat = 1.04 * pow(inner / max(radius, inner * 0.8), 1.15) * shift * (0.8 + 0.42 * lane);
        float power = (0.26 + 1.40 * glow) * weave * pow(shift, 2.4) + n.a * (0.12 + 0.9 * glow) * shift;

        // 頻譜：這個方位的頻段讓盤面從中段往外亮起來。
        float reach = smoothstep(0.12, 0.45, t);
        power += band * band * reach * (0.08 + 1.3 * lane * lane * lane) * 0.20 * f.light.w;
        heat += band * band * reach * 0.09;

        // 大鼓：熱物質的環由內緣往外跑，後面拖著變冷的尾巴。
        for (int i = 0; i < 6; i++) {
            float4 k = audio.kicks[i];
            if (k.y <= 0) continue;
            float front = inner + 11.5 * (1 - exp(-k.x * 2.5));
            float d = radius - front + 0.8 * (n.b - 0.5), width = 0.45 + 0.6 * k.x;
            float ring = d > 0 ? exp(-d * d / (width * width * 0.18)) : exp(d / (width * 1.25));
            float force = pow(k.y, 1.5) * f.ripple.z * exp(-k.x * 3.0) * ring * (0.35 + 1.15 * lane);
            power += 5.6 * force;
            heat += 0.8 * force;
        }
        // 小鼓：靠近鏡頭的一側爆開幾個亮斑，被剪成短絲。
        for (int i = 0; i < 6; i++) {
            float4 s = audio.snaps[i];
            if (s.y <= 0.12 || s.x > 0.6) continue;
            for (int j = 0; j < 3; j++) {
                float2 h = hash22(float2(s.w * 91.7 + j * 7.3, 3.1 + j));
                float at = (h.x * 2 - 1) * 1.45, orbit = 4.4 + 5.6 * h.y;
                float turn = p.angle - at - s.x * 2.4 * pow(3.0 / orbit, 1.5) * 2.0;
                turn -= TAU * round(turn / TAU);
                float2 q = float2(turn * p.r / (0.75 + 3.4 * s.x), (p.r - orbit) / (0.34 + 0.35 * s.x));
                float spot = exp(-dot(q, q)) * s.y * s.y * exp(-s.x * 6.5) * f.ripple.z;
                power += spot * (2.6 + 2.6 * n.r);
                heat += spot * 0.9;
            }
        }
        // 爆點：點火的波前掃過的地方都是白熱的，之後慢慢冷卻。
        if (f.mood.y > 0) {
            float lit = smoothstep(f.mood.y + 0.5, f.mood.y - 0.9, radius), edge = (radius - f.mood.y) / 0.8;
            power = power * mix(0.22, 1.0 + 0.7 * f.mood.z, lit) + 5.0 * f.mood.z * exp(-edge * edge);
            heat += lit * 0.28 * f.mood.z - (1 - lit) * 0.35 + 0.6 * f.mood.z * exp(-edge * edge);
        }
        heat *= 1 - 0.5 * f.mood.x;
        power *= (1 - 0.62 * f.mood.x) * f.light.x;

        float opacity = saturate(density * (0.60 + 0.95 * lane + 0.8 * glow)) * f.mid.w;
        float3 color = hole_heat(f, heat) * power;
        color = mix(f.dust.rgb * 0.5 + color * 0.35, color, saturate(0.25 + lane * 1.6 + glow));
        // 外圍稀薄的地方只有光、沒有影子，淺色桌布上才不會髒。
        float bright = max(color.r, max(color.g, color.b));
        opacity = min(opacity, mix(1.0, bright * density * 2.6, smoothstep(0.30, 0.75, t)));
        return float4(color * density, opacity);
    }

    // 盤緣的火舌：y 是離盤面的高度，side 是在圓柱面上由左到右的位置 -1…1。上下對稱，被旋渦往外甩。
    inline float4 hole_flame(constant HoleFrame &f, constant GPUAudio &audio, constant float *levels, texture2d<float> noise,
                             float y, float side, float shift, int sheet) {
        float t = 0.5 + 0.5 * side * 1.03;
        float loud = hole_band(levels, t);
        float leap = 0;
        for (int i = 0; i < 6; i++) {
            float4 s = audio.snaps[i];
            if (s.y <= 0.3) continue;
            float d = (side - (hash11(s.w * 57.0 + 2.0 + sheet) * 1.7 - 0.85)) / 0.045;
            leap += s.y * exp(-d * d) * exp(-s.x * 7.0) * f.ripple.z;
        }
        float tall = f.shape.w * (0.10 + 0.95 * pow(loud, 1.35) + 0.55 * leap) * (sheet == 0 ? 1.0 : 0.62) * (y < 0 ? 1.12 : 0.88);
        float v = abs(y) / max(tall, 0.02);
        if (v > 1.25) return 0;
        // 火舌是直立的細絲：貼圖拉長的方向朝上，往外捲動。
        float2 uv = float2(abs(y) * 0.045 - f.flow.w, side * 0.62 + 0.013 * sin(abs(y) * 2.4 + side * 9) + sheet * 0.41 + (y < 0 ? 0.23 : 0));
        float4 n = noise.sample(holeNoise, uv, level(0.6));
        float2 fine = noise.sample(holeNoise, float2(uv.x * 1.7, uv.y * 2.3), level(1.0)).rg;
        float tongue = saturate(1.12 - v - 0.85 * v * (1 - n.r) - 0.3 * (1 - fine.x) * v);
        float ends = smoothstep(0.90, 0.72, abs(side));
        float body = tongue * tongue * ends * smoothstep(0.02, 0.16, loud + leap);
        float core = body * (0.35 + 1.25 * fine.x * n.r) * (0.38 + 1.15 * smoothstep(0.0, 0.55, v));
        float heat = (0.26 + 0.62 * tongue * loud + 0.35 * leap) * mix(1.0, shift, 0.5 * f.light.z);
        float power = core * (0.25 + 1.6 * loud + 1.4 * leap) * f.light.w * (sheet == 0 ? 1.0 : 0.6) * (1 - 0.6 * f.mood.x);
        return float4(hole_heat(f, heat) * power, saturate(body * 0.5) * smoothstep(0.0, 0.4, v));
    }
    """
}
