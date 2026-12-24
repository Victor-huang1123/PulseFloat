/// 儀表的 MSL：共用的空間（稜線、鏡頭、投影）在這裡，稜線、玻璃與記號各自一份，全部接成一份原始碼。
///
/// 世界座標就是版面的 pt（y 向下、z 朝向觀眾），z = 0 的平面剛好是畫面：平常放在上面的字與記號逐點不變，
/// 只有退在後面的瀑布隨著眼睛的位置產生視差。爆點時同一套座標直接飛進去。
enum HUDShaders {
    static let source = GPUShader(space + HUDRidgeShaders.source + HUDPanelShaders.source)

    private static let space = """
    struct HudU {
        float4 view;     // 寬、高（版面 pt）、每 pt 像素數、掃描光的位置 0…1
        float4 eye;      // 眼睛 x、y、到畫面的距離、滾轉
        float4 plot;     // 左、右、基線、振幅
        float4 depth;    // 稜線間距、捲動相位、列數、最新一列的索引
        float4 world;    // 鏡頭平移 x、y、往前走了多遠、第二台儀表放在多遠
        float4 form;     // 峽谷、瀑布的長度倍率、弧度、掃描光的強弱
        float4 squash;   // 壓成一條線的程度、線的高度、點亮、瀑布的實心程度
        float4 front;    // 前景玻璃：不透明度、第幾台、跳動力度、線寬倍率
        float4 touch;    // 頭頂的峽谷降下來多少、保留、頻段數、安靜的程度 0…1
        float4 color[3];
        float4 deep;     // 燻黑玻璃
        float4 pane;     // 玻璃片的不透明度、邊緣閃光、向外彎的幅度、保留
    };
    constant int kColumns = 192;

    // 頻譜資料：0…列數−1 歷史、接著是即時與峰值保持。
    inline float hud_value(const device float *data, int row, float x) {
        float c = saturate(x) * float(kColumns - 1);
        int i = int(c), j = min(i + 1, kColumns - 1);
        return mix(data[row * kColumns + i], data[row * kColumns + j], c - float(i));
    }

    struct HudSpot { float3 p; float floor_; float heat; };

    // 大鼓：從低頻端的前緣出發，掃過前景曲線、再往深處傳開的壓力波。x 是抬升、y 是熱度。
    inline float2 hud_wave(constant GPUAudio &audio, float x, float back, float unit) {
        float r = length(float2((x + 0.02) * 330.0, back / unit * 0.62));
        float2 sum = 0;
        for (int i = 0; i < 6; i++) {
            float4 k = audio.kicks[i];
            if (k.y <= 0) continue;
            float d = (r - 16.0 - k.x * 620.0) / (26.0 + 26.0 * k.x);
            float g = k.y * exp(-k.x * 2.4) * exp(-d * d);
            sum += float2(g * (1.0 - 0.7 * d * d), g);
        }
        return sum * (0.4 + 0.6 * audio.clock.w);
    }

    // 頻率位置 x、高度 v、離前景幾列 → 還沒經過鏡頭的位置。loop：0 是平常這一台、1 是遠方那一台、−1 是飛行時倒掛在頭頂的峽谷。
    inline HudSpot hud_spot(constant HudU &u, constant GPUAudio &audio, float x, float v, float k, float loop) {
        HudSpot out;
        float unit = u.view.y / 155.0, side = x * 2 - 1, canyon = loop < 0.5 ? u.form.x : 0.0;
        float back = k * u.depth.x * u.form.y;
        float2 wave = hud_wave(audio, x, back, unit);
        float lifted = v + wave.x * (0.10 + 0.13 * min(v * 3.0, 1.0));
        // 峽谷：中間讓出一條路，兩側的稜線長成高牆。
        float wall = smoothstep(0.06, 0.62, abs(side));
        float h = mix(lifted, 0.10 * lifted + wall * (0.25 + 2.9 * lifted * lifted * (1.2 + abs(side))), canyon);
        h *= 1 - canyon * smoothstep(41.5, 44.0, k);
        float half_ = (u.plot.y - u.plot.x) * 0.5;
        float y = u.plot.z - u.plot.w * h;
        y = mix(y, u.squash.y - (lifted - 0.4) * u.plot.w * 0.20, u.squash.x);
        out.p = float3((u.plot.x + u.plot.y) * 0.5 + side * half_ * (1 + 1.3 * canyon), y, u.form.z * side * side - back - max(loop, 0.0) * u.world.w);
        out.floor_ = mix(u.plot.z + 90.0 * unit * canyon, u.squash.y + 3.0, u.squash.x);
        out.heat = wave.y;
        if (loop < 0) {
            float middle = u.view.y - 2 * u.world.y - (30.0 + 280.0 * (1 - u.touch.x)) * unit;
            out.p.y = middle - out.p.y; out.floor_ = middle - out.floor_;
        }
        return out;
    }

    inline float3 hud_camera(constant HudU &u, float3 p) {
        p += float3(u.world.xyz);
        float2 c = u.view.xy * 0.5, q = p.xy - c;
        float s = sin(u.eye.w), k = cos(u.eye.w);
        return float3(c + float2(k * q.x - s * q.y, s * q.x + k * q.y), p.z);
    }
    // 離軸投影：眼睛移動時 z = 0 的平面不動。
    inline float4 hud_clip(constant HudU &u, float3 p) {
        float w = (u.eye.z - p.z) / u.eye.z;
        float2 s = (p.xy - u.eye.xy) + u.eye.xy * w;
        return float4(s.x / u.view.x * 2 - w, w - s.y / u.view.y * 2, (w - 0.05) * (8.0 / 7.95), w);
    }
    inline float2 hud_screen(constant HudU &u, float4 c) { return (c.xy / max(c.w, 0.02) * float2(0.5, -0.5) + 0.5) * u.view.xy; }

    // 稜線越遠越淡；飛進峽谷時改看離眼睛多遠，第二台儀表則由霧裡浮現。
    inline float hud_fade(constant HudU &u, float k, float x, float3 p, float loop) {
        float near = saturate(1 - k / u.depth.z), gap = (u.eye.z - p.z) / u.eye.z;
        near = near * (0.35 + 0.65 * near) * smoothstep(0.0, 0.1, near);
        near *= smoothstep(0.0, 0.03, x) * smoothstep(1.0, 0.97, x);
        if (loop > 0.5) return near * smoothstep(3.6, 1.8, gap);
        return mix(near, smoothstep(2.4, 0.9, gap) * smoothstep(0.04, 0.16, gap), u.form.x);
    }
    inline float hud_scan(constant HudU &u, float x) {
        float d = u.view.w - x;
        d -= floor(d);
        return u.form.w * (exp(-d * 26.0) + exp(-(1 - d) * 120.0));
    }

    """
}
