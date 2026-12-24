/// 地形的著色器：共用的結構與座標，加上大地的高度、地面與稜線、天空與收尾三段。
enum TerrainShaders {
    static let source = GPUShader(shared + TerrainFieldShader.source + TerrainLandShaders.source + TerrainSkyShaders.source)

    /// 世界座標：x 是頻率（左低右高）、y 向上、深度 D 是離前緣多遠（世界的 −z）。鏡頭平常在 D = −3、離地 1，所以高度 1 剛好碰到地平線。
    ///
    /// 大地畫成一張高度貼圖，格子對齊鏡頭前面的扇形（近處密、遠處疏，寬度隨距離張開），網格與稜線都從同一張貼圖取高度；
    /// 雕塑模式的格子是整塊長方形。
    private static let shared = """
    struct Land {
        float4x4 clip;
        float4 eye;       // 鏡頭位置
        float4 right, up; // w 是畫面半寬、半高在距離 1 的大小
        float4 front;     // w 是每 pt 的像素數
        float4 fan;       // 離鏡頭最近、最遠的深度，半寬 = z × 距離 + w
        float4 place;     // 鏡頭的 x、D，雕塑模式 1，前緣的寬度
        float4 flow;      // 累計列數（含小數）、小數部分、每單位深度幾列、保留的列數
        float4 grid;      // 欄數、兩條稜線隔幾列、稜線條數、高度貼圖的高
        float4 shape;     // 高度、往遠處張開的比例、資料的深度、動態強度
        float4 mood;      // 壓平、音樂的分量、曲面 1、低音的呼吸
        float4 film;      // 山脈升起的波前、新山脈的分量、縱谷的相位、暗下來的程度
        float4 touch;     // 山丘的 x、D、高度、光
        float4 gates;     // 縱谷裡一道道迎面而來的光：相位、亮度
        float4 rings[3];  // 按下的漣漪：x、D、秒數、強度
        float4 sun;       // 月亮的方向（單位向量）、半徑（正切）
        float4 sky;       // 月亮的亮度、地平線的光、張力的光線、光芒
        float4 canvas;    // 寬 px、高 px、線寬（pt）、縮圖 1
        float4 detail;    // 高度貼圖的寬、噪聲層數、一條稜線的節數、雕塑台座的厚度
        // 顏色（`TerrainTones`）；skyLow.w 與 skyMiddle.w 是兩個慢慢轉的相位，只能再乘整數。
        float4 ground, summit, low, middle, high, hot, pulse, mist, skyLow, skyMiddle, skyHigh, moon;
    };
    inline float land_peak(float3 c) { return max(c.r, max(c.g, c.b)); }
    inline float3 land_tone(constant Land &L, float u) {
        float t = saturate(u) * 2.0;
        return t < 1.0 ? mix(L.low.rgb, L.middle.rgb, t) : mix(L.middle.rgb, L.high.rgb, t - 1.0);
    }
    inline float3 land_sky(constant Land &L, float t) {
        t = saturate(t) * 2.0;
        return t < 1.0 ? mix(L.skyLow.rgb, L.skyMiddle.rgb, t) : mix(L.skyMiddle.rgb, L.skyHigh.rgb, t - 1.0);
    }
    // 列的位置 v（0 近、1 遠）⇄ 離鏡頭的距離。
    inline float land_distance(constant Land &L, float v) {
        return L.place.z > 0.0 ? mix(L.fan.x, L.fan.y, v) : L.fan.x * pow(L.fan.y / L.fan.x, v);
    }
    inline float land_row(constant Land &L, float d) {
        return L.place.z > 0.0 ? (d - L.fan.x) / (L.fan.y - L.fan.x) : log(max(d, 1e-3) / L.fan.x) / log(L.fan.y / L.fan.x);
    }
    inline float land_half(constant Land &L, float d) { return L.fan.z * d + L.fan.w; }
    inline float land_width(constant Land &L, float D) { return L.place.w * (1.0 + L.shape.y * max(D, 0.0)); }
    inline float land_frequency(constant Land &L, float x, float D) { return x / land_width(L, D) + 0.5; }
    // 頻譜以外的地方是鏡射出去的山。
    inline float land_mirror(float u) { float m = fract(u * 0.5) * 2.0; return 1.0 - abs(1.0 - m); }
    inline float4 land_field(constant Land &L, texture2d<float> field, float s, float v) {
        float2 size = float2(field.get_width(), field.get_height());
        return field.sample(linearClamp, (saturate(float2(s, v)) * (size - 1.0) + 0.5) / size, level(0));
    }
    // 地面上的一點（x、離鏡頭的距離）在高度貼圖裡的位置。
    inline float2 land_spot(constant Land &L, float x, float d) { return float2((x - L.place.x) / (2.0 * land_half(L, d)) + 0.5, land_row(L, d)); }
    """
}
