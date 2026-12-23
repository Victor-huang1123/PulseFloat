/// 彩繪花窗的 MSL（自動接在 `GPUShaders.common` 後面）。光一律用線性值計算，輸出前才壓縮並轉成 sRGB。
enum RoseShaders {
    static let source = GPUShader(RoseBakeShaders.text + scene + RoseShardShaders.text)

    private static let scene = """
    struct RoseFrame {
        float4 view;     // 寬 px、高 px、每單位像素數、每 pt 像素數
        float4 state;    // 播放中 0…1、白光、光柱張開
        float4 light;    // 背光的顏色、光柱取樣數
        float4 stone;    // 石材底色、張力
        float4 drift;    // 雲影漂移的 sin/cos 兩組
        float4 sky;      // 白光外圍的淡色
        float4 more;     // 動態強度、細節 0…2
    };
    constexpr sampler nearZero(filter::nearest, address::clamp_to_edge);

    inline float2 world_at(float2 pixel, constant RoseFrame &f) { return (pixel - f.view.xy * 0.5) / f.view.z; }
    inline float2 uv_at(float2 p, constant RoseFrame &f) { return p * f.view.z / f.view.xy + 0.5; }
    // 底片般的壓縮：亮的時候往淺色走，暗的時候保留寶石色。
    inline float3 develop(float3 c) { return toSRGB(1 - exp(-c)); }

    // 窗外的天空：慢慢飄過的雲影；靜止時是固定的一片。
    inline float sky_at(float2 p, constant RoseFrame &f) {
        float cloud = vnoise(p * 2.6 + 11 + f.drift.xy * 0.9) + 0.5 * vnoise(p * 5.2 + 3 + f.drift.zw * 0.8);
        return 1 + 0.55 * f.state.x * (cloud - 0.75);
    }
    // 空窗櫺後面的白光：中心最強，往外很快變弱。
    inline float void_at(float2 p, constant RoseFrame &f) {
        float d = length(p - ROSE);
        return f.state.y * (2.6 * exp(-d * d / 0.06) + 0.60 * exp(-d * d / 0.40));
    }
    inline float3 void_color(float2 p, constant RoseFrame &f) {
        float d = length(p - ROSE);
        return mix(f.sky.rgb, f.light.rgb, exp(-d * d / 0.055)) * void_at(p, f);
    }
    // 很強的光穿過玻璃時往同色相的淺色走；直接加白會把藍玻璃洗成灰紫。
    inline float3 heated(float3 tone, float light) {
        float3 hot = mix(tone / max(max(tone.r, max(tone.g, tone.b)), 0.02), float3(1), 0.22);
        return tone * light + hot * 0.20 * max(0.0, light - 1.1);
    }
    // 一片玻璃透出來的光（線性，未壓縮）。pane 是離邊界的距離、grain 是流紋。
    inline float3 through(float3 tone, float light, float pane, float grain, float sky) {
        float paint = 0.42 + 0.58 * smoothstep(LEAD * 0.8, 0.019, pane);
        return heated(tone, light * mix(0.62, 1.42, grain) * sky) * paint * 1.05;
    }

    // 玻璃的光單獨畫一張半解析度的圖：光柱、光暈與石材上的染色都由它來。
    fragment float4 rose_light(FullscreenOut in [[stage_in]], constant RoseFrame &f [[buffer(0)]],
                               device const float4 *lights [[buffer(1)]], device const float4 *tones [[buffer(2)]],
                               texture2d<float> shape [[texture(0)]]) {
        float4 s = shape.sample(nearZero, in.uv);
        int id = int(s.x + 0.5) - 1;
        if (id < 0 || s.z > 0.5) return 0;
        float2 p = (in.uv - 0.5) * f.view.xy / f.view.z;
        float4 l = lights[id];
        float cover = smoothstep(LEAD * 0.6, LEAD * 1.6, s.y);
        float3 c = l.y > 0 ? void_color(p, f) * 1.3 : heated(tones[id].rgb, l.x * sky_at(p, f));
        return float4(min(c, 6.0) * cover, 1);
    }

    // 光柱：由玫瑰上方的太陽往外、往下放射。
    fragment float4 rose_shafts(FullscreenOut in [[stage_in]], constant RoseFrame &f [[buffer(0)]], texture2d<float> glow [[texture(0)]]) {
        float2 p = (in.uv - 0.5) * f.view.xy / f.view.z;
        float2 sun = float2(0, -0.17), ray = p - sun;
        int count = int(f.light.w);
        float span = 0.40 + 0.26 * f.state.z + 0.16 * f.state.y;
        float3 sum = 0;
        float total = 0;
        for (int i = 0; i < count; i++) {
            float t = (float(i) + 0.5) / count, w = (1 - t) * (1 - t * 0.5);
            float3 c = glow.sample(mipClamp, uv_at(p - ray * t * span, f), level(1.0 + 1.2 * t)).rgb;
            sum += max(c - 0.22, 0.0) * w;
            total += w;
        }
        // 窗櫺把光切成一束束。
        float a = atan2(ray.x, ray.y), r = length(ray);
        float beams = 0.45 + 1.1 * vnoise(float2(a * 9 + 20 + f.drift.x * 0.5 * f.state.x, 3.7));
        beams *= 0.7 + 0.6 * vnoise(float2(a * 31 + 60 - f.drift.y * 0.6 * f.state.x, 8.1));
        float3 air = sum / max(total, 1e-3) * beams * smoothstep(0.02, 0.30, r) * exp(-r * r / 0.62) * (0.10 + 0.62 * f.state.z + 1.5 * f.state.y);
        // 玻璃四周的光暈：螺旋取樣，直接放大最小的幾層 mip 會看出方格。
        int taps = count / 2;
        float3 halo = 0;
        float weight = 0;
        for (int i = 0; i < taps; i++) {
            float t = (float(i) + 0.5) / taps, w = exp(-t * 2.6);
            halo += glow.sample(mipClamp, uv_at(p + 0.17 * sqrt(t) * float2(cos(i * 2.39996), sin(i * 2.39996)), f), level(3.0)).rgb * w;
            weight += w;
        }
        return float4(air + halo / max(weight, 1e-3) * 0.20, 1);
    }

    fragment float4 rose_scene(FullscreenOut in [[stage_in]], constant RoseFrame &f [[buffer(0)]],
                               device const float4 *lights [[buffer(1)]], device const float4 *tones [[buffer(2)]],
                               texture2d<float> shape [[texture(0)]], texture2d<float> surface [[texture(1)]],
                               texture2d<float> glow [[texture(2)]], texture2d<float> shafts [[texture(3)]]) {
        uint2 at = uint2(in.position.xy);
        float2 p = world_at(in.position.xy, f);
        float4 s = shape.read(at), m = surface.read(at);
        float unit = f.view.z;
        float3 key = normalize(float3(-0.52, -0.72, 0.62));
        float4 out = 0;
        if (s.w > 0) {
            float2 n = (m.xy - 0.5) * 2;
            int id = int(s.x + 0.5) - 1;
            float3 color = 0;
            float alpha = 1;
            float3 near = glow.sample(mipClamp, in.uv + n * 0.020 * unit / f.view.xy, level(2.2)).rgb;
            float3 wide = glow.sample(mipClamp, in.uv, level(4.2)).rgb;
            // 石材：固定的側光，加上旁邊玻璃染上來的顏色。
            float dusk = (1 - 0.62 * f.stone.w) * (1 - 0.45 * f.state.y);
            float3 rock = f.stone.rgb * (m.z * m.z * 0.62 * dusk + (min(near, 1.6) * 0.34 + min(wide, 1.2) * 0.26) * (0.35 + 0.65 * m.w));
            if (id >= 0 && s.z < 1) {
                float4 l = lights[id];
                float3 pane;
                if (l.y > 0) {
                    float w = void_at(p, f);
                    pane = void_color(p, f);
                    alpha = saturate(max(0.35, 1 - exp(-w * 1.6)));
                } else {
                    pane = through(tones[id].rgb, l.x, s.y, m.w, sky_at(p, f));
                    pane *= 1 - 0.28 * m.z;
                    // 玻璃表面的起伏反射一點月光。
                    float sheen = pow(saturate(dot(normalize(float3(n * 0.8, 1)), normalize(key + float3(0, 0, 1)))), 24.0);
                    pane += float3(0.80, 0.90, 1.0) * 0.016 * sheen + near * 0.05;
                    alpha = 0.90;
                }
                // 鉛條：圓背上一道細高光，玻璃亮時邊緣被光吃掉一點。
                float3 metal = float3(0.020, 0.022, 0.026) + float3(0.095, 0.10, 0.115) * pow(saturate(dot(normalize(float3(n, 0.75)), key)), 4.0) * dusk + near * 0.03;
                float width = min(1.0, 2 * LEAD * unit * 0.9);
                float lead = saturate(0.5 + (LEAD - s.y) * unit) * width;
                pane = mix(pane, metal, lead);
                alpha = mix(alpha, 1.0, lead);
                color = mix(pane, rock, s.z);
                alpha = mix(alpha, 1.0, s.z);
            } else {
                color = rock;
            }
            out = float4(develop(color), alpha) * s.w;
        }
        // 光暈與光柱疊在最前面；邊緣淡出。
        float edge = edge_mask(in.position.xy / f.view.w, f.view.xy / f.view.w, 16);
        float3 air = shafts.sample(linearClamp, in.uv).rgb;
        float2 rim = abs(p) - (0.5 * f.view.xy / unit - float2(0.34, 0.13));
        float inner = smoothstep(1.0, 0.0, max(rim.x / 0.34, rim.y / 0.13));
        edge *= inner * inner;
        float3 haze = develop(air * edge * mix(1.0, 0.42, s.w));
        float veil = max(haze.r, max(haze.g, haze.b));
        out.rgb = out.rgb + haze * (1 - out.rgb);
        out.a = 1 - (1 - out.a) * (1 - veil);
        return dither(out, in.position.xy);
    }
    """
}
