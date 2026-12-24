/// 天燈的著色器：共用的結構，加上紙燈、山谷與燈海三段。
enum LanternShaders {
    static let source = GPUShader(shared + LanternPaperShaders.source + LanternBakeShaders.source + LanternValleyShaders.source
        + LanternFlightShaders.source + LanternTouchShader.source)

    /// 座標：x 以畫面中央為 0、y 由上緣 0 到下緣 1，單位都是畫面高。
    private static let shared = """
    struct LanternFrame {
        float4 view;     // 寬 px、高 px、寬高比、一個像素的大小（畫面高 = 1）
        float4 camera;   // 鏡頭看遠處時升起的量（近岸另計，見 sparkle.z）、山谷開口的 x、細節 0…2、光暈強度
        float4 fire;     // 整排燈的火光、熄燈的程度、活躍度、點火的閃光
        float4 drop;     // 爆點秒數（沒有時 -1）、月亮、燈海的脈動、燈海的盞數
        float4 clock;    // 四個 0…2π 的相位（各自轉整數圈，只能再乘整數）
        float4 sparkle;  // 高頻打擊的亮度、每一下換一組的亂數、岸邊的 y、水線的 y
        float4 night, sky, haze, ridge, window, flame, moon;
        float4 paper[6];
    };
    // 一盞燈。
    struct LanternLight {
        float4 place;    // 竹圈中心 x、y，燈高，傾斜（弧度）
        float4 look;     // 轉角、火力、字、紙色
        float4 air;      // 不透明度、失焦半徑、空氣透視 0…1、仰角（看得見竹圈裡面的程度）
    };
    inline float lantern_ease(float a, float b, float x) { return smoothstep(a, b, x); }
    // 五次的緩動：起點與終點的速度、加速度都是 0，鏡頭落定時看不出接點。
    inline float lantern_glide(float a, float b, float x) {
        x = saturate((x - a) / (b - a));
        return x * x * x * (x * (x * 6.0 - 15.0) + 10.0);
    }
    // 燈聚成的月亮：中心 x、y 與半徑。掛在山谷上空，下面留給村子與河。
    constant float3 LANTERN_MOON = float3(0.0, 0.405, 0.305);
    inline float2 lantern_clip(float2 p, constant LanternFrame &f) {
        return float2(p.x / f.view.z * 2.0, 1.0 - 2.0 * p.y);
    }
    """
}
