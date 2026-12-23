/// 水舞的 MSL（自動接在 `GPUShaders.common` 後面）。
///
/// 所有的水用同一條彈道公式：τ 秒前離開噴嘴的水在 v₀τ − gτ²/2。花紋的座標是「離開噴嘴的時刻 × 橫向位置」，
/// 花紋因此跟著同一滴水走：出水口被拉成長長的水絲，到頂端自然擠成白色的水冠。
enum FountainShaders {
    static let source = GPUShader(shared + FountainWaterShaders.source + FountainCurtainShaders.source + FountainSceneShaders.source)

    private static let shared = """
    struct FountainView {
        float4 frame;   // 寬、高、上方留白、每設計點像素數
        float4 basin;   // 半寬、半高、中心 y、石緣厚度
        float4 time;    // 場景時鐘、最新一筆水速的延遲、每筆間隔、最新一筆的位置
        float4 mood;    // 畫質、特效強度、水氣、張力
        float4 flow;    // 重力、滿格水速、搖擺、池面翻騰
        float4 drop;    // 爆點經過秒數、場景秒數、強度、種子
        float4 drift;   // 霧的漂移 xy、大鼓包絡、高頻包絡
        float4 tone[3];
        float4 cannon[6];
        float4 arc[5];
    };
    struct FountainJet { float4 place; float4 lamp; };

    constant int fountainJets = 48;
    constant int fountainDepth = 96;
    constant float fountainWrap = 57.6;

    // 前排、後排噴嘴在水面上的 y：前排中央離鏡頭最近，後排貼著池子的後緣。
    inline float fountainFront(constant FountainView &v, float x) { float q = x / v.basin.x; return v.basin.z + 2.6 - 4.6 * q * q; }
    inline float fountainBack(constant FountainView &v, float x) { float q = x / v.basin.x; return v.basin.z - 6.2 + 2.6 * q * q; }

    inline float4 fountainClip(constant FountainView &v, float2 p) {
        return float4(p.x / v.frame.x * 2, 1 - (p.y + v.frame.z) / v.frame.y * 2, 0, 1);
    }

    // x 方向每 period 格重複一次的雜訊（場景時鐘繞回來時沒有接縫）。
    inline float fountainNoise(float2 p, float period, float seed) {
        float2 i = floor(p), f = p - i;
        f = f * f * (3 - 2 * f);
        float a = fmod(i.x + period, period), b = fmod(i.x + 1 + period, period), row = i.y + seed;
        return mix(mix(hash21(float2(a, row)), hash21(float2(b, row)), f.x),
                   mix(hash21(float2(a, row + 1)), hash21(float2(b, row + 1)), f.x), f.y);
    }

    inline float3 fountainTone(constant FountainView &v, float t) { return palette3(v.tone, t); }

    // 光從水下往上透：根部最亮，往上變暗；頂端的水冠再亮起來由呼叫端加。
    inline float fountainScatter(float height) { return 0.42 + 1.25 * exp(-max(height, 0.0) / 26); }
    """
}
