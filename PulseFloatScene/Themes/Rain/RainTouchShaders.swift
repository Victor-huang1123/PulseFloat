/// 手指碰過的玻璃：擦掉霧的痕跡、推到邊緣的水脊、指印。只接在 `rain_glass_touch` 裡，沒有人碰時完全不編進平常的玻璃。
enum RainTouchShaders {
    static let text = """
    // 與 Swift 的 RainTouch.Uniforms 相同。
    struct RainTouched {
        float4 finger;     // x、y、有多用力 0…1、半徑
        float4 drift;      // 拖動視窗時，外面的街道慢半拍（xy）；z 是指印有幾個
        float4 bounds;     // 所有指印的範圍（左上 xy、右下 zw）：外面的像素不必一個一個比
        float4 prints[4];  // x、y、按下後的秒數（−1 表示沒有）、還剩多清楚 0…1
        float4 pads[4];    // 指腹的半寬（半高是 1.3 倍）、傾斜的 cos 與 sin、亂數
    };

    // 痕跡外面那圈白霧到幾倍半徑為止。
    constant float HALO = 2.7;
    vertex QuadOut rain_stroke_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant RainUniforms &u [[buffer(1)]],
                                      const device TrackInstance *list [[buffer(2)]]) {
        TrackInstance t = list[iid];
        float2 a = t.ends.xy, b = t.ends.zw, axis = b - a;
        float len = length(axis), r = t.shape.x * mix(1.0, HALO, t.shape.w);
        axis = len > 1e-5 ? axis / len : float2(1, 0);
        float2 corner = quad_corner(vid);
        float2 p = (a + b) * 0.5 + float2(-axis.y, axis.x) * corner.x * r + axis * corner.y * (len * 0.5 + r);
        QuadOut out;
        out.position = stage_position(p, u.stage.x);
        out.local = p;
        out.a = t.ends;
        out.b = t.shape;
        return out;
    }
    // r 離邊緣多深（1 是中線，隨時間收窄到 0）、g 剛擦過多久、b 外面那圈白霧；同一點取最大的，重疊的筆觸不會互相加亮。
    fragment float4 rain_stroke(QuadOut in [[stage_in]]) {
        float f = 1 - sdSegment(in.local, in.a.xy, in.a.zw) / in.b.x;
        float halo = in.b.w * (1 - in.b.y) * smoothstep(1 - HALO, 0.0, f);
        return float4(max(f - in.b.y, 0.0), in.b.z * smoothstep(0.0, 0.05, f), halo, 0);
    }

    struct Wiped {
        float open;     // 有多乾淨 0…1
        float ridge;    // 推到邊緣的水有多厚 0…1
        float2 slope;   // 水脊表面的方向（−1…1）
        float film;     // 剛擦過時殘留的水膜：順著筆觸的細紋 −1…1
        float halo;     // 手的溫度與推開的水氣讓四周的霧更白 0…1
    };

    inline Wiped rain_wiped(float2 uv, float2 p, texture2d<float> stroke, float height, constant RainTouched &t) {
        Wiped w = { 0, 0, float2(0), 0, 0 };
        float3 s = stroke.sample(linearClamp, uv).rgb;
        w.halo = s.z;
        if (s.x <= 0) return w;
        // 霧從邊緣往裡爬，不整齊。
        float ragged = 0.65 * vnoise(p * 27.0) + 0.35 * vnoise(p * 73.0);
        w.open = smoothstep(0.0, mix(0.42, 0.13, s.y), s.x - ragged * mix(0.34, 0.06, s.y));
        if (s.y <= 0.01) return w;
        // 剛擦過時殘留的水膜：順著筆觸（等深的地方）的細紋。
        w.film = s.y * (vnoise(float2(s.x * 9.0, dot(p, float2(2.1, 1.6)))) - 0.5) * 2 * smoothstep(0.10, 0.25, s.x);
        // 水脊：下緣最厚、手指前方也推著一道，被表面張力拉成一截一截。
        float bow = t.finger.z * exp(-pow(distance(p, t.finger.xy) / (1.3 * t.finger.w) - 0.7, 2.0) * 9.0);
        float beads = vnoise(p * 34.0 + 9.0), lumpy = 0.45 + 1.35 * beads * beads;
        if (s.x >= 2 * (0.285 + 0.10 * bow) * lumpy) return w;
        float2 e = 1.5 / float2(stroke.get_width(), stroke.get_height());
        float2 inward = float2(stroke.sample(linearClamp, uv + float2(e.x, 0)).r - stroke.sample(linearClamp, uv - float2(e.x, 0)).r,
                               stroke.sample(linearClamp, uv + float2(0, e.y)).r - stroke.sample(linearClamp, uv - float2(0, e.y)).r);
        inward /= max(length(inward), 1e-4);
        float thick = (0.045 + 0.24 * saturate(-inward.y) + 0.10 * bow) * lumpy, q = (s.x - thick) / thick;
        if (abs(q) < 1) {
            // 細到不足一個像素的地方淡掉，才不會變成一排虛線。
            w.ridge = (1 - q * q) * saturate(s.y * 1.6) * smoothstep(0.7, 1.9, thick * t.finger.w * height);
            w.slope = -inward * q;
        }
        return w;
    }

    // 指腹上的紋路：核心是渦，往下攤平成一道道弧。q 是指腹座標（邊緣長度 1）；回傳紋路凸起的地方 0…1。
    inline float fingerprint(float2 q, float seed) {
        float2 c = q - float2(0.08 * (seed - 0.5), -0.12);
        c.x /= 1 + 0.55 * max(c.y, 0.0);
        c += (float2(vnoise(q * 2.3 + seed * 31.0), vnoise(q * 2.3 + seed * 57.0 + 9.0)) - 0.5) * 0.20;
        float r = length(c * float2(1.0, c.y > 0 ? 0.62 : 0.92));
        float phase = r * 7.4 + atan2(c.y, c.x) / 6.2832;
        return smoothstep(-0.35, 0.35, cos(phase * 6.2832) + 0.55 * (vnoise(q * 9.0 + seed * 13.0) - 0.5));
    }

    // 指印：指腹的溫度讓四周蒙上一圈霧，紋路碰到玻璃的地方才乾淨。改寫 open；回傳那圈霧有多濃。
    inline float rain_prints(float2 p, constant RainTouched &t, thread float &open) {
        float mist = 0;
        if (any(p < t.bounds.xy) || any(p > t.bounds.zw)) return mist;
        for (int i = 0; i < int(t.drift.z); i++) {
            float4 k = t.prints[i], pad = t.pads[i];
            if (k.z < 0 || k.w <= 0) continue;
            float2 d = p - k.xy;
            if (dot(d, d) > 5.0 * pad.x * pad.x) continue;
            float2 q = float2(pad.y * d.x + pad.z * d.y, (pad.y * d.y - pad.z * d.x) / 1.3) / pad.x;
            float L = length(q);
            float rough = vnoise(p * 30.0 + pad.w * 40.0) - 0.5;
            float skin = smoothstep(1.03, 0.88, L + rough * 0.22) * (0.82 + 0.36 * (vnoise(p * 19.0 + 4.0) - 0.2));
            float breath = smoothstep(1.62, 1.08, L + rough * 0.35) * k.w;
            float lines = fingerprint(q, pad.w) * saturate(skin);
            open = mix(open, lines * k.w, breath);
            mist = max(mist, breath);
        }
        return mist;
    }

    // 按下時玻璃彎了一下：一圈細細的波往外走。回傳亮度，push 是折射的位移。
    inline float rain_rings(float2 p, constant RainTouched &t, thread float2 &push) {
        float ring = 0;
        // 新的在後面：碰到第一個已經走完的就不用再看了。
        for (int i = int(t.drift.z) - 1; i >= 0 && t.prints[i].z <= 0.7; i--) {
            float4 k = t.prints[i];
            float2 o = p - k.xy;
            float L = length(o), width = 0.020 + 0.085 * k.z, z = (L - \(RainTouch.ringStart) - \(RainTouch.ringSpeed) * k.z) / width;
            if (abs(z) > 3) continue;
            float g = exp(-z * z) * exp(-k.z / 0.17);
            push -= o / max(L, 1e-3) * z * g * 0.045;
            ring += g * 0.55;
        }
        return ring;
    }

    """
}
