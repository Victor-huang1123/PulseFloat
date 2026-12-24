/// 被手撥開的雲：裂縫的形狀（步進時用），以及裂縫後面的夜空與漏下來的月光（合成時用）。
extension StormShaders {
    /// 接在 `cloud` 前面。`StormTouchUniforms` 與 Swift 的同名結構逐位元相同。
    static let rift = """
    struct StormTouchUniforms {
        float4 grid;      // 欄、列、撥開的程度 0…1、只有光（減少動態效果）
        float4 sway;      // 視窗拖動時的傾斜 x、y、經過秒數
    };
    // 這條視線穿過的裂縫；沿著視線幾乎不變，每個像素只算一次。
    struct StormRift {
        float gap;        // 到裂縫的距離（負的在裡面）
        float2 slope;     // 距離往哪裡增加
        float2 drag;      // 水氣被帶走多遠
        float pile;       // 推到旁邊堆起來的厚度
        float silver;     // 邊緣的月光
    };
    // 水氣格子：x 打開的程度、yz 被帶往哪裡。二次 B 樣條，邊緣才沒有格子的稜角；slope 是 x 對 uv 的斜率。
    inline float4 storm_vapour(float2 uv, constant StormTouchUniforms &touch, constant float4 *vapour, thread float2 &slope) {
        int2 size = int2(touch.grid.xy);
        float2 at = uv * touch.grid.xy - 0.5, near = round(at), f = at - near;
        float3 wx = float3(0.5 * (0.5 - f.x) * (0.5 - f.x), 0.75 - f.x * f.x, 0.5 * (0.5 + f.x) * (0.5 + f.x));
        float3 wy = float3(0.5 * (0.5 - f.y) * (0.5 - f.y), 0.75 - f.y * f.y, 0.5 * (0.5 + f.y) * (0.5 + f.y));
        float3 dx = float3(f.x - 0.5, -2.0 * f.x, f.x + 0.5), dy = float3(f.y - 0.5, -2.0 * f.y, f.y + 0.5);
        float4 sum = 0;
        slope = 0;
        for (int y = 0; y < 3; y++) for (int x = 0; x < 3; x++) {
            int2 c = clamp(int2(near) + int2(x - 1, y - 1), int2(0), size - 1);
            float4 v = vapour[c.y * size.x + c.x];
            sum += v * wx[x] * wy[y];
            slope += v.x * float2(dx[x] * wy[y], wx[x] * dy[y]);
        }
        // 先敞開一陣子才合攏，最後一步又慢到看不出來。
        float t = saturate(sum.x / 1.05);
        slope *= touch.grid.xy * 6.0 * t * (1.0 - t) * 1.24;
        sum.x = t * t * (3.0 - 2.0 * t) * 1.3;
        return sum;
    }
    inline StormRift storm_rift(float2 uv, constant StormUniforms &u, constant StormTouchUniforms &touch, constant float4 *vapour) {
        float2 slope;
        float4 v = storm_vapour(uv, touch, vapour, slope);
        slope *= float2(1.0 / u.view.y, -1.0) * float2(u.view.y / u.view.x, 1.0);
        float open = v.x * touch.grid.z, moving = 1.0 - touch.grid.w, edge = saturate(open * 2.2) * saturate(1.6 - open);
        StormRift rift;
        rift.gap = 0.36 - 0.48 * open * moving;
        rift.slope = -0.48 * slope * touch.grid.z * moving;
        // 慢慢合起來的時候，邊緣一邊捲。
        float2 q = float2((uv.x - 0.5) * u.view.x, 1.0 - uv.y);
        float turn = (vnoise(q * 4.0 + 3.0) - 0.5) * 4.0 + (1.2 - open) * 2.6;
        rift.drag = (v.yz * saturate(open * 1.6) + float2(cos(turn), sin(turn)) * 0.030 * edge) * moving;
        rift.pile = 0.035 * edge * moving;
        rift.silver = saturate(open * 1.5) * mix(1.0, 0.45, touch.grid.w);
        return rift;
    }
    template <bool T>
    inline StormRift storm_toward(StormRift rift, float2 step) {
        if (T) rift.gap += dot(rift.slope, step);
        return rift;
    }

    """

