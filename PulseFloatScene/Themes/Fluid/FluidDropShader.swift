/// 張力的雙漩渦與爆點的渦偶極：給速度與染料兩個 kernel 用的力和墨（見 `FluidDrop`）。
enum FluidDropShader {
    static let source = """

    // MARK: - 張力與爆點
    constant float STAGE_Y = 0.44;
    inline float2 stageCenter(constant FluidUniforms &u) { return float2(u.space.x * 0.5, STAGE_Y); }

    // Lamb–Oseen 渦：中心剛體旋轉、外圍 1/r，本身無散度。
    inline float2 whirl(float2 q, float core) {
        float d = max(dot(q, q), 1e-7);
        return float2(-q.y, q.x) * (1.0 - exp(-d / (core * core))) / d * core;
    }

    // 兩個互繞漩渦的目標速度，xy 是速度、z 是影響範圍。
    inline float3 orbitFlow(float2 p, constant FluidUniforms &u) {
        float2 q = p - stageCenter(u), at = u.orbit.xy;
        float2 v = (whirl(q - at, u.orbit.z) + whirl(q + at, u.orbit.z)) * u.orbit.w * 1.5;
        return float3(v, exp(-dot(q, q) / 0.17));
    }

    // 往左右飛的渦偶極：side = ±1。在移動的頭部附近直接把速度拉向解析解，形狀才會每次都乾淨。
    struct JetHead { float2 q; float2 axis; float2 across; float size; };
    inline JetHead jetHead(float2 p, int pair, float side, constant FluidUniforms &u) {
        float4 jet = u.jet[pair];
        JetHead h;
        h.axis = float2(side * cos(jet.y), side * sin(jet.y));
        h.across = float2(-h.axis.y, h.axis.x);
        h.size = jet.z * (1.0 + side * 0.10 * (u.stage.z - 0.5) * 2.0);
        h.q = p - stageCenter(u) - h.axis * (jet.x + 0.03);
        return h;
    }
    inline float3 jetFlow(float2 p, int pair, float side, constant FluidUniforms &u) {
        JetHead h = jetHead(p, pair, side, u);
        float b = h.size * 0.86;
        float2 v = whirl(h.q + h.across * b, h.size * 0.80) - whirl(h.q - h.across * b, h.size * 0.80);
        // 中線的速度比頭部前進得快：墨從後面追上來、撞到前緣再往兩側捲回去。
        float speed = min(u.jetInk[pair].x * 2.1 + 0.55, 4.2);
        return float3(-v * speed * 0.72, exp(-dot(h.q, h.q) / (h.size * h.size * 4.6)));
    }

    inline float2 stageForce(float2 p, float2 v, float dt, constant FluidUniforms &u) {
        if (u.stage.x > 0) {
            float3 flow = orbitFlow(p, u);
            v = mix(v, flow.xy, (1.0 - exp(-dt * 9.0 * u.stage.x)) * flow.z);
        }
        for (int k = 0; k < 4; k++) {
            float drive = u.jet[k >> 1].w;
            if (drive <= 0) continue;
            float3 flow = jetFlow(p, k >> 1, (k & 1) == 0 ? -1.0 : 1.0, u);
            v = mix(v, flow.xy, (1.0 - exp(-dt * drive)) * flow.z);
        }
        return v;
    }

    // 這一步加進去的墨。
    inline float4 stageInk(float2 p, float2 v, float dt, constant FluidUniforms &u) {
        float4 c = 0;
        if (u.stage.x > 0) {
            float2 q = p - stageCenter(u);
            for (int k = 0; k < 2; k++) {
                float2 r = q - (k == 0 ? u.orbit.xy : -u.orbit.xy);
                float d = length(r) / u.orbit.z, angle = atan2(r.y, r.x);
                // 從漩渦外緣的兩個口子餵進去，才會捲成螺旋的絲，而不是實心的圓。
                float mouth = exp(-pow((d - 1.25) / 0.40, 2.0)) * pow(0.5 + 0.5 * cos(angle * 2.0 + float(k) * 1.6), 5.0);
                float ink = (mouth * 3.2 + 0.5 * exp(-d * d * 3.0)) * u.vortexInk.x * dt;
                c += float4(ink, ink * (k == 0 ? u.vortexInk.z : u.vortexInk.w), (mouth * 0.8 + 1.2 * exp(-d * d * 4.0)) * u.vortexInk.y * dt * 2.0, 0);
            }
        }
        for (int k = 0; k < 4; k++) {
            float4 feed = u.jetInk[k >> 1];
            if (feed.y <= 0) continue;
            float side = (k & 1) == 0 ? -1.0 : 1.0, seed = u.stage.z * 57.0 + float(k) * 9.0;
            JetHead h = jetHead(p, k >> 1, side, u);
            float width = h.size * 0.46;
            if (dot(h.q, h.q) > h.size * h.size * 12.0) continue;
            float3 sum = 0;
            for (int i = 0; i < 4; i++) {
                float2 r = h.q - v * dt * (float(i) + 0.5) * 0.25;
                float a = (dot(r, h.axis) + h.size * 1.25) / (h.size * 0.70), b = dot(r, h.across) / width;
                float body = exp(-a * a - b * b);
                float n = vnoise(float2(b * 2.6 + seed, 3.0)) * 0.5 + vnoise(float2(b * 7.0 + seed, 8.0)) * 0.5;
                float ink = body * (0.12 + 2.4 * smoothstep(0.30, 0.72, n));
                // 上下兩半的顏色錯開，捲進渦裡之後就是一圈圈交替的色帶。
                float tone = saturate(0.5 + side * 0.24 + 0.26 * b * side + 0.8 * (n - 0.5));
                sum += float3(ink, ink * tone, body * (0.3 + 0.7 * n));
            }
            c += float4(sum.xy * feed.y, sum.z * feed.z, 0) * 0.25 * dt;
        }
        return c;
    }

    // 張力把墨吸向最近的漩渦（解算器裡的水不可壓縮，吸力只作用在染料上），外圍慢慢清空。
    inline float2 stageDrift(float2 p, constant FluidUniforms &u) {
        float2 q = p - stageCenter(u), at = dot(q, u.orbit.xy) > 0 ? u.orbit.xy : -u.orbit.xy, r = at - q;
        float d = length(r);
        return r / max(d, 1e-3) * u.stage.x * 0.16 * smoothstep(0.03, 0.12, d) * exp(-d * 1.3);
    }

    """
}
