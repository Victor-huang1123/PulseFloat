/// 像素冒險的著色器：把索引畫布、四層背景與抖動的光影合成，再以最近鄰放大。
enum PixelShaders {
    static let source = GPUShader("""
    struct PixelUniforms {
        float4 view;      // 邏輯寬、高、放大倍率、細緻度（0 低、1 高）
        float4 frame;     // 裁切位移（px）x、y；抖動淡出的寬度：左右、上
        float4 scroll;    // 雲、遠景、中景的捲動（邏輯像素）；星星的閃爍相位（整數）
        float4 stage;     // 這一關、下一關、翻牌的時間（小於 0 表示沒有）、夜色（階數）
        float4 beam;      // 光束中心 y、照明半徑、強度、起點 x
        float4 lights[6]; // x、y、半徑、強度（階數）
    };

    // 每個顏色暗一階、亮一階是誰：夜色與光都只在色盤裡移動，不產生新顏色。
    constant uchar pixelDim[32] = { 0, 1, 1, 2, 3, 4, 5, 1, 7, 1, 9, 10, 1, 12, 13, 14, 12, 16, 17, 1, 19, 20, 19, 22, 3, 24, 19, 26, 27, 1, 29, 30 };
    constant uchar pixelLit[32] = { 0, 1, 3, 4, 5, 6, 6, 8, 5, 10, 11, 8, 13, 14, 15, 27, 17, 18, 25, 20, 21, 28, 23, 25, 25, 25, 27, 28, 28, 30, 31, 28 };
    constant float pixelTile = 13.0;

    inline float bayer4(int2 p) {
        uint a = uint(p.x ^ p.y), b = uint(p.x);
        return (float(((a & 1) << 3) | ((b & 1) << 2) | (a & 2) | ((b & 2) >> 1)) + 0.5) / 16.0;
    }
    inline float bayer8(int2 p) { return (bayer4(p) * 4.0 + bayer4(p >> 2) - 0.5 + 0.03125) / 4.0; }

    inline uint pixelSky(int2 p, float height) {
        // 天空五階：帶狀，只在交界的兩三排抖動。
        float up = 1.0 - float(p.y) / height;          // 0 底 → 1 頂
        float t = clamp((0.98 - up) / 0.62, 0.0, 1.0) * 4.0;
        float band = floor(t), f = t - band;
        float edge = smoothstep(0.55, 1.0, f);
        return uint(2.0 + min(4.0, band + (bayer4(p) < edge ? 1.0 : 0.0)));
    }

    fragment float4 pixel_fragment(FullscreenOut in [[stage_in]],
                                   constant PixelUniforms &u [[buffer(0)]],
                                   constant float4 *colors [[buffer(1)]],
                                   texture2d<uint> canvas [[texture(0)]],
                                   texture2d_array<uint> strips [[texture(1)]]) {
        int2 size = int2(u.view.xy);
        int2 p = clamp(int2(floor((in.position.xy + u.frame.xy) / u.view.z)), int2(0), size - 1);

        // 邊緣以抖動溶掉，圓角與視窗一致。
        float2 half_ = u.view.xy * 0.5, q = abs(float2(p) + 0.5 - half_);
        float2 inner = max(u.frame.zw * 0.6, 1.0);
        float2 k = max(q - (half_ - inner * 2.2), 0.0) / (inner * 2.2);
        float solid = 1.0 - length(k);
        float reach = clamp(solid * 2.1 - 0.06, 0.0, 1.0);
        if (reach < 1.0 && bayer8(p) >= reach) return float4(0.0);

        // 換關：一塊塊磚沿著垂直軸翻面，由左到右。
        int2 w = p;
        uint stage = uint(u.stage.x);
        bool rim = false, hole = false;
        if (u.stage.z >= 0.0) {
            float2 tile = floor(float2(p.x, size.y - 1 - p.y) / pixelTile);
            float start = 0.56 * tile.x * pixelTile / u.view.x + 0.03 * tile.y;
            float turn = clamp((u.stage.z - start) / 0.2, 0.0, 1.0);
            if (turn >= 0.5) stage = uint(u.stage.y);
            if (turn > 0.0 && turn < 1.0) {
                float open = max(abs(cos(turn * PI)), 0.02);
                float center = tile.x * pixelTile + pixelTile * 0.5;
                float x = (float(p.x) + 0.5 - center) / open;
                hole = abs(x) > pixelTile * 0.5;
                rim = !hole && x + 1.0 / open > pixelTile * 0.5;
                w.x = clamp(int(floor(center + x)), 0, size.x - 1);
            }
        }

        uint actor = canvas.read(uint2(p.x, p.y + size.y)).x;
        uint ink = actor;
        bool behind = false, awake = false;
        if (ink == 0) {
            if (hole) ink = 1;
            else if (rim) ink = 28;
            else ink = canvas.read(uint2(w)).x;
            // 加了 64 的是大王：夜色裡牠仍然看得清楚。
            awake = ink >= 64;
            ink &= 63;
        }
        if (ink == 0) {
            behind = true;
            int span = int(strips.get_width()), row = int(strips.get_height()) - (size.y - w.y);
            uint base = stage * 4;
            if (row >= 0) {
                ink = strips.read(uint2(uint((w.x + int(u.scroll.z)) % span), uint(row)), base + 3).x;
                if (ink == 0) ink = strips.read(uint2(uint((w.x + int(u.scroll.y)) % span), uint(row)), base + 2).x;
                if (ink == 0) ink = strips.read(uint2(uint((w.x + int(u.scroll.x)) % span), uint(row)), base + 1).x;
                if (ink == 0) {
                    int x = w.x - size.x / 2 + span / 2;
                    if (x >= 0 && x < span) ink = strips.read(uint2(uint(x), uint(row)), base).x;
                    // 星星輪流眨眼。
                    if (ink == 24 && (uint(x * 7 + row * 13) + uint(u.scroll.w)) % 9 == 0) ink = 0;
                }
            }
            if (ink == 0) ink = pixelSky(w, u.view.y);
        }

        // 夜色與光：以抖動決定這一格要在色盤裡走幾階。
        float level = -u.stage.w * (actor != 0 ? 0.0 : (behind ? 1.0 : (awake ? 0.0 : 0.8)));
        if (u.view.w > 0.5) {
            float2 at = float2(p) + 0.5;
            for (int i = 0; i < 6; i++) {
                float4 l = u.lights[i];
                if (l.w <= 0.0) continue;
                float fall = 1.0 - length(at - l.xy) / max(l.z, 1.0);
                if (fall > 0.0) level += l.w * fall * (actor != 0 ? 0.35 : 1.0);
            }
            if (u.beam.z > 0.0) {
                // 光束左端是圓的，光不會被切成一條直線。
                float fall = 1.0 - length(float2(max(u.beam.w - at.x, 0.0), at.y - u.beam.x)) / max(u.beam.y, 1.0);
                if (fall > 0.0) level += u.beam.z * fall * (actor != 0 ? 0.0 : 1.0);
            }
            level = min(level, awake ? 0.0 : (actor != 0 ? 0.6 : 1.6));
        }
        int steps = int(floor(level + bayer4(p)));
        for (int i = 0; i < min(steps, 2); i++) ink = pixelLit[ink];
        for (int i = 0; i < min(-steps, 3); i++) ink = pixelDim[ink];
        return colors[stage * 32 + ink];
    }
    """)
}
