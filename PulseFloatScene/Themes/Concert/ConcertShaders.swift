/// 演唱會的 MSL（自動接在 `GPUShaders.common` 後面）：場地投影與合成；其餘各層在同資料夾的其他檔案。
enum ConcertShaders {
    static let source = GPUShader(base + ConcertBakeShaders.source + ConcertLightShaders.source + ConcertScreenShaders.source
        + ConcertCrowdShaders.source + ConcertDropShaders.source)

    private static let base = """
    struct ConcertView {
        float4 frame;    // 寬 pt、上方留白 pt、每 pt 像素數、光貼圖每 pt 像素數
        float4 cam;      // 中心 x、地平線 y、焦距、鏡頭距離
        float4 mood;     // 畫質 0…2、動態強度、張力、演出 0…1
        float4 air;      // 兩層煙霧的漂移（貼圖座標）
        float4 wall;     // 亮度、換圖進度、目前有封面、之前有封面
        float4 drop;     // 爆點經過秒數、強度、種子、封面縮放
        float4 crowd;    // 手燈位置、速度、跳的幅度、舉高
        float4 cell;     // LED 一格的像素數、大鼓、掃描線位置、圖形旋轉
        float4 tone[4];  // 燈色：低、中、高、接近白
        float4 dark;     // 場館暗處的顏色、是否為中性配色
        float4 laser;
    };
    constant float EYE = 3.0;

    // 公尺 → pt；z 是到鏡頭的距離。
    inline float3 stage_project(constant ConcertView &v, float3 p) {
        float dz = max(v.cam.w - p.z, 2.0);
        return float3(v.cam.x + v.cam.z * p.x / dz, v.cam.y - v.cam.z * (p.y - EYE) / dz, dz);
    }
    inline float4 stage_clip(constant ConcertView &v, constant GPUAudio &audio, float2 pt) {
        float2 px = (pt + float2(0, v.frame.y)) * v.frame.z;
        return float4(px.x / audio.view.x * 2 - 1, 1 - px.y / audio.view.y * 2, 0, 1);
    }
    inline float2 stage_uv(constant ConcertView &v, constant GPUAudio &audio, float2 pt) {
        return (pt + float2(0, v.frame.y)) * v.frame.z / audio.view.xy;
    }
    // HDR 光 → 顯示：保留色相，極亮處才往白靠。
    inline float3 stage_tone(float3 h) {
        float m = max(h.r, max(h.g, h.b));
        if (m < 1e-4) return h;
        float t = 1 - exp(-m);
        return mix(h * (t / m), float3(t), 0.72 * smoothstep(1.1, 5.0, m));
    }
    inline float3 stage_emit(float3 c) { return -log(1 - min(c, 0.97)); }
    // 大鼓的跳躍 0…1；第一幀就離地。
    inline float stage_jump(constant GPUAudio &audio, float delay) {
        float h = 0;
        for (int i = 0; i < 6; i++) {
            float a = (audio.kicks[i].x - delay + 0.022) / 0.36;
            if (audio.kicks[i].y > 0 && a > 0 && a < 1) h = max(h, pow(audio.kicks[i].y, 1.4) * 4 * pow(a, 0.8) * (1 - pow(a, 0.8)));
        }
        return h;
    }
    // 視窗兩側與底部的淡出；中央的暗處才有足夠的厚度讓光束在淺色桌布上也看得清楚。
    inline float stage_body(constant ConcertView &v, float2 p, float wobble) {
        float2 q = float2((p.x - v.cam.x) / (v.frame.x * 0.5), (p.y - 76) / 88);
        float d = pow(pow(abs(q.x), 2.6) + pow(abs(q.y), 3.4), 1 / 2.8) + (wobble - 0.5) * 0.14;
        return 1 - smoothstep(0.62, 1.04, d);
    }

    // 光暈的來源：四分之一解析度，取 16 個點的平均，細的光束才不會閃爍。
    fragment float4 concert_halo_fragment(FullscreenOut in [[stage_in]], texture2d<float> light [[texture(0)]]) {
        float2 t = 0.25 * float2(dfdx(in.uv.x), dfdy(in.uv.y));
        float4 c = light.sample(linearZero, in.uv + t * float2(-1, -1)) + light.sample(linearZero, in.uv + t * float2(1, -1))
                 + light.sample(linearZero, in.uv + t * float2(-1, 1)) + light.sample(linearZero, in.uv + t * float2(1, 1));
        return min(c * 0.25, 12.0);
    }

    fragment float4 concert_stage_fragment(FullscreenOut in [[stage_in]], constant ConcertView &v [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]],
                                           texture2d<float> set [[texture(0)]], texture2d<float> light [[texture(1)]], texture2d<float> glow [[texture(2)]],
                                           texture2d<float> noise [[texture(3)]]) {
        float2 p = in.position.xy / v.frame.z - float2(0, v.frame.y);
        float2 q = float2(p.x - v.cam.x, p.y);
        float still = noise.sample(linearRepeat, p * 0.0052).r;
        float mist = v.mood.w < 1 ? mix(still, noise.sample(linearRepeat, p * 0.0052 + v.air.xy).r, v.mood.w) : noise.sample(linearRepeat, p * 0.0052 + v.air.xy).r;
        float edge = edge_mask(in.position.xy / v.frame.z, audio.view.xy / v.frame.z, 17);
        float3 near = light.sample(linearZero, in.uv).rgb;
        float3 soft = glow.sample(linearZero, in.uv).rgb;

        // 空氣：靠近舞台稍亮，讓光暈有東西可以附著。
        float body = stage_body(v, p, still) * 0.9;
        float lift = exp(-pow(q.x / 150, 2.0) - pow((q.y - 78) / 62, 2.0));
        float3 matter = v.dark.rgb * (0.5 + 1.5 * lift * (0.6 + 0.8 * mist) * (1 - 0.5 * v.mood.z));
        float alpha = body;

        // 布景：桁架、螢幕框、喇叭與舞台，被附近的光照亮。
        float4 s = set.sample(linearZero, in.uv);
        float3 shade = s.r * (v.dark.rgb * 3.2 + stage_tone(soft * 1.5) * 0.75);
        float3 hdr = near + soft * (0.42 + 0.22 * mist);
        if (s.g > 0.01) {
            // 舞台地板：螢幕與光束的倒影，越靠近前緣越模糊。
            float d = saturate((p.y - 101.5) / 9);
            float2 mirror = stage_uv(v, audio, float2(p.x, 101 - d * 34 - 1));
            float3 r = light.sample(linearZero, mirror).rgb * (1 - 0.75 * d) + glow.sample(linearZero, mirror).rgb * 0.7;
            shade += s.g * stage_tone(r * 0.55) * (0.5 + 0.3 * (1 - d));
        }
        matter = mix(matter, shade, s.a);
        alpha = max(alpha, s.a * smoothstep(0.02, 0.4, body));

        float3 lit = stage_tone(hdr) * edge;
        alpha *= edge;
        float shine = max(lit.r, max(lit.g, lit.b));
        float3 c = matter * alpha * (1 - shine) + lit;
        return dither(float4(min(c, 1.0), alpha + shine * (1 - alpha)), in.position.xy);
    }
    """
}
