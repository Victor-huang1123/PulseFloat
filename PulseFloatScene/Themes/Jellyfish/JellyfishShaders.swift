/// 深海水母的 MSL（自動接在 `GPUShaders.common` 後面）：共用的座標與疊色，加上身體、海水、鯨魚三部分。
enum JellyfishShaders {
    static let source = GPUShader(frame + JellyfishBodyShader.source + JellyfishWaterShader.source + JellyfishWhaleShader.source + resolve)

    private static let frame = """
    // 與 JellyfishTheme.Uniforms 逐位元相同。畫面座標：x −1.3…1.3、y −0.5…0.5（y 向上）。
    struct JellyFrame {
        float4 map;       // x、y 每單位的像素數（位置）、大小每單位的像素數、每 pt 像素數
        float4 view;      // 寬、高（px）、海雪漂流距離、1 有音樂…0 靜止
        float4 front;     // 爆點波前：中心、半徑、經過秒數
        float4 drop;      // 爆點強度、種子、張力、跳動力度
        float4 whale;     // 鯨魚中心、朝向（橫轉、側傾）
        float4 whale2;    // 尾巴相位、可見度、散開程度、抬頭角度
        float4 tint[3];   // 低／中／高
        float4 deep;      // 深水的顏色
        float4 rings[8];  // 每個渦環兩格：中心、傘軸角度、經過秒數｜俯角、大小、強度、種子
    };

    // center 依視窗比例攤開，local 保持原來的形狀。
    inline float4 jelly_place(constant JellyFrame &f, float2 center, float2 local) {
        float2 px = center * f.map.xy + local * f.map.z;
        return float4(px / (f.view.xy * 0.5), 0, 1);
    }
    // 底數為 0 或負時，fast math 的 pow 可能算出 NaN（整片變白）。
    inline float jelly_pow(float x, float p) { return pow(max(x, 1e-4), p); }
    // 高斯
    inline float jelly_bump(float x) { return exp(-x * x); }
    // premultiplied 的顏色：alpha 至少等於最亮的通道，淺色桌布上才是有色的光。
    inline float4 jelly_solid(float3 c, float a) {
        c = softClip(max(c, 0.0));
        return float4(c, saturate(max(a, max(c.r, max(c.g, c.b)))));
    }
    // 波前抵達離中心 d 處的時間（秒）；JellyfishTheme.frontRadius 是它的反函數。
    inline float jelly_arrival(float d) { return -log(max(1.0 - d / 3.2, 0.02)) / 1.7; }

    """

    private static let resolve = """
    fragment float4 jelly_resolve(FullscreenOut in [[stage_in]], constant JellyFrame &f [[buffer(0)]], constant float4 &look [[buffer(1)]],
                                  texture2d<float> scene [[texture(0)]], texture2d<float> glow [[texture(1)]]) {
        float4 c = scene.sample(linearClamp, in.uv);
        float3 g = glow.sample(linearZero, in.uv).rgb * look.x;
        g = 1.0 - exp(-g);
        float ga = max(g.r, max(g.g, g.b));
        // 光暈疊在身體上時當成光相加，空的地方自己帶 alpha。
        c = float4(c.rgb + g * (1.0 - 0.55 * c.a), c.a + ga * look.y * (1.0 - c.a));
        c.rgb = softClip(c.rgb);
        c.a = saturate(max(c.a, max(c.r, max(c.g, c.b)) * look.y));
        float2 at = in.position.xy / f.map.w;
        return dither(c * edge_mask(at, f.view.xy / f.map.w, 16.0), in.position.xy);
    }
    """
}
