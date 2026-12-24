/// 星鯨的著色器：型別與共用函式、烘焙；其餘分在 `WhaleBodyShaders`、`WhaleCloudShaders`、`WhaleSkyShaders`。
enum WhaleShaders {
    static let source = GPUShader(shared + WhaleBakeShaders.source + WhaleBodyShaders.source + WhaleCloudShaders.source
        + WhaleSkyShaders.source + WhaleStarShaders.source)

    private static let shared = """
    constexpr sampler mipRepeat(filter::linear, mip_filter::linear, address::repeat);
    constant int kBands = 48;
    constant int kNodes = 49;
    constant float kMother = 3.6;

    struct WhaleNode { float4 position, forward, up; };
    struct WhaleFin { float4 root, chord, normal, span; };      // root.w 往上彎的程度
    struct WhaleRing { float4 shape, look; };                   // shape: x、z、半徑、高度；look: 寬度、亮度、顏色 0…1、拉長
    struct WhaleSpray { float4 info, a, b, c; };                // info: x 經過秒數、y 強度、z 種子

    // 與 Swift 的 WhaleFrame 逐位元相同。
    struct WhaleFrame {
        float4 view;       // 寬 px、高 px、每單位長度的像素數、每 pt 像素數
        float4 eye;        // 鏡頭位置 xyz（畫面平面在 z = 0）、w 細節 0…2
        float4 camera;     // xy 平移、z 放大倍率、w 活動程度 0…1
        float4 low, mid, high;   // 配色；low.w 中性配色 1、mid.w 效果強度
        float4 deep;       // 夜空與皮膚最暗的顏色、w 天空的不透明度
        float4 mist;       // 雲的暗部、w 天空亮度（張力時變暗）
        float4 moon;       // 月光、w 月亮的亮度
        float4 drop;       // x 經過秒數（沒有時 10）、y 強度、z 張力、w 種子
        float4 stage;      // x 銀河攤開 0…1、y 全身亮起、z 雲底下的光、w 雲底下的光往上頂的高度
        float4 drift;      // x 雲的飄移（圈）、y 星雲的流動（圈）、z 星星閃爍的角度、w 高頻打擊包絡
        float4 light;      // x 母鯨的光、y 光熄到哪裡（0 全亮…1 全暗）、z 大鼓包絡、w 雲底下的光在哪裡（x）
        WhaleFin fins[6];  // 母鯨近、遠胸鰭、尾鰭；幼鯨三片
        WhaleRing rings[9];
        float4 lamps[6];   // 沿著身體的光源：xyz 位置、w 亮度
        float4 levels[12]; // 頻譜 48 段，低到高
    };

    inline float3 tone(constant WhaleFrame &f, float t) {
        t = saturate(t) * 2;
        return t < 1 ? mix(f.low.rgb, f.mid.rgb, t) : mix(f.mid.rgb, f.high.rgb, t - 1);
    }
    inline float3 moonDirection() { return float3(0.5715, 0.6430, -0.5096); }

    // 世界座標 → 畫面平面（單位長度，y 向上）；z 是離鏡頭的倍率，1 在畫面平面上。
    inline float3 toPlane(constant WhaleFrame &f, float3 p) {
        float w = max(0.05, (f.eye.z - p.z) / f.eye.z);
        return float3(f.eye.xy + (p.xy - f.eye.xy) / w, w);
    }
    inline float4 toClip(constant WhaleFrame &f, float2 plane, float depth) {
        float2 px = (plane - f.camera.xy) * f.camera.z * f.view.z;
        return float4(px * 2 / f.view.xy, depth, 1);
    }
    inline float2 fromUV(constant WhaleFrame &f, float2 uv) {
        return (uv - 0.5) * float2(1, -1) * f.view.xy / (f.view.z * f.camera.z) + f.camera.xy;
    }

    // 頻譜在 0…1 位置的高度；平滑內插，不會看到一階一階。
    inline float levelAt(constant WhaleFrame &f, float t) {
        float x = saturate(t) * float(kBands - 1);
        int i = min(int(x), kBands - 2);
        float u = x - float(i);
        u = u * u * (3 - 2 * u);
        return mix(f.levels[i / 4][i % 4], f.levels[(i + 1) / 4][(i + 1) % 4], u);
    }
    // 身體的位置（0 吻端…1 尾）對應的頻率 0 低…1 高。
    inline float pitchAt(float s) { return saturate((0.90 - s) / 0.84); }

    // 大鼓的光由尾巴往頭跑：這一刻 s 處抬高多少。
    inline float surge(constant GPUAudio &audio, float s) {
        float sum = 0;
        for (int i = 0; i < 6; i++) {
            float age = audio.kicks[i].x, power = audio.kicks[i].y;
            if (power <= 0 || age > 0.9) continue;
            float d = (1 - s) - age * 2.3 - 0.12;
            sum += power * power * exp(-d * d * 30) * exp(-age * 2.6);
        }
        return sum;
    }
    """
}
