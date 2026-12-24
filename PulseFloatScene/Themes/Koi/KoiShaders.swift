/// 錦鯉池的 MSL（自動接在 `GPUShaders.common` 後面）：共用的型別在這裡，其餘依層分檔。
enum KoiShaders {
    static let source = GPUShader(types + KoiPondShaders.source + KoiTouchShaders.source + KoiWaterShaders.source + KoiFishShaders.source + KoiDragonShaders.source)

    /// 池子的座標：高固定 155，寬依視窗比例；視窗 402×155 pt 時就是 pt。
    private static let types = """
    struct KoiFrame {
        float4 world;      // 寬、高、每單位像素數、水的活動量 live 0…1
        float4 light;      // 焦散增益、大鼓包絡、高頻包絡、能量（都已乘上活動量）
        float4 vortex;     // 漩渦中心 xy、強度、旋轉角
        float4 scroll;     // 兩層焦散的捲動量（貼圖座標）
        float4 look;       // 細節 0 低 1 中 2 高、縮圖 0／1、有沒有前景層、龍在場的程度
        float4 surge;      // 爆點的出水處 xy、經過秒數、強度
        float4 drops[12];  // 落水點 xy、經過秒數、強度；前六個大鼓、後六個小鼓
        float4 bands[8];   // 32 個頻段
        float4 deep, shallow, sky, glint, stone, moss, lotus, gold;
    };
    constexpr sampler tileRepeat(filter::linear, address::repeat);

    inline float koi_band(constant KoiFrame &f, float x) {
        float v = saturate(x) * 31.0;
        int i = int(v), j = min(i + 1, 31);
        return mix(f.bands[i / 4][i % 4], f.bands[j / 4][j % 4], v - float(i));
    }
    inline float4 koi_clip(float2 p, constant KoiFrame &f) { return float4(p.x / f.world.x * 2 - 1, 1 - p.y / f.world.y * 2, 0, 1); }

    // 兩張網紋取小值：亮線只留在交會處，像真的焦散。
    inline float koi_web(texture2d<float> tile, float2 p, float4 scroll) {
        float a = tile.sample(tileRepeat, p / 84.0 + scroll.xy).r;
        float2 q = float2(p.x * 0.82 - p.y * 0.57, p.x * 0.57 + p.y * 0.82);
        float b = tile.sample(tileRepeat, q / 63.0 + scroll.zw + 0.37).r;
        return min(a, b) * 1.5 + a * b * 0.7;
    }
    inline float koi_caustic(texture2d<float> tile, float2 p, constant KoiFrame &f) {
        float still = f.world.w < 1 ? koi_web(tile, p, float4(0)) : 0;
        float moving = f.world.w > 0 ? koi_web(tile, p, f.scroll) : 0;
        float net = mix(still, moving, f.world.w);
        // 高畫質多一層細網，粗的光紋裡才有層次。
        if (f.look.x > 1.5) {
            float2 q = float2(p.y, -p.x) * 2.3 + 31;
            float calm = f.world.w < 1 ? koi_web(tile, q, float4(0)) : 0, live = f.world.w > 0 ? koi_web(tile, q, f.scroll.zwxy) : 0;
            net += 0.30 * mix(calm, live, f.world.w) * (0.35 + net);
        }
        return net;
    }

    """
}
