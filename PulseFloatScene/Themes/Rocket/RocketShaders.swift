/// 火箭發射的著色器。共用的結構、座標與光；各層在 `RocketSkyShaders`、`RocketDeckShaders`、`RocketVapourShaders`、`RocketHullShaders`、`RocketFireShaders`、`RocketFinishShaders`。
///
/// 除了最後的合成，全部是線性的 HDR 光；世界座標 1 單位是視窗高的十分之一，y 0 是水線。
enum RocketShaders {
    static let source = GPUShader(shared + RocketSkyShaders.source + RocketDeckShaders.source + RocketVapourShaders.source + RocketHullShaders.source
        + RocketFireShaders.source + RocketFinishShaders.source)

    private static let shared = """
    // 與 Swift 的 RocketView 逐位元相同。
    struct RocketView {
        float4 frame;    // 視窗寬（單位）、水線離上緣（單位）、每單位像素、畫質 0…2
        float4 camera;   // 鏡頭對準的世界座標 xy、倍率、垂直速度（一格快門內移動的單位）
        float4 anchor;   // 對準點在畫面上的位置（單位，y 由水線往上）、火箭的世界 x、煙的貼圖每單位像素
        float4 mood;     // show、倒數、大鼓推力、動態強度
        float4 film;     // 爆點秒數（沒有時 −1）、軌道比例 0…1、日出 0…1、海浪
        float4 fire;     // 火焰線光源：世界 x、頂端 y、底端 y、亮度
        float4 blast;    // 升空煙：秒數、濃度；落地煙：秒數、濃度
        float4 steam;    // 蒸氣柱濃度、霧氣濃度、光柱的曝光、煙用到貼圖的幾成
        float4 flow;     // 回到 1 就接回 0 的相位：霧往下、霧橫向、海霧、水面
        float4 rings[3]; // 地面霧圈：秒數、強度
        float4 deck;     // 雲層濃度、鏡頭在雲裡的高度、火焰的尖端（世界 y）、推力
        float4 key;      // 主光方向、強度
        float4 keyTone;  // 主光顏色、泛光燈比例（軌道上為 0）
        float4 tone[3];  // 配色（線性）
        float4 night;    // 夜空底色（線性）、煙的環境光
        float4 grade;    // 飽和度、曝光、光暈、每 pt 像素
    };

    struct RocketPart { float4 x, y, z, look; };   // 3×4 矩陣的列；look：出現 0…1、噴口灼熱、結霜、—
    struct RocketVertex { float4 position, normal, coord; };

    constexpr sampler rocketSolid(filter::linear, address::repeat);

    // 視窗像素 → 畫面單位（原點在水線中央，y 向上）→ 世界。
    inline float2 rocket_screen(float2 px, constant RocketView &v) { return float2(px.x / v.frame.z - v.frame.x * 0.5, v.frame.y - px.y / v.frame.z); }
    inline float2 rocket_world(float2 s, constant RocketView &v) { return v.camera.xy + (s - v.anchor.xy) / v.camera.z; }
    inline float2 rocket_unworld(float2 p, constant RocketView &v) { return (p - v.camera.xy) * v.camera.z + v.anchor.xy; }
    inline float4 rocket_clip(float3 p, constant RocketView &v, float height) {
        float2 s = rocket_unworld(p.xy, v);
        return float4(s.x / (v.frame.x * 0.5), 1 - 2 * (v.frame.y - s.y) * v.frame.z / height, 0.5 - p.z * 0.02, 1);
    }

    // 火焰是一段直立的線光源；回傳某一點收到的光（還沒乘表面方向）。
    inline float3 rocket_fire_light(float3 p, constant RocketView &v, thread float3 &toward) {
        float3 q = float3(v.fire.x, clamp(p.y, v.fire.z, max(v.fire.y, v.fire.z)), 0);
        toward = q - p;
        float d2 = dot(toward, toward);
        toward /= sqrt(d2 + 1e-4);
        return mix(float3(1.0, 0.40, 0.11), float3(1.0, 0.66, 0.32), 1 / (1 + d2 * 0.6)) * (v.fire.w * 6.0 / (1 + d2 * 0.42));
    }

    """
}
