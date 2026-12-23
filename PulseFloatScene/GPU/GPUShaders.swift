/// 所有 Metal 主題共用的 MSL：全畫面頂點、音訊 uniform、噪聲、色彩與 SDF 工具。
/// `GPUContext` 會自動把它接在每份主題 shader 前面。
public enum GPUShaders {
    public static let common = """
    #include <metal_stdlib>
    using namespace metal;

    constant float PI = 3.14159265358979;
    constant float TAU = 6.28318530717959;
    constexpr sampler linearClamp(filter::linear, address::clamp_to_edge);
    constexpr sampler linearZero(filter::linear, address::clamp_to_zero);
    constexpr sampler linearRepeat(filter::linear, address::repeat);
    constexpr sampler mipClamp(filter::linear, mip_filter::linear, address::clamp_to_edge);

    // 與 Swift 的 GPUAudio 逐位元相同（全部是 float4）。
    struct GPUAudio {
        float4 clock;    // x 音訊時鐘（秒，靜音停止）、y dt、z activity 0…1、w 動態強度（0.5 / 1 / 1.6）
        float4 bands;    // bass、mid、treble、energy
        float4 tone;     // level、centroid（0 低沉…1 明亮）、balance（−1 左…+1 右）、立體聲寬度
        float4 beat;     // 大鼓包絡、起音包絡（任何樂器）、flux、高頻打擊包絡
        float4 view;     // 寬 px、高 px、每 pt 像素數、寬高比
        float4 color[3]; // 配色低／中／高（sRGB 編碼、直 alpha 1）
        float4 kicks[6]; // 最近的大鼓：x 經過秒數（最長 1.6）、y 強度（0 表示沒有）、w 亂數種子 0…1
        float4 snaps[6]; // 最近的小鼓、拍手、hi-hat（最長 0.8 秒）；欄位相同
        float4 drop;     // 最近的爆點：x 經過秒數（最長 2.4）、y 強度（0 表示沒有）、w 亂數種子；z 是爆點之前累積的張力 0…1
    };

    struct FullscreenOut {
        float4 position [[position]];
        float2 uv;                    // 左上 (0,0) → 右下 (1,1)
    };

    vertex FullscreenOut fullscreen_vertex(uint id [[vertex_id]]) {
        float2 p = float2(float((id << 1) & 2), float(id & 2));
        FullscreenOut out;
        out.position = float4(p * float2(2, -2) + float2(-1, 1), 0, 1);
        out.uv = p;
        return out;
    }

    // MARK: 亂數與噪聲（全部是輸入的純函數）
    inline float hash11(float p) { p = fract(p * 0.1031); p *= p + 33.33; p *= p + p; return fract(p); }
    inline float hash21(float2 p) { float3 q = fract(float3(p.xyx) * 0.1031); q += dot(q, q.yzx + 33.33); return fract((q.x + q.y) * q.z); }
    inline float2 hash22(float2 p) { float3 q = fract(float3(p.xyx) * float3(0.1031, 0.1030, 0.0973)); q += dot(q, q.yzx + 33.33); return fract((q.xx + q.yz) * q.zy); }
    inline float3 hash31(float p) { float3 q = fract(float3(p) * float3(0.1031, 0.1030, 0.0973)); q += dot(q, q.yzx + 33.33); return fract((q.xxy + q.yzz) * q.zyx); }
    inline float hash31f(float3 p) { p = fract(p * 0.1031); p += dot(p, p.zyx + 31.32); return fract((p.x + p.y) * p.z); }

    inline float vnoise(float2 p) {
        float2 i = floor(p), f = fract(p);
        f = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
        return mix(mix(hash21(i), hash21(i + float2(1, 0)), f.x), mix(hash21(i + float2(0, 1)), hash21(i + float2(1, 1)), f.x), f.y);
    }
    inline float vnoise3(float3 p) {
        float3 i = floor(p), f = fract(p);
        f = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
        float a = mix(mix(hash31f(i), hash31f(i + float3(1,0,0)), f.x), mix(hash31f(i + float3(0,1,0)), hash31f(i + float3(1,1,0)), f.x), f.y);
        float b = mix(mix(hash31f(i + float3(0,0,1)), hash31f(i + float3(1,0,1)), f.x), mix(hash31f(i + float3(0,1,1)), hash31f(i + float3(1,1,1)), f.x), f.y);
        return mix(a, b, f.z);
    }
    inline float fbm(float2 p, int octaves) {
        float sum = 0, amp = 0.5;
        for (int i = 0; i < octaves; i++) { sum += amp * vnoise(p); p = float2x2(1.6, 1.2, -1.2, 1.6) * p + 17.3; amp *= 0.5; }
        return sum;
    }
    // 無散度的 2D 流場：vnoise3 的旋度，z 當作時間。
    inline float2 curl(float2 p, float z) {
        const float e = 0.05;
        float a = vnoise3(float3(p.x, p.y + e, z)) - vnoise3(float3(p.x, p.y - e, z));
        float b = vnoise3(float3(p.x + e, p.y, z)) - vnoise3(float3(p.x - e, p.y, z));
        return float2(a, -b) / (2 * e);
    }

    // MARK: 色彩
    inline float luma(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }
    inline float3 toLinear(float3 c) { return select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045); }
    inline float3 toSRGB(float3 c) { c = max(c, 0.0); return select(1.055 * pow(c, 1.0 / 2.4) - 0.055, c * 12.92, c <= 0.0031308); }
    inline float3 palette3(constant float4 *c, float t) {
        t = saturate(t) * 2;
        return t < 1 ? mix(c[0].rgb, c[1].rgb, t) : mix(c[1].rgb, c[2].rgb, t - 1);
    }
    // 高光柔和壓縮：0.8 以下不變，以上漸近 1，保留色相。
    inline float3 softClip(float3 c) {
        float m = max(c.r, max(c.g, c.b));
        if (m <= 0.8) return c;
        float t = 0.8 + 0.2 * (1 - exp(-(m - 0.8) / 0.2));
        return mix(c * (t / m), float3(t), saturate((m - 1.0) * 0.25));
    }
    // 固定（不隨時間變）的抖色，避免 8-bit 色帶；完全透明處不加。
    inline float4 dither(float4 c, float2 pixel) {
        float n = (hash21(pixel) + hash21(pixel + 71.7) - 1.0) / 255.0;
        return c + float4(float3(n), 0) * step(0.004, max(c.a, max(c.r, max(c.g, c.b))));
    }

    // MARK: SDF（負值在內部）
    inline float sdBox(float2 p, float2 b, float r) { float2 q = abs(p) - b + r; return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r; }
    inline float sdSegment(float2 p, float2 a, float2 b) { float2 pa = p - a, ba = b - a; float h = saturate(dot(pa, ba) / max(dot(ba, ba), 1e-6)); return length(pa - ba * h); }
    // 視窗邊緣（14 pt 圓角）內側的柔和淡出，光暈才不會被切成矩形。p、size、inset 都是 pt；0（邊緣）…1（內部）。
    inline float edge_mask(float2 p, float2 size, float inset) {
        float soft = max(0.5, min(inset, size.y * 0.13));
        float inside = -sdBox(p - size * 0.5, size * 0.5, min(14.0, min(size.x, size.y) * 0.5));
        return smoothstep(0.0, soft, inside);
    }
    inline float smin(float a, float b, float k) { float h = max(k - abs(a - b), 0.0) / k; return min(a, b) - h * h * h * k / 6.0; }
    """
}
