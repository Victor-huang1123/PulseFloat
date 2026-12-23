/// 爆點的水幕：每個像素直接解出「這個高度的水是什麼時候離開噴嘴的」（上升與下落各一個解），
/// 速度為 0 的地方水最密，水冠因此自己浮現。只在爆點進行中才畫。
enum FountainCurtainShaders {
    static let source = """

    constant float fountainPour = 0.48;   // 水砲噴多久

    // 水幕在 x（−1…1）的最高點：中央與每支水砲的位置比較高，像一頂王冠。
    inline float fountainCrown(float q, float column, float shift) {
        float points = pow(max(0.5 + 0.5 * cos(q * PI * 9 + shift), 0.0), 1.6);
        return (127 - 24 * q * q) * (0.89 + 0.09 * points) * (0.93 + 0.09 * column);
    }
    inline float fountainFuse(float q) { return 0.19 * abs(q); }

    fragment float4 fountain_curtain_fragment(FullscreenOut in [[stage_in]], constant FountainView &v [[buffer(0)]], const device FountainJet *jets [[buffer(1)]]) {
        float2 p = in.uv * v.frame.xy - float2(v.frame.x * 0.5, v.frame.z);
        float q = p.x / (v.basin.x * 0.93), y = fountainFront(v, p.x) - p.y;
        // 兩端撕開成水絲，不是一條垂直的切線。
        float side = smoothstep(1.03, 0.93, abs(q) + 0.05 * vnoise(float2(p.x * 0.9, 5)) + 0.05 * vnoise(float2(p.x * 0.25, y * 0.06 + 9 * v.drop.y)));
        if (side <= 0 || y < 0) return 0;
        float t = v.drop.y + 0.034 - fountainFuse(q), g = v.flow.x;
        if (t <= 0) return 0;
        float f = clamp(q, -1.0, 1.0) * 0.5 + 0.5, cell = q * 9 * 0.5 + 0.5;
        float gun = (fract(cell) - 0.5) / 9 * 2 * v.basin.x * 0.93;   // 離最近一支水砲多遠
        float density = 0, white = 0;
        // 每支水砲點火的那一下，池面炸開一圈水花。
        float puff = 3 + 90 * t, skirt = t > 0.3 ? 0.0 : exp(-gun * gun / (puff * puff)) * exp(-y / (4 + 95 * t)) * exp(-t / 0.075)
            * (0.5 + 1.6 * vnoise(float2(gun, y) * 0.8 / (0.3 + 4 * t) + 40 * abs(q))) * (1 + 1.4 * exp(-q * q * 40));
        int layers = v.mood.x < 1 ? 1 : 3;
        for (int layer = 0; layer < layers; layer++) {
            float seed = float(layer) * 57 + 11;
            float column = vnoise(float2(p.x * 0.55 + seed, 3)) * 0.6 + vnoise(float2(p.x * 1.9 + seed, 9)) * 0.4;
            float top = fountainCrown(q, column, float(layer) * 2.1) * (1 - 0.085 * float(layer) * (0.6 + 0.8 * vnoise(float2(p.x * 0.05, seed)))), speed2 = 2 * g * top, rest = speed2 - 2 * g * y;
            if (rest <= 0) continue;
            float root = sqrt(rest), launch = sqrt(speed2);
            float pour = fountainPour * (0.82 + 0.3 * column);
            float crowd = min(250 / (root + 52), 2.5);
            for (int branch = 0; branch < 2; branch++) {
                float tau = (launch + (branch == 0 ? -root : root)) / g, emitted = t - tau;
                if (emitted < 0 || emitted > pour) continue;
                float gate = smoothstep(0.0, 0.025, emitted) * smoothstep(pour, pour - 0.10, emitted);
                // 每支水砲往上越來越寬，到頂端連成一整片。
                float wide = 1.7 + 110 * tau * tau, plume = exp(-gun * gun / (wide * wide));
                plume = mix(plume, 1.0, smoothstep(0.14, 0.34, tau));
                float threads = vnoise(float2(p.x * (branch == 0 ? 1.1 : 0.85) + seed, emitted * 34 + seed));
                float beads = v.mood.x < 1 ? threads : vnoise(float2(p.x * 2.3 + seed * 3, emitted * 95 + 40));
                float torn = smoothstep(0.30, 0.80, threads * 0.55 + beads * 0.45);
                float amount = gate * plume * crowd * (branch == 0 ? 0.42 + 0.80 * torn : (0.16 + 1.25 * torn) * (1 + 0.9 * smoothstep(1.15, 1.4, v.drop.x)) * mix(1.0, 1.5, smoothstep(200.0, 500.0, root)));
                if (branch == 0) {
                    // 水砲本身：一根又亮又密的水芯。
                    float bore = (1.0 + 17 * tau) * (0.75 + 0.5 * threads), shaft = exp(-gun * gun / (bore * bore)) * gate * (0.35 + 1.1 * torn) * exp(-tau * 3.4);
                    amount += shaft * 1.8;
                    white += shaft * 0.7;
                }
                density += amount;
                white += amount * exp(-root * root / 22000);
            }
        }
        if (density + skirt <= 0) return 0;
        density /= float(layers) * 0.62;
        white /= float(layers) * 0.62;
        density += skirt;
        white += skirt * 0.6;
        // 燈往兩側掃過水幕，顏色跟著移動；每一段的亮度仍是那個頻段的音量。
        float age = v.drop.x, sweep = age * 0.55;
        float3 color = fountainTone(v, 0.5 + 0.5 * sin(abs(q) * 3.0 - sweep * 5.0 + 0.4 * sin(y * 0.03 + age * 3)));
        color = mix(color, fountainTone(v, f), 0.35);
        float lean = p.x - (y - 40) * 0.35, reach = v.basin.x;
        float swing = sin(age * 3.4 - 1.2) * 0.8;
        float beamA = exp(-pow((lean - swing * reach) / (reach * 0.13), 2.0));
        float beamB = exp(-pow((p.x + (y - 40) * 0.35 + swing * reach) / (reach * 0.13), 2.0));
        int near = clamp(int(f * float(fountainJets)), 0, fountainJets - 1);
        float lamp = min(jets[near].lamp.w, 2.6);
        float light = 0.32 + (0.28 * lamp + 0.55 * v.drift.z * v.mood.y) * exp(-y / 50) + 0.85 * (beamA + beamB) * min(1.3, v.mood.y);
        color = mix(color, float3(1), saturate(white * 0.22));
        return float4(color * density * light * side * v.drop.z, 0);
    }

    // 水幕撕開的水滴，以及大雨落回池面時濺起的水花。
    vertex FountainDotOut fountain_burst_vertex(uint vid [[vertex_id]], uint instance [[instance_id]], constant FountainView &v [[buffer(0)]]) {
        float3 r = hash31(float(instance) * 1.73 + v.drop.w * 512), r2 = hash31(float(instance) * 3.19 + v.drop.w * 97 + 3);
        float q = r.x * 1.94 - 0.97, x = q * v.basin.x * 0.93, g = v.flow.x;
        float tau = v.drop.y + 0.034 - fountainFuse(q) - fountainPour * r.y;
        if (tau <= 0) return fountainNone();
        float speed = sqrt(2 * g * fountainCrown(q, r.z, 0) * (0.86 + 0.22 * r2.x)), land = 2 * speed / g, drift = (r2.y - 0.5) * 34;
        float3 color = mix(fountainTone(v, q * 0.5 + 0.5), float3(1), 0.5);
        float2 at, velocity;
        float size = 0.22 + 0.7 * pow(r2.z, 4.0), bright = 1.2;
        if (tau < land) {
            at = float2(x + drift * tau, speed * tau - 0.5 * g * tau * tau);
            velocity = float2(drift, speed - g * tau);
            bright *= smoothstep(0.05, 0.25, tau);
        } else {
            float t = tau - land, up = 130 + 190 * r2.x;
            if (t > 2 * up / g) return fountainNone();
            float sx = (r2.z - 0.5) * 130;
            at = float2(x + drift * land + sx * t, up * t - 0.5 * g * t * t);
            velocity = float2(sx, up - g * t);
        }
        return fountainDot(v, vid, float2(at.x, fountainFront(v, x) - at.y), velocity, size, color * bright * v.drop.z);
    }
    """
}
