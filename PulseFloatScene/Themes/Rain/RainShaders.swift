/// 雨窗的 MSL（自動接在 `GPUShaders.common` 後面）。街道與燈在 `RainSceneShaders`，玻璃上的水在 `RainGlassShaders`。
/// 除了最後輸出，全部是線性光。
enum RainShaders {
    static let source = GPUShader(shared + RainSceneShaders.text + RainWaterShaders.text + RainTouchShaders.text + RainGlassShaders.text)

    private static let shared = """
    // 與 Swift 的 RainUniforms 相同；座標以窗高為 1（x 0…寬高比，y 向下）。
    struct RainUniforms {
        float4 stage;    // 寬高比、對焦 0…1、霧的濃度 0…1、水幕經過的秒數（−1 表示沒有）
        float4 light;    // 總亮度、全部點亮、靜止時偏暖、霧爬回來的進度
        float4 warm;
        float4 night;
        float4 street;
        float4 cars;
        float4 walker;   // 撐傘的人：x（比例）、步伐 −1…1
        float4 levels[6];
    };
    constant float COLUMNS = \(RainStreet.columns);
    constant float GROUND = \(RainStreet.ground);
    constant float RISE = \(RainStreet.rise);
    // 街燈的 x（比例）、y、大小。
    constant float3 SPOTS[4] = { \(RainStreet.spots.map { "float3(\($0.x), \($0.y), \($0.z))" }.joined(separator: ", ")) };

    // 第 column 柱在高度 h（0…1）的窗光亮度：頂端柔和收掉，沒點亮的窗留一點餘光。
    inline float window_light(constant RainUniforms &u, float column, float h) {
        int i = clamp(int(column), 0, int(COLUMNS) - 1);
        float level = u.levels[i / 4][i % 4];
        level = max(level, u.light.y * (0.80 + 0.2 * hash11(column + 3.0)));
        float lit = smoothstep(-0.09, 0.05, level - h);
        return 0.022 + lit * (0.40 + 1.40 * smoothstep(0.24, 0.0, abs(level - h)));
    }

    // 濾光：線性 HDR → sRGB，亮處保留色相，只有最亮的芯變白。
    inline float3 develop(float3 c) {
        c = max(c, 0.0);
        float m = max(c.r, max(c.g, c.b));
        if (m < 1e-5) return float3(0);
        float t = 1 - exp(-m * 1.25);
        c *= t / m;
        return toSRGB(mix(c, float3(t), 0.55 * smoothstep(0.75, 1.0, t)));
    }

    struct QuadOut {
        float4 position [[position]];
        float2 local;               // 四邊形內的座標（各圖形自己定義單位）
        float4 a [[flat]];
        float4 b [[flat]];
    };
    inline float2 quad_corner(uint id) { return float2(float(id & 1), float(id >> 1)) * 2 - 1; }
    inline float4 stage_position(float2 p, float aspect) { return float4(p.x / aspect * 2 - 1, 1 - p.y * 2, 0, 1); }

    """
}
