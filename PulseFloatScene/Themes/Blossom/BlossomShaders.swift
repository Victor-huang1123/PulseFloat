/// 夜櫻的 MSL（自動接在 `GPUShaders.common` 後面）。一張「樹」的貼圖裝下所有實物，水面再從同一張貼圖取倒影。
enum BlossomShaders {
    static let source = GPUShader(types + BlossomAtlasShaders.source + BlossomFlightShaders.source + BlossomTreeShaders.source + BlossomWaterShaders.source)

    private static let types = """
    // 與 Swift 的 `BlossomTheme.Uniforms` 逐位元相同。
    struct BlossomFrame {
        float4 view;    // 寬 px、高 px、每單位像素數、x 的伸縮
        float4 place;   // 上緣 px、每 pt 像素數、花的放大倍數、每幾朵畫一朵
        float4 state;   // 地燈、屏息、presence、細節 0…2
        float4 water;   // 兩個波的角度、水的粗糙度、0
        float4 body[3]; // 花瓣主色（左→右）
        float4 pale, shadow, heart, gold, lamp, night, bark, moss;
        float4 flash[8]; // 被小鼓照亮的花簇：x、y、強度、半徑
        float4 rings[12]; // 漣漪：x、y、經過秒數、強度
    };
    struct Blossom { float4 seat, look, more, form, tone; };

    constant float waterline = 0.80;
    constant float2 trunkHeart = float2(1.56, 0.56);
    constant int strandStride = 18;

    inline float2 toPixel(constant BlossomFrame &f, float2 p) {
        return float2((p.x - 1.3) * f.view.z * f.view.w + f.view.x * 0.5, p.y * f.view.z + f.place.x);
    }
    inline float2 toUnit(constant BlossomFrame &f, float2 px) {
        return float2((px.x - f.view.x * 0.5) / (f.view.z * f.view.w) + 1.3, (px.y - f.place.x) / f.view.z);
    }
    inline float4 toClip(constant BlossomFrame &f, float2 px) {
        return float4(px / f.view.xy * float2(2, -2) + float2(-1, 1), 0, 1);
    }
    inline float3 bodyTone(constant BlossomFrame &f, float t) {
        t = saturate(t) * 2;
        return t < 1 ? mix(f.body[0].rgb, f.body[1].rgb, t) : mix(f.body[1].rgb, f.body[2].rgb, t - 1);
    }
    // 花瓣的受光：暗處是夜色的影子，中段最濃，打透時變淡而不死白。
    inline float3 petalRamp(constant BlossomFrame &f, float3 body, float light) {
        float3 deep = mix(f.shadow.rgb, body, 0.50);
        float3 c = mix(f.shadow.rgb * 0.75, deep, smoothstep(0.0, 0.34, light));
        c = mix(c, body, smoothstep(0.28, 0.66, light));
        return mix(c, mix(body, f.pale.rgb, 0.86), smoothstep(0.52, 1.0, light));
    }
    // 靠近視窗邊緣的花瓣先淡掉，不會被切成一條直線；margin 是版面單位。
    inline float nearEdge(constant BlossomFrame &f, float2 px, float margin) {
        float2 inside = min(px, f.view.xy - px) / (f.view.z * margin);
        return smoothstep(0.0, 1.0, inside.x) * smoothstep(0.0, 0.55, inside.y);
    }
    // 爆點的震波：半徑（到樹幹的距離，縱向壓扁）。命中的那一幀就已經離開樹幹，0.2 秒內到兩端。
    inline float shockFront(float age) { return 0.17 + 6.6 * age; }
    inline float shockAway(float2 p) { return distance(p * float2(1, 0.55), trunkHeart * float2(1, 0.55)); }
    // 地燈照到 p 的量：三盞燈由下往上打。
    inline float lampAt(float2 p) {
        float2 a = p - float2(1.34, 0.86), b = p - float2(0.55, 0.92), c = p - float2(2.18, 0.90);
        return 1.0 / (1 + 5.5 * dot(a, a)) + 0.75 / (1 + 6.5 * dot(b, b)) + 0.75 / (1 + 6.5 * dot(c, c));
    }
    """
}
