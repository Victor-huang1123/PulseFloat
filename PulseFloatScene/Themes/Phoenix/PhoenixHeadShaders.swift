/// 頭部：側面朝左，由貝茲曲線的距離場畫出鉤喙、眉、眼與頰羽。
enum PhoenixHeadShaders {
    static let source = """
    struct PhoenixHeadOut {
        float4 position [[position]];
        float2 at;                 // 以頭的半徑為 1，y 向上，喙朝 −x
        float px [[flat]];
    };

    vertex PhoenixHeadOut phoenix_head_vertex(uint vid [[vertex_id]], constant PhoenixFrame &f [[buffer(0)]]) {
        const float radius = 0.0375;
        float2 corner = float2((vid & 1) ? 2.0 : -2.7, (vid & 2) ? 1.5 : -2.0);
        float s = sin(f.head.z), c = cos(f.head.z);
        float2 p = f.head.xy + float2x2(c, s, -s, c) * corner * radius;
        PhoenixHeadOut out;
        out.position = f.head.w > 0.003 ? phoenixPosition(p, f) : float4(2, 2, 0, 1);
        out.at = corner;
        out.px = radius * f.view.z;
        return out;
    }

    // 二次貝茲曲線：回傳最近點的距離與參數。
    inline float2 phoenixCurve(float2 p, float2 a, float2 b, float2 c) {
        float best = 1e9, at = 0;
        for (int i = 0; i <= 10; i++) {
            float t = float(i) / 10.0;
            float d = length_squared(p - mix(mix(a, b, t), mix(b, c, t), t));
            if (d < best) { best = d; at = t; }
        }
        for (int i = 0; i < 2; i++) {
            float2 q = mix(mix(a, b, at), mix(b, c, at), at), v = 2.0 * mix(b - a, c - b, at), w = 2.0 * (a - 2.0 * b + c);
            at = saturate(at - dot(q - p, v) / max(dot(v, v) + dot(q - p, w), 0.02));
        }
        return float2(length(p - mix(mix(a, b, at), mix(b, c, at), at)), at);
    }

    fragment float4 phoenix_head(PhoenixHeadOut in [[stage_in]], constant PhoenixFrame &f [[buffer(0)]]) {
        float2 p = in.at;
        float px = in.px, heat = f.body2.x;
        // 頭骨：後腦圓、額頭平緩地接到喙，下面收進頸子。
        float skull = length((p - float2(0.10, 0.02)) / float2(0.98, 0.80)) - 1.0;
        skull = smin(skull * 0.86, length(p - float2(-0.62, -0.10)) - 0.50, 0.35);
        skull = smin(skull, sdSegment(p, float2(0.30, -0.25), float2(0.62, -1.35)) - 0.62, 0.40);

        float2 upper = phoenixCurve(p, float2(-0.78, 0.04), float2(-1.78, 0.30), float2(-1.98, -0.62));
        float beak = upper.x - 0.315 * pow(1.0 - upper.y, 0.62) - 0.015;
        float2 lower = phoenixCurve(p, float2(-0.70, -0.36), float2(-1.25, -0.34), float2(-1.55, -0.46));
        float jaw = lower.x - 0.130 * pow(1.0 - lower.y, 0.7) - 0.01;

        float head = saturate(0.5 - skull * px), bill = saturate(0.5 - beak * px), mandible = saturate(0.5 - jaw * px);
        // 頸部的下緣沒入胸羽。
        head *= smoothstep(-1.75, -1.05, p.y);
        float cover = max(head, max(bill, mandible));
        if (cover <= 0.002) return 0;

        // 頰羽：細短的筆觸由喙基往後腦流。
        float2 flow = p - float2(-1.0, -0.05);
        float around = atan2(flow.y, flow.x), out_ = length(flow);
        float strokes = vnoise(float2(around * 15.0, out_ * 3.2 + 3.0 * hash11(floor(around * 15.0))));
        float light = 0.62 + 0.40 * smoothstep(-0.7, 0.9, p.y + 0.25 * p.x);
        float3 col = mix(f.body.rgb, f.bright.rgb, 0.30 + 0.45 * smoothstep(-0.5, 0.9, p.y)) * light;
        col = mix(col, f.deep.rgb * 1.1, 0.42 * smoothstep(0.55, 0.25, strokes) * smoothstep(3.0, 9.0, px));
        col = mix(col, f.deep.rgb * 1.2, 0.55 * smoothstep(-0.55, -1.2, p.y));
        col += f.bright.rgb * 0.30 * smoothstep(-0.20, -0.02, skull) * smoothstep(-0.2, 0.7, p.y);

        // 眼先（喙到眼後的深色帶）讓眼神銳利。
        float2 e = p - float2(-0.40, 0.10);
        float lore = sdSegment(p, float2(-0.86, -0.04), float2(0.16, 0.16)) - 0.150 * (1.0 - 0.5 * abs(p.x + 0.4));
        col = mix(col, f.deep.rgb * 0.45, smoothstep(0.10, -0.05, lore) * 0.92);
        col = mix(col, f.deep.rgb * 0.75 + heat * 0.1, 0.0);

        float3 horn = mix(f.gold.rgb * 0.50 + f.deep.rgb * 0.25, f.gold.rgb, smoothstep(-0.30, 0.30, p.y + 0.35 * (p.x + 1.2)));
        horn *= 0.78 + 0.34 * smoothstep(0.22, 0.02, abs(upper.x - 0.16 * (1.0 - upper.y)));
        horn = mix(horn, f.deep.rgb * 0.7, smoothstep(0.75, 1.05, upper.y) * 0.55);
        horn *= 1.0 - 0.5 * smoothstep(0.07, 0.03, length((p - float2(-1.12, 0.10)) / float2(1.5, 0.8)));   // 鼻孔
        float3 low = f.gold.rgb * 0.46 + f.deep.rgb * 0.30;
        col = mix(col, low, mandible * (1.0 - head * smoothstep(-0.72, -0.62, p.x)));
        col = mix(col, horn, bill * smoothstep(-0.70, -0.86, p.x + 0.12 * p.y));
        // 上下喙之間的一道暗線。
        float gape = sdSegment(p, float2(-1.62, -0.24), float2(-0.72, -0.20)) - 0.025;
        col = mix(col, f.deep.rgb * 0.35, smoothstep(0.05, -0.01, gape) * smoothstep(3.0, 7.0, px) * 0.85);

        // 眼：杏仁形的亮虹膜、深色瞳孔、一點高光；上面壓著一道眉。
        float iris = length(e * float2(1.0, 1.18)) - 0.165;
        float brow = sdSegment(p, float2(-0.80, 0.20), float2(-0.08, 0.36)) - 0.055;
        float blur = max(0.02, 0.9 / px);
        float3 eye = mix(f.hot.rgb, f.gold.rgb, 0.45) * (1.0 + 0.5 * heat);
        eye = mix(eye, f.deep.rgb * 0.18, smoothstep(blur, -blur * 0.5, length(e - float2(-0.015, 0.0)) - 0.078) * smoothstep(5.0, 9.0, px));
        eye = mix(eye, float3(1.0), smoothstep(blur, 0.0, length(e - float2(-0.055, 0.055)) - 0.026) * smoothstep(8.0, 14.0, px));
        col = mix(col, eye, smoothstep(blur, -blur, iris) * smoothstep(-0.02, 0.03, 0.17 + 0.20 * e.x - e.y));
        col = mix(col, f.bright.rgb * 1.02, smoothstep(blur, -blur, brow) * 0.85);

        float3 lava = phoenixRamp(0.35 + 0.5 * heat, f);
        col = mix(col, lava, saturate(heat * 0.42) * (1.0 - 0.6 * bill)) + lava * max(0.0, heat - 0.6) * 0.45;
        float a = cover * 0.97 * f.head.w;
        return float4(col * a, a);
    }
    """
}
