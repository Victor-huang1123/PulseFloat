/// 晶片的 MSL（自動接在 `GPUShaders.common` 後面）：共用函式、立體方塊、搜尋波前與邊緣淡出。
/// 金屬線與 via 在 `ChipWireShaders`；俯視的矽面貼圖在 `ChipAtlasShaders`，只在建立時畫一次。
enum ChipShaders {
    static let source = GPUShader(scene + ChipDropShaders.source + blocks + ChipWireShaders.source + ChipDropShaders.surfaces + ChipDropShaders.stages + ChipAtlasShaders.source)

    private static let scene = """
    struct Chip {
        float4 right;      // xyz 右、w NDC x 縮放
        float4 up;         // xyz 上、w NDC y 縮放
        float4 forward;    // xyz 朝觀者、w 1/相機距離
        float4 target;     // xyz 注視點、w 畫面垂直位移（NDC）
        float4 z[2];       // 各層高度：0…3 訊號、4、5 時脈、6 矽面、7 巨集頂面
        float4 look;       // x 高畫質為 1、y 流動相位、z 訊號光點量、w 景深（px）
        float4 pulse;      // x 時脈樹路徑總長、y 到達葉節點的秒數、z 動態強度、w 最長一條訊號線的長度
        float4 fade;       // x 左右淡出、y 上下淡出（pt）
        float4 deep, tint, clock, accent;
        float4 metal[4];   // 四層訊號線的顏色
        float4 gate;       // x 張力（爆點時停在當下的值）
        float4 surge;      // 爆點：x 經過秒數、y 強度（0 表示沒有）、z 種子、w 光的強度
    };

    // 演奏時把反射光調暗，發光的脈衝與熱圖才是主角；靜止時恢復成完整的佈局。
    inline float ambient(constant Chip &c) { return 1 - 0.42 * min(1.0, c.look.z * 1.4); }
    inline float height(constant Chip &c, float index) { int i = int(index + 0.5); return c.z[i / 4][i % 4]; }
    inline float4 project(float3 p, constant Chip &c) {
        float3 v = p - c.target.xyz;
        float w = 1 - dot(v, c.forward.xyz) * c.forward.w;
        return float4(dot(v, c.right.xyz) * c.right.w, dot(v, c.up.xyz) * c.up.w + c.target.w * w, 0.5 * w, w);
    }
    // 這個深度一個單位對應的像素數，以及離對焦平面多遠造成的模糊半徑（px）。
    inline float pixelsPerUnit(float w, constant Chip &c, constant GPUAudio &a) { return c.right.w * a.view.x * 0.5 / max(w, 0.05); }
    inline float blurPixels(float w, constant Chip &c) { return c.look.w * smoothstep(0.10, 0.46, abs(w - 1.0)); }

    inline float band(const device float *bands, float x) {
        float at = saturate((x + 60) / 120) * 63;
        int i = min(62, int(at));
        float f = at - i;
        return mix(bands[i], bands[i + 1], f * f * (3 - 2 * f));
    }

    // 功率熱圖：由靠近觀者的一側往後延伸，延伸多遠就是該頻段的能量；activity 讓邊界依每個元件自己的活動度錯開。
    inline float heat(float2 p, float level, float activity) {
        return smoothstep(0.0, 0.26, level * 1.22 - saturate((26 - p.y) / 52) + (activity - 0.5) * 0.30 - 0.05) * step(0.004, level);
    }

    // 沿時脈樹擴散的脈衝：s 是由根節點算起的路徑長。所有葉節點路徑等長，所以同時到達。
    inline float clockPulse(float s, constant Chip &c, constant GPUAudio &a) {
        float sum = 0;
        for (int i = 0; i < 6; i++) {
            float power = a.kicks[i].y;
            if (power <= 0) continue;
            float t = a.kicks[i].x + 0.012, k = saturate(t / c.pulse.y);
            float head = c.pulse.x * (1 - pow(1 - k, 1.45)), behind = head - s;
            float shape = behind >= 0 ? exp(-behind / 17.0) : exp(-behind * behind / 3.0);
            sum += power * sqrt(power) * shape * exp(-max(0.0, t - c.pulse.y) / 0.09);
        }
        return sum;
    }
    // 最近的葉節點：葉節點排成間距 16 的方格。
    inline float2 leafCentre(float2 p) { return 16 * floor(p / 16) + 8; }
    // x 葉節點的閃光、y 根節點的閃光。
    inline float2 clockFlash(constant Chip &c, constant GPUAudio &a) {
        float2 sum = 0;
        for (int i = 0; i < 6; i++) {
            float power = a.kicks[i].y, t = a.kicks[i].x;
            if (power <= 0) continue;
            power *= sqrt(power);
            sum += power * float2(t >= c.pulse.y ? exp(-(t - c.pulse.y) / 0.17) : 0, exp(-t / 0.14));
        }
        return sum;
    }

    // 兩種輸出共用：畫面（premultiplied）與光暈來源（只留自發光，前景仍會遮住後面的光）。
    struct Surface { float3 color; float3 light; float alpha; };
    inline float4 visible(Surface s) {
        float3 c = softClip(s.color + s.light);
        return float4(c, 1) * s.alpha;
    }
    inline float4 luminous(Surface s) { return float4(s.light, 1) * s.alpha; }
    """

