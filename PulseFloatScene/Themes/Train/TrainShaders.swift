/// 銀河列車的 MSL（自動接在 `GPUShaders.common` 後面）：場景在線性光裡畫進 HDR 貼圖，最後疊上光暈並轉成 sRGB。
enum TrainShaders {
    static let source = GPUShader(common + TrainSkyShaders.text + TrainBodyShaders.text + TrainWaterShaders.text + TrainSteamShaders.text
        + TrainRailShaders.text + composite)

    private static let common = """
    // 與 Swift 的 TrainScene 逐位元相同；長度是公尺（x 沿軌道往右、y 往上、z 朝觀看者）。
    struct TrainScene {
        float4 eye;      // 位置、w 焦距 px
        float4 right;    // w 主點 x（px）
        float4 up;       // w 主點 y（px）
        float4 back;     // 由場景指向鏡頭、w 每 pt 像素數
        float4 size;     // 寬、高（px）、細節 0…2、是不是縮圖
        float4 water;    // 水面 y、里程、波紋相位 A、B（0…1）
        float4 sky;      // 銀河亮起的程度、天空明暗、漂移相位（0…1）、星光相位（弧度）
        float4 light;    // 車窗暖光的平均、頭燈、爐火、跳動力度
        float4 lamp;     // 頭燈位置、w 光柱長度
        float4 beam;     // 頭燈方向、w 靜止的程度
        float4 ring;     // 星環中心、w 相對於穿過那一刻的秒數
        float4 axis;     // 星環的軸、w 半徑
        float4 rail;     // 光軌鋪到的弧長、車尾弧長、亮度、光帶亮度
        float4 arcs;     // 車頭弧長、曲線總長、取樣間隔、取樣起點之前的長度
        float4 drop;     // 經過秒數、有沒有爆點、號誌燈、鏡頭縮放
        float4 tint[8];  // 天頂、中段、地平線、星雲 A、星雲 B、行星、光軌、車身（線性）
        float4 levels[13]; // 每扇車窗的燈光
        float4 presence[2]; // 每節車廂在橋上的程度；第 5 個是列車離停車位置的公尺數、第 6 個是快門裡移動的公尺數
    };
    constant float trainYaw = 0.5585;
    constant float trainLens = 470.0;
    constant float trainLap = 4368.0;
    constant float trainCarFront = 1.5;   // 第一節車廂前端的 x

    inline float sq(float x) { return x * x; }
    inline float4 train_project(float3 p, constant TrainScene &S) {
        float3 d = p - S.eye.xyz, v = float3(dot(d, S.right.xyz), dot(d, S.up.xyz), -dot(d, S.back.xyz));
        float f = 2 * S.eye.w;
        return float4(f * v.x / S.size.x + (2 * S.right.w / S.size.x - 1) * v.z, f * v.y / S.size.y + (1 - 2 * S.up.w / S.size.y) * v.z,
                      (v.z - 0.6) * (500.0 / 499.4), v.z);
    }
    // 像素 → 視線方向（未正規化）。
    inline float3 train_ray(float2 px, constant TrainScene &S) {
        return -S.back.xyz + S.right.xyz * ((px.x - S.right.w) / S.eye.w) - S.up.xyz * ((px.y - S.up.w) / S.eye.w);
    }
    inline float train_level(int i, constant TrainScene &S) { i = clamp(i, 0, 49); return S.levels[i >> 2][i & 3]; }
    inline float train_slip(constant TrainScene &S) { return S.presence[1].y; }
    // 橋上 x 處照下來的窗光；機車與煤水車那一段只有爐火。
    inline float train_pool(float x, constant TrainScene &S) {
        x -= train_slip(S);
        float w = (x - (trainCarFront - 42.5)) / 0.85 - 0.5;
        if (w < -2 || w > 51) return 0;
        int i = int(floor(w));
        float level = mix(train_level(i, S), train_level(i + 1, S), w - floor(w));
        int car = clamp(i / 10, 0, 4);
        return level * S.presence[car >> 2][car & 3] * smoothstep(-2.0, 0.0, w) * smoothstep(51.0, 49.0, w);
    }
    constant float3 trainWarm = float3(1.0, 0.50, 0.15);
    """

    private static let composite = """
    fragment float4 train_composite_fragment(FullscreenOut in [[stage_in]], constant TrainScene &S [[buffer(0)]], constant float4 &P [[buffer(1)]],
                                             texture2d<float> scene [[texture(0)]], texture2d<float> bloom [[texture(1)]]) {
        float3 c = scene.sample(linearClamp, in.uv).rgb + max(bloom.sample(linearClamp, in.uv).rgb, 0.0) * P.x;
        float m = max(c.r, max(c.g, c.b)), t = 1 - exp(-1.35 * m);
        c *= t / max(m, 1e-5);
        c = mix(c, float3(t), 0.55 * smoothstep(1.8, 8.0, m));
        // 夜景像一幅沒有框的畫：四周以略為起伏的邊緣淡出，視窗的矩形看不出來。
        float2 pt = in.uv * P.zw, d = min(pt, P.zw - pt);
        float k = P.w / 155.0, wave = (vnoise(pt * 0.035 / k) - 0.5) * 9 * k;
        float side = smoothstep(1.0, 26.0 * k, d.x + wave), cap = smoothstep(0.5, 13.0 * k, d.y + wave * 0.5);
        float corner = smoothstep(3.0, 26.0 * k, length(float2(min(d.x, 34.0 * k), min(d.y, 24.0 * k))) - 5.0 * k);
        float a = side * cap * corner;
        a *= edge_mask(pt, P.zw, 5.0);
        return dither(float4(toSRGB(c) * a, a), in.position.xy);
    }
    """
}