    /// 接在 `cloud` 後面、`sky` 前面。
    static let night = """
    inline float4 storm_behind(float4 under, float4 top) { return top + under * (1.0 - top.a); }
    // 視窗被拖動時，雨跟著斜。
    inline float2 storm_slant(float2 q, constant StormTouchUniforms &touch) { return q + float2(touch.sway.x * 0.55 * (q.y - 0.42), 0); }

    // 整朵雲像掛在空中的棉花一樣晃，越高晃得越多。畫好的雲整張推歪就好，停下時才不會有顆粒跳動。
    inline float2 storm_lean(float2 uv, constant StormUniforms &u, constant StormTouchUniforms &touch) {
        float high = smoothstep(0.25, 0.95, 1.0 - uv.y);
        return uv + touch.sway.xy * float2(-0.30 / u.view.x, 0.10) * high;
    }

    // 裂縫後面是真正的夜空：星星，與躲在主塔後面的月亮（和爆點時的是同一顆）。
    inline float4 storm_night(float4 result, float2 q, float2 uv, constant StormUniforms &u, constant StormTouchUniforms &touch, constant float4 *vapour) {
        float2 slope;
        float open = storm_vapour(uv, touch, vapour, slope).x * touch.grid.z * (1.0 - touch.grid.w);
        if (open <= 0.2) return result;
        float inside = smoothstep(0.005, 0.095, storm_body(float3(q.x / u.view.y, q.y, 0), storm_lift(u, q.x) * 0.36, u)) * smoothstep(u.levels.x - 0.02, u.levels.x + 0.05, q.y);
        float shown = smoothstep(0.25, 0.70, open) * inside;
        if (shown <= 0) return result;
        float3 tint = storm_tint(u, q.x);
        float3 sky = u.shade.rgb * 0.42 + tint * tint * 0.07;
        float2 moonward = q - float2(u.hole.x * u.view.y, u.hole.y);
        float away = length(moonward);
        sky += (u.moon.rgb * 0.35 + tint * tint * 0.35) * exp(-max(0.0, away - 0.085) * 7.0);
        for (int layer = 0; layer < 2; layer++) {
            float cells = layer == 0 ? 15.0 : 27.0;
            float2 g = q * cells + layer * 13.7, cell = floor(g), h = hash22(cell + 3.0);
            float rare = hash21(cell + 21.7);
            if (rare > (layer == 0 ? 0.42 : 0.55)) continue;
            float size = max(mix(0.0085, 0.0026, sqrt(rare * 1.8)) * (layer == 0 ? 1.0 : 0.65), u.view.z * 0.7);
            float d = length(g - cell - 0.2 - 0.6 * h) / cells;
            float beat = 0.75 + 0.25 * sin(touch.sway.z * (3.0 + 4.0 * h.x) + h.y * 6.28);
            sky += mix(float3(1), tint, 0.25) * beat * (smoothstep(size, size * 0.35, d) + 0.30 * exp(-d * d / (size * size * 9.0))) * smoothstep(0.085, 0.13, away);
        }
        const float moon = 0.085;
        float disc = smoothstep(u.view.z, -u.view.z, away - moon);
        if (disc > 0) {
            float2 m = moonward / moon;
            float seas = smoothstep(0.36, 0.66, fbm(m * 1.9 + 7.1, 3));
            sky = mix(sky, mix(tint, float3(1), 0.80) * (1.0 - 0.18 * seas) * (0.80 + 0.20 * sqrt(max(0.0, 1.0 - dot(m, m)))), disc);
        }
        return storm_behind(result, float4(min(sky, 1.0), 1) * shown * 0.96);
    }

    // 月光從裂縫漏到雲底下，斜斜落在地面的霧上。
    inline float4 storm_beam(float2 q, float2 uv, constant StormUniforms &u, constant StormTouchUniforms &touch, constant float4 *vapour) {
        float base = u.levels.x, drop = base - q.y;
        if (drop < -0.04) return 0;
        float2 slope;
        float x = uv.x - max(0.0, drop) * 0.34 / u.view.x;
        float open = max(storm_vapour(float2(x, 1.0 - base - 0.10), touch, vapour, slope).x, storm_vapour(float2(x, 1.0 - base - 0.22), touch, vapour, slope).x);
        float light = smoothstep(0.25, 1.1, open) * touch.grid.z;
        if (light <= 0) return 0;
        float ray = 0.55 + 0.90 * vnoise(float2(x * u.view.x * 26.0, touch.sway.z * 0.6));
        float air = smoothstep(-0.04, 0.03, drop) * mix(0.75, 1.0, smoothstep(0.10, base, drop)) * smoothstep(u.levels.y - 0.085, u.levels.y + 0.02, q.y);
        float3 c = (u.moon.rgb * 0.7 + storm_tint(u, q.x) * 0.3) * light * ray * air * 0.24;
        return float4(c, max3(c.r, c.g, c.b));
    }

    """
}
