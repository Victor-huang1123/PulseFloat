/// 合成波公路的 MSL（自動接在 `GPUShaders.common` 後面）。整個場景在線性光裡畫進 HDR 貼圖，
/// 最後的 `outrun_composite_fragment` 疊上光暈、壓縮成 sRGB，並讓 alpha 跟著光走。
enum OutrunShaders {
    static let source = GPUShader(common + OutrunLoopShaders.path + OutrunWorldShaders.text + OutrunRidgeShaders.text + OutrunRoadsideShaders.text
        + OutrunCarShaders.text + OutrunLoopShaders.text + composite)

    private static let common = """
    // 與 Swift 的 OutrunScene 逐位元相同；長度是公尺（x 右、y 上、z 前），U 是設計框的高度。
    struct OutrunScene {
        float4 camera;   // 位置、w 焦距（U）
        float4 right, up, forward;
        float4 screen;   // 主點 px（x、y）、U 的像素數、1 / U
        float4 frame;    // 寬／U、設計框上緣 px、細節 0…2、高 px
        float4 sun;      // 天空座標的中心、半徑、橫縫的相位
        float4 road;     // 里程 0…24、速度、濕亮程度、格線亮到多遠
        float4 car;      // x、偏航、俯仰、側傾
        float4 body;     // 懸吊、燈條、排氣管的熱、大鼓的燈
        float4 mood;     // 張力、動態強度、音樂的有無、響度
        float4 drop;     // 經過秒數、有沒有爆點、路捲起來的程度、光帶
        float lights[12];
        float4 color[10]; // 天頂、中段、地平線、夕陽上緣、夕陽下緣、格線、稜線、尾燈、漆面、門架
    };
    constant float outrunRoadX = 0.55;
    constant float outrunHalf = 3.3;
    constant float outrunCarZ = 6.85;
    // 天空座標：方向投影到前方的平面，乘上平常的焦距，所以平常 1 就是一個 U。
    constant float outrunLens = 1.3;

    inline float4 outrun_clip(float3 v, constant OutrunScene &S, float2 size) {
        float f = S.camera.w * S.screen.z;
        float2 at = float2((2 * S.screen.x / size.x - 1) * v.z + 2 * f * v.x / size.x, (1 - 2 * S.screen.y / size.y) * v.z + 2 * f * v.y / size.y);
        return float4(at, (v.z - 0.3) * (400.0 / 399.7), v.z);
    }
    inline float2 outrun_size(constant OutrunScene &S) { return float2(S.frame.x * S.screen.z, S.frame.w); }
    inline float3 outrun_view(float3 p, constant OutrunScene &S) {
        float3 d = p - S.camera.xyz;
        return float3(dot(d, S.right.xyz), dot(d, S.up.xyz), dot(d, S.forward.xyz));
    }
    inline float4 outrun_project(float3 p, constant OutrunScene &S) { return outrun_clip(outrun_view(p, S), S, outrun_size(S)); }
    // 場景像立體模型一樣浮在桌面上：往四周柔和地消失。
    inline float outrun_mask(float2 px, constant OutrunScene &S) {
        float x = px.x * S.screen.w, y = (px.y - S.frame.y) * S.screen.w;
        float side = min(x, S.frame.x - x);
        float top = smoothstep(0.0, 0.34, y - 0.10 * smoothstep(0.7, 0.0, side));
        float bottom = smoothstep(0.0, 0.13, 1 - y - 0.09 * smoothstep(0.8, 0.0, side));
        return smoothstep(0.0, 0.46, side) * top * bottom;
    }
    // 太陽、迴圈這些完整的物件只在視窗的最邊緣淡出。
    inline float outrun_rim(float2 px, constant OutrunScene &S) {
        float y = (px.y - S.frame.y) * S.screen.w, x = px.x * S.screen.w;
        return smoothstep(0.0, 0.09, min(min(x, S.frame.x - x), min(y, 1 - y)));
    }
    // 寬 w 的線，d 是到中線的距離，pixel 是一個像素涵蓋的長度；細到不足一個像素時變淡而不是閃爍。
    inline float outrun_line(float d, float w, float pixel) {
        float half_ = max(w, pixel * 0.6);
        return smoothstep(half_ + pixel * 0.7, half_ - pixel * 0.7, d) * min(1.0, w / half_);
    }
    inline float outrun_near(float x, float period) { return abs(fract(x / period + 0.5) - 0.5) * period; }
    inline float sq(float x) { return x * x; }
    """

    private static let composite = """
    fragment float4 outrun_composite_fragment(FullscreenOut in [[stage_in]], constant OutrunScene &S [[buffer(0)]], constant float4 &P [[buffer(1)]],
                                              texture2d<float> scene [[texture(0)]], texture2d<float> bloom [[texture(1)]]) {
        float4 c = scene.sample(linearClamp, in.uv);
        float3 glow = bloom.sample(linearZero, in.uv).rgb * P.x;
        float2 at = in.position.xy / P.y;
        glow *= edge_mask(at, at / max(in.uv, 1e-5), 26.0);
        float3 light = c.rgb + glow;
        // 光比本體多出來的部分自己帶 alpha：淺色桌布上是有顏色的光，不是白霧。
        float reach = 1 - exp(-1.9 * max(glow.r, max(glow.g, glow.b)));
        float a = 1 - (1 - c.a) * (1 - reach);
        float3 tone = light / max(a, 1e-4);
        float m = max(tone.r, max(tone.g, tone.b)), t = 1 - exp(-1.25 * m);
        tone *= t / max(m, 1e-5);
        tone = mix(tone, float3(t), 0.55 * smoothstep(1.6, 7.0, m));
        return dither(float4(toSRGB(tone) * a, a), in.position.xy);
    }
    """
}