    private static let blocks = """
    // MARK: 方塊（晶粒、巨集、pad）
    struct Block { float4 rect; float4 info; }; // info：底高、頂高、種類（0 晶粒、1 巨集、2 pad）、種子或色相
    struct BlockOut {
        float4 position [[position]];
        float3 p;
        float2 local;       // 面內座標：頂面是由左後角算起的位置，側面 y 是由頂面往下的深度
        float4 state [[flat]]; // 面（0 前、1 側、2 頂）、種類、種子、pad 閃光
        float4 pools [[flat]]; // 葉節點、根節點閃光
    };
    vertex BlockOut chip_block_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Block *blocks [[buffer(0)]],
                                      constant Chip &c [[buffer(1)]], constant GPUAudio &a [[buffer(2)]]) {
        const device Block &b = blocks[iid];
        uint face = vid / 6, k = vid % 6;
        float2 q = k == 0 ? float2(0, 0) : (k == 1 || k == 3) ? float2(1, 0) : (k == 2 || k == 5) ? float2(0, 1) : float2(1, 1);
        float low = b.info.x, high = b.info.y;
        float3 p; float2 local;
        if (face == 0) { p = float3(mix(b.rect.x, b.rect.z, q.x), b.rect.w, mix(high, low, q.y)); local = float2(p.x - b.rect.x, high - p.z); }
        else if (face == 1) {
            float x = c.forward.x > 0 ? b.rect.z : b.rect.x;
            p = float3(x, mix(b.rect.y, b.rect.w, q.x), mix(high, low, q.y)); local = float2(p.y - b.rect.y, high - p.z);
        } else { p = float3(mix(b.rect.xy, b.rect.zw, q), high); local = p.xy - b.rect.xy; }
        BlockOut out;
        out.p = p; out.local = local;
        out.position = project(p, c);
        float blink = 0;
        if (b.info.z > 1.5) {
            for (int i = 0; i < 6; i++) {
                if (a.snaps[i].y <= 0) continue;
                // 每一下點亮約三分之一的 pad，由亂數種子決定是哪幾顆。
                float pick = hash21(float2(b.info.w * 91.7, a.snaps[i].w * 57.3));
                blink += step(pick, 0.20 + 0.22 * a.snaps[i].y) * a.snaps[i].y * exp(-a.snaps[i].x / 0.075);
            }
        }
        out.state = float4(face, b.info.z, b.info.w, blink);
        out.pools = float4(clockFlash(c, a), 0, 0);
        return out;
    }

    constexpr sampler dieSampler(filter::linear, mip_filter::linear, max_anisotropy(8), address::clamp_to_edge);

    inline Surface blockSurface(BlockOut in, constant Chip &c, constant GPUAudio &a, const device float *bands, texture2d<float> die) {
        Surface s;
        s.alpha = 1; s.light = 0;
        float kind = in.state.y;
        float3 heatHue = palette3(a.color, saturate((in.p.x + 58) / 116));
        // 斜斜掃過的主光：左後方亮、右前方暗，平面才有材質感。
        float sheen = exp(-pow((in.p.x * 0.55 + in.p.y * 0.8 + 16) / 34, 2.0));
        if (kind > 1.5) {
            // pad：鋁墊，中間有探針留下的淺痕。
            float2 q = in.local;
            float mark = 1 - smoothstep(0.25, 0.75, length((q - float2(1.6, 1.4)) * float2(0.7, 1.2)));
            float shade = in.state.x < 1.5 ? 0.34 : 0.66 + 0.26 * sheen - 0.10 * mark;
            s.color = mix(c.tint.rgb, c.clock.rgb, 0.42) * shade * 0.62;
            s.light = mix(heatHue, c.clock.rgb, 0.35) * in.state.w * (in.state.x < 1.5 ? 0.35 : 0.95) * c.pulse.z;
            return s;
        }
        if (in.state.x < 1.5) {
            bool isDie = kind < 0.5;
            float depth = in.local.y;
            float lip = exp(-depth / (isDie ? 0.22 : 0.16));
            float3 base = mix(c.deep.rgb, c.tint.rgb, isDie ? 0.34 : 0.42);
            // 玻璃側面：頂緣一道亮線，往下透出一點底色。
            s.color = base * (isDie ? 0.55 + 0.5 * exp(-depth / 1.2) : 0.8) + c.tint.rgb * lip * 0.55;
            if (isDie) {
                s.light = heatHue * band(bands, in.p.x) * exp(-depth / 0.9) * 0.22;
                s.alpha = 0.94 * (1 - smoothstep(1.0, 3.2, depth));
            }
            return s;
        }
        float2 uv = float2(in.p.x / 160 + 0.5, in.p.y / 66 + 0.5);
        float4 t = die.sample(dieSampler, uv);
        float level = band(bands, in.p.x), away = saturate((26 - in.p.y) / 52);
        float body = kind > 0.5 ? 0.17 : 0.10;
        // 薄膜干涉：每個巨集反射的顏色略有不同。
        float3 film = mix(c.tint.rgb, palette3(a.color, kind > 0.5 ? in.state.z : 0.5) * 0.72, kind > 0.5 ? 0.62 : 0.25);
        s.color = mix(c.deep.rgb, film, body + 0.74 * t.r) * (0.50 + 0.70 * sheen) * ambient(c);
        s.color += mix(c.tint.rgb, c.clock.rgb, 0.3) * t.a * (0.20 + 0.30 * sheen) * ambient(c);
        float lit = heat(in.p.xy, level, t.g);
        float smooth_ = level * exp(-away * 2.6 / max(level, 0.12));
        s.light = heatHue * (lit * (0.05 + 2.5 * t.r * t.r + 0.18 * t.a) * (0.16 + 1.05 * t.g * t.g) * (0.35 + 0.65 * level) + smooth_ * 0.06);
        // 時脈到達：每個葉節點底下的正反器一起亮；根節點的光池在大鼓當下就亮。
        float2 leaf = leafCentre(in.p.xy);
        float2 off = in.p.xy - leaf;
        float inside = step(abs(leaf.x), 57.0) * step(abs(leaf.y), 25.0);
        float pool = exp(-dot(off, off) / 26.0) * inside;
        s.light += c.clock.rgb * in.pools.x * pool * (0.30 + 1.9 * t.b + 0.9 * t.r) * c.pulse.z;
        s.light += c.clock.rgb * in.pools.y * exp(-dot(in.p.xy, in.p.xy) / 80.0) * (0.24 + 1.0 * t.r) * c.pulse.z;
        s.alpha = 0.94;
        return s;
    }
    fragment float4 chip_block_fragment(BlockOut in [[stage_in]], constant Chip &c [[buffer(1)]], constant GPUAudio &a [[buffer(2)]],
                                        const device float *bands [[buffer(3)]], texture2d<float> die [[texture(0)]]) {
        return visible(blockSurface(in, c, a, bands, die));
    }
    fragment float4 chip_block_glow(BlockOut in [[stage_in]], constant Chip &c [[buffer(1)]], constant GPUAudio &a [[buffer(2)]],
                                    const device float *bands [[buffer(3)]], texture2d<float> die [[texture(0)]]) {
        // 熱圖面積大，全額進光暈會變成一片霧；pad 是小光源，保留全額。
        float4 light = luminous(blockSurface(in, c, a, bands, die));
        return in.state.y > 1.5 ? light : light * float4(float3(0.42), 1);
    }

    // MARK: 繞線搜尋的波前
    struct Wave { float4 rect; float4 info; }; // info：距離表起點、波前步數、亮度、總步數
    struct WaveOut { float4 position [[position]]; float2 cell; float4 rect [[flat]]; float4 info [[flat]]; };
    vertex WaveOut chip_wave_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Wave *waves [[buffer(0)]], constant Chip &c [[buffer(1)]]) {
        const device Wave &w = waves[iid];
        float2 q = float2(vid & 1, vid >> 1);
        WaveOut out;
        out.cell = q * w.rect.zw;
        out.position = project(float3(w.rect.xy + out.cell - 0.5, height(c, 3)), c);
        out.rect = w.rect; out.info = w.info;
        return out;
    }
    inline Surface waveSurface(WaveOut in, constant Chip &c, const device ushort *steps) {
        Surface s;
        int2 cell = clamp(int2(floor(in.cell)), int2(0), int2(in.rect.zw) - 1);
        float d = float(steps[uint(in.info.x) + uint(cell.y) * uint(in.rect.z) + uint(cell.x)]);
        float behind = in.info.y - d;
        float2 q = abs(fract(in.cell) - 0.5), px = fwidth(in.cell);
        // 每一格是一個小菱形；看不清楚時（縮圖、遠處）改成整格填滿。
        float glyph = saturate((0.40 - (q.x + q.y)) / max(px.x + px.y, 1e-3) * 1.4 + 0.5);
        glyph = mix(glyph, 0.42, smoothstep(0.35, 0.9, px.y));
        float crest = behind >= 0 ? exp(-behind / 2.6) : 0;
        float trail = behind >= 0 ? 0.26 * exp(-behind / 22.0) : 0;
        float power = d > 60000 ? 0 : (crest + trail) * in.info.z;
        // 已搜尋過的範圍壓暗成一張格點圖，波前才讀得清楚。
        float dot_ = saturate(power * glyph * 1.5), searched = d > 60000 || behind < 0 ? 0 : 0.46 * in.info.z * smoothstep(-0.5, 2.0, behind);
        s.alpha = max(dot_, searched);
        float share = dot_ / max(s.alpha, 1e-3);
        s.color = c.deep.rgb * 0.6 * (1 - share);
        s.light = mix(c.accent.rgb, c.clock.rgb, 0.30 * crest) * (0.95 + 0.6 * crest) * share;
        return s;
    }
    fragment float4 chip_wave_fragment(WaveOut in [[stage_in]], constant Chip &c [[buffer(1)]], const device ushort *steps [[buffer(4)]]) { return visible(waveSurface(in, c, steps)); }
    fragment float4 chip_wave_glow(WaveOut in [[stage_in]], constant Chip &c [[buffer(1)]], const device ushort *steps [[buffer(4)]]) { return luminous(waveSurface(in, c, steps)) * float4(0.6, 0.6, 0.6, 0.3); }

    // 視窗邊緣淡出：整張畫面乘上遮罩（混合模式是目的色 × 來源 alpha）。
    fragment float4 chip_fade(FullscreenOut in [[stage_in]], constant Chip &c [[buffer(1)]], constant GPUAudio &a [[buffer(2)]]) {
        float2 size = a.view.xy / a.view.z, p = in.uv * size;
        float side = smoothstep(0.0, c.fade.x, min(p.x, size.x - p.x));
        float ends = smoothstep(0.0, c.fade.y, min(p.y, size.y - p.y));
        return float4(0, 0, 0, side * ends);
    }
    """
}
