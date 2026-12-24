/// 雲霄飛車的著色器。
///
/// 全部以線性光畫進 HDR 貼圖：先把樂園上下顛倒畫一份當倒影，再畫天空與水面、軌道、桿件、面，最後是燈泡；
/// 燈泡不照亮任何東西，面的亮度由 `park_light` 依附近的燈估計。最後一次全畫面處理做色調與視窗邊緣的淡出。
enum CoasterShaders {
    static let source = GPUShader(common + CoasterWorldShaders.source + CoasterSolidShaders.source + CoasterBulbShaders.source + CoasterSparkShaders.source)

    private static let common = """
    // 與 Swift 的 CoasterTheme.Uniforms 逐位元相同。
    struct CoasterScene {
        float4x4 view;     // 世界 → 裁切空間（反向深度：近 1、遠 0）
        float4x4 before;   // 快門打開時的鏡頭（景物的動態模糊）
        float4x4 middle, trail; // 燈的快門中途與打開時的鏡頭：光跡由 trail 彎過 middle 拉到 view
        float4 eye;        // xyz 鏡頭、w 半視角正切
        float4 right, up, ahead; // w：寬高比、坐在車上的程度 0…1、爆點秒數（沒有時 -1）
        float4 wheel;      // xyz 摩天輪中心、w 輪面朝向
        float4 turn;       // 摩天輪角度、木馬角度、跑馬燈相位 0…1、燈光圖案 0…3
        float4 mood;       // 音樂的有無、張力、效果強度、頻譜平均
        float4 bands;      // 低、中、高、煙火秒數（沒有時 -1）
        float4 look;       // 每個像素在距離 1 的大小、燈泡最小半徑 px、燈光總量、品質 0 / 1 / 2
        float4 train;      // 亮著車頭燈的那列車的位置 0…1（弧長比例）、它照亮軌道的程度、車頭燈強度、亂數種子
        float4 lead;       // xyz 鏡頭所在那節車、w 射擊攤閃光
        float4 waves;      // 水波的四個相位（弧度）
        float4 tone[8];    // 天頂、天空、餘暉、低頻、中頻、高頻、燈泡、漆面
    };

    constant float wheel_radius = 3.45;
    constant float column_span = 11.95;
    constant float column_height = 2.95;

    inline float3 led_ramp(constant CoasterScene &s, float t) {
        t = saturate(t) * 2;
        return t < 1 ? mix(s.tone[3].rgb, s.tone[4].rgb, t) : mix(s.tone[4].rgb, s.tone[5].rgb, t - 1);
    }

    inline float level_at(constant float4 *levels, float x) {
        float f = clamp((x / column_span * 0.5 + 0.5) * 51.0, 0.0, 51.0);
        int i = int(f), j = min(51, i + 1);
        return mix(levels[i >> 2][i & 3], levels[j >> 2][j & 3], f - i);
    }

    // 會動的群組：0 不動、1 摩天輪（座標在輪面上）、2 旋轉木馬。
    inline float3 to_world(constant CoasterScene &s, float3 p, float group) {
        if (group > 1.5) {
            float2 c = float2(9.1, -0.9), q = p.xz - c;
            float a = s.turn.y;
            return float3(c.x + q.x * cos(a) - q.y * sin(a), p.y, c.y + q.x * sin(a) + q.y * cos(a));
        }
        if (group > 0.5) {
            float a = s.turn.x, y = s.wheel.w;
            float2 q = float2(p.x * cos(a) - p.y * sin(a), p.x * sin(a) + p.y * cos(a));
            return s.wheel.xyz + float3(cos(y), 0, -sin(y)) * q.x + float3(0, q.y, 0) + float3(sin(y), 0, cos(y)) * p.z;
        }
        return p;
    }

    // 大鼓：光環由輪心往外炸開；r 是離輪心的距離（輪緣為 1）。弱的只在內圈亮一下。
    inline float kick_ring(constant GPUAudio &audio, float r) {
        float sum = 0;
        for (int i = 0; i < 6; i++) {
            float age = audio.kicks[i].x, power = audio.kicks[i].y;
            if (power <= 0 || age > 0.9) continue;
            float reach = mix(0.45, 1.25, power), front = 0.34 + (reach - 0.34) * (1 - exp(-age * 5.5));
            float d = (r - front) / (r > front ? 0.06 : 0.12);
            sum += power * power * exp(-d * d) * exp(-age * 3.4);
        }
        return sum;
    }

    // 同一下繼續往外：碼頭上的燈串依離摩天輪的距離一波一波亮。
    inline float kick_wave(constant GPUAudio &audio, float distance) {
        float sum = 0;
        for (int i = 0; i < 6; i++) {
            float age = audio.kicks[i].x, power = audio.kicks[i].y;
            if (power <= 0.25) continue;
            float d = (distance - 2.5 - age * 30.0) / 1.7;
            sum += power * power * exp(-d * d) * exp(-age * 1.5);
        }
        return sum;
    }

    // 燈光總量：張力把樂園的燈一區一區關掉（遠離鏈條坡的先滅），爆點那一幀全開。
    inline float park_power(constant CoasterScene &s, float3 p) {
        float order = saturate((abs(p.x - 6.0) + 1.0) / 22.0);
        return s.look.z * (1 - 0.90 * smoothstep(0.0, 0.30, s.mood.y * 1.25 - 0.95 * (1 - order)));
    }

    inline float3 firework_light(constant CoasterScene &s) {
        float t = s.bands.w;
        if (t < 0) return 0;
        float a = 0.8 * exp(-t * 5.0), b = t > 1.72 ? smoothstep(1.72, 1.80, t) * exp(-(t - 1.8) * 3.0) : 0;
        return (s.tone[6].rgb * a + mix(s.tone[4].rgb, s.tone[6].rgb, 0.4) * b) * s.mood.z;
    }

    // 附近的燈照在面上的光。
    inline float3 park_light(constant CoasterScene &s, constant float4 *levels, float3 p, float3 n) {
        float power = park_power(s, p);
        float3 light = s.tone[1].rgb * (0.30 + 0.14 * n.y) + s.tone[2].rgb * 0.05;
        light += s.tone[6].rgb * power * (0.55 + 0.45 * n.z) * 0.20 * exp(-max(p.y - 0.9, 0.0) / 1.5);
        float3 d = s.wheel.xyz - p;
        float q = dot(d, d);
        float3 wheel = led_ramp(s, 0.25 + 0.5 * s.bands.y) * (0.10 + 0.55 * s.mood.w + 0.6 * s.bands.x);
        light += wheel * power * saturate(0.45 + 0.55 * dot(n, d) / sqrt(q + 1e-4)) * 7.0 / (7.0 + q);
        float level = level_at(levels, p.x), depth = p.z - 1.0;
        light += led_ramp(s, p.x / column_span * 0.5 + 0.5) * level * power * 0.55 * exp(-depth * depth * 0.22 - max(p.y - level * column_height, 0.0) * 1.1);
        float3 h = s.lead.xyz - p;
        light += s.tone[6].rgb * s.train.z * 0.30 / (0.30 + dot(h, h) * 0.5);
        light += firework_light(s) * (0.5 + 0.5 * n.y);
        return light;
    }

    """
}
