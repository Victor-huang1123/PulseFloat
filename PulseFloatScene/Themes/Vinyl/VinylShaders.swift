/// 黑膠唱機的 MSL（自動接在 `GPUShaders.common` 後面）：每幀重畫會動的東西（唱片、唱臂、指針、燈管），
/// 疊在 `VinylBake` 預先算好的唱機上。
enum VinylShaders {
    static let source = GPUShader(VinylGeometry.source + VinylBake.source + parts + scene + touch)

    /// 唱片、VU 表與燈管。顏色都是線性、premultiplied。
    private static let parts = """
    struct VUniforms {
        float4 view;      // 寬、高（pt）、每 pt 像素數、每 pt 的世界單位
        float4 disc;      // 唱片往左滑出的距離、抬起的高度、不透明度、轉角
        float4 stylus;    // 唱針尖的位置、細節（0 低、1 中、2 高）
        float4 needles;   // 左右指針 0…1、左右紅燈 0…1
        float4 lamps;     // 錶燈、燈絲、管內輝光、頻閃燈圈
        float4 label;     // 圓標：0 封面、1 App 圖示、2 印刷；圖片邊長 px、縮圖（1）、溝槽的整體亮度
        float4 meter, glow, strobe, paper;   // 錶燈、輝光、頻閃點、圖示底紙的顏色（線性）
        float4 low, mid, high;               // 頻段顏色（線性）
        float4 bands[8];  // 32 個頻段 0…1，低頻在前
        float4 drop;      // 張力、轉動殘影（弧度）、暴衝 0…1（見 `VinylDrop`）
    };

    inline float v_band(constant VUniforms &u, float x) {
        x = clamp(x, 0.0, 1.0) * 31.0;
        int i = int(x), j = min(31, i + 1);
        return mix(u.bands[i / 4][i % 4], u.bands[j / 4][j % 4], smoothstep(0.2, 0.8, x - float(i)));
    }
    inline float3 v_tone(constant VUniforms &u, float x) { return x < 0.5 ? mix(u.low.rgb, u.mid.rgb, x * 2) : mix(u.mid.rgb, u.high.rgb, x * 2 - 1); }

    \(VinylDrop.source)

    // DROP 是張力與爆點專用的版本；平常的版本編譯出來和沒有大場面時完全相同。
    template <bool DROP> float3 v_label(float2 q, float r, float foot, constant VUniforms &u, texture2d<float> art) {
        float c = cos(u.disc.w), s = sin(u.disc.w);
        float2 uv = float2(c * q.x + s * q.y, -s * q.x + c * q.y) / V_LABEL_R;
        bool icon = u.label.x > 0.5 && u.label.x < 1.5;
        float span = icon ? 1.5 : 1.0;
        float lod = log2(max(1.0, u.label.y * foot * span / (2.0 * V_LABEL_R))) - 0.35;
        float4 t = art.sample(mipClamp, uv * 0.5 * span + 0.5, level(max(0.0, lod)));
        if (DROP && u.drop.y > 0.01) {
            for (int i = 1; i < 8; i++) {
                float a = u.drop.y * float(i) / 7.0, c1 = cos(a), s1 = sin(a);
                t += art.sample(mipClamp, float2(c1 * uv.x - s1 * uv.y, s1 * uv.x + c1 * uv.y) * 0.5 * span + 0.5, level(max(0.0, lod)));
            }
            t /= 8.0;
        }
        float3 image = toLinear(saturate(t.rgb / max(t.a, 1e-3)));
        float3 col = icon ? mix(u.paper.rgb * (0.92 + 0.08 * step(0.93, length(uv))), image, t.a) : image;
        // 紙標的壓邊與一圈細線。
        col *= 1.0 - 0.55 * smoothstep(1.4, 0.0, abs(r - V_LABEL_R + 0.6)) - 0.16 * smoothstep(0.7, 0.0, abs(r - V_LABEL_R * 0.36));
        return col;
    }

    // q：相對唱片中心的水平位置；V 指向鏡頭。
    template <bool DROP> float3 v_record(float2 q, float r, float foot, float3 p, float3 V, constant VUniforms &u, constant GPUAudio &audio, texture2d<float> art) {
        float3 N = float3(0, 1, 0), key = normalize(V_KEY_POS - p);
        float phase = u.disc.w;
        if (r < V_LABEL_R) {
            float3 paper = v_label<DROP>(q, r, foot, u, art);
            float3 H = normalize(key + V);
            float3 lit = paper * (0.30 + 0.86 * saturate(key.y)) + 0.05 * pow(saturate(dot(N, H)), 40.0);
            if (DROP) lit += v_charge(q, r, 0.0, 0.0, u, audio) + paper * v_wash(r, 14.0, u, audio) * 0.8;
            return lit;
        }
        float detail = u.stylus.w;
        float2 e = q / max(r, 1e-3);
        float3 T = float3(-e.y, 0, e.x);
        float across = saturate((r - V_GROOVE_IN) / (V_GROOVE_OUT - V_GROOVE_IN));
        float groove = smoothstep(V_GROOVE_IN - 0.9, V_GROOVE_IN + 0.4, r) * smoothstep(V_GROOVE_OUT + 0.9, V_GROOVE_OUT - 0.4, r);
        // 曲目之間的空白溝。
        float gap = smoothstep(1.0 + foot * 0.5, 0.1, abs(r - 52.5)) + smoothstep(1.0 + foot * 0.5, 0.1, abs(r - 66.5));
        groove *= 1.0 - 0.75 * saturate(gap);
        float level = v_band(u, 1.0 - across) * groove;
        // 音溝細紋：半徑方向的不規則亮度，跟著唱片轉；細到超過像素時自動淡掉。
        float spin = atan2(q.y, q.x) - phase;
        float2 turn = float2(cos(spin), sin(spin));
        float coarse = vnoise(float2(r * 0.9, 4.0)), fine = vnoise(float2(r * 2.3, 11.0 + turn.x * 1.2)) , hair = vnoise(float2(r * 5.5, 2.0 + turn.y * 2.0));
        float lines = 0.60 + 0.44 * coarse + 0.55 * (fine - 0.5) * smoothstep(1.3, 0.5, foot) + 0.5 * (hair - 0.5) * smoothstep(0.62, 0.25, foot);
        // 大鼓：一圈波紋從圓標往外跑過音溝。
        float ripple = 0, crest = 0;
        for (int i = 0; i < 6; i++) {
            float4 k = audio.kicks[i];
            float t = k.x / 0.62;
            if (k.y <= 0 || t >= 1) continue;
            float at = mix(V_LABEL_R + 3.0, V_DISC_R + 6.0, 1.0 - (1.0 - t) * (1.0 - t)), w = 3.0 + 3.5 * t, d = (r - at) / w;
            float g = exp(-d * d) * k.y * k.y * (1.0 - t);
            crest += g; ripple += g * d;
        }
        float power = audio.clock.w;
        crest *= min(1.3, power); ripple *= power;
        // 兩側溝壁讓高光攤成對稱的兩片扇形；聲音越大、溝壁越斜，扇形越寬。
        float3 H = normalize(key + V);
        float wobble = 0.018 * sin(spin + 0.6) + 0.010 * sin(2.0 * spin + r * 0.05);
        float th = dot(T, H) + wobble * groove + ripple * 0.10;
        float loud = smoothstep(0.12, 1.0, level), open = 0.045 + 0.19 * loud * loud;
        float core = exp(-th * th / (2.0 * 0.062 * 0.062)), fan = exp(-th * th / (2.0 * open * open));
        float soft = exp(-th * th / (2.0 * 0.30 * 0.30));
        float3 tone = v_tone(u, 1.0 - across), warm = float3(1.0, 0.95, 0.87);
        float3 col = float3(0.0052, 0.0050, 0.0054) * (0.7 + 0.6 * lines);
        col += warm * (groove * lines * (0.36 * core + 0.030 * soft));
        col += tone * (groove * lines * fan * loud * (0.35 + 0.65 * loud) * u.label.w);
        // 靜止時扇形邊緣仍有一點配色的虹彩。
        col += tone * (groove * lines * 0.045 * exp(-pow((abs(th) - 0.13) / 0.06, 2.0)));
        // 真空管從右後方照進音溝：另一對扇形，跟著大鼓亮。
        for (int k = 0; k < 2; k++) {
            float3 l = v_tube(k) + float3(0, 10, 0) - p;
            float d2 = dot(l, l);
            float a = dot(T, normalize(normalize(l) + V)) - wobble * groove + ripple * 0.12;
            float lit = groove * lines * (0.60 * exp(-a * a / (2.0 * 0.075 * 0.075)) + 0.02) / (1.0 + d2 / 14000.0);
            col += lit * (u.glow.rgb * u.lamps.z * 1.15 + float3(1.0, 0.36, 0.09) * u.lamps.y * 0.16);
        }
        col += tone * crest * groove * lines * (0.16 + 1.25 * soft);
        // hi-hat：音溝裡的灰塵與刻痕閃一下。
        if (detail > 0.5 && audio.beat.w > 0) {
            float2 cell = float2(floor(r * 0.62), floor((spin + PI) * r * 0.62));
            float h = hash21(cell + floor(audio.clock.x * 24.0) * 7.3);
            float2 local = float2(fract(r * 0.62), fract((spin + PI) * r * 0.62)) - 0.5;
            float dot_ = smoothstep(0.36, 0.05, length(local));
            col += (warm * 0.5 + tone) * dot_ * step(0.93, h) * (0.12 + soft) * audio.beat.w * power * groove * 0.9;
        }
        if (DROP) col = col * v_house(u) + v_charge(q, r, groove, lines, u, audio) + v_wash(r, 2.5, u, audio) * groove * (0.15 + 0.8 * lines);
        // 死蠟、引入圈與盤面的鏡面反射。
        float smooth_ = 1.0 - groove;
        float3 R = reflect(-V, normalize(N + float3(e.x, 0, e.y) * (0.05 * smooth_)));
        float fresnel = 0.04 + 0.5 * pow(1.0 - saturate(V.y), 5.0);
        col += v_env(R) * fresnel * (0.16 + 0.5 * smooth_);
        // 外緣的珠邊接住主燈。
        float bead = smoothstep(1.3, 0.0, abs(r - V_DISC_R + 1.1));
        col += warm * bead * (0.02 + 0.40 * pow(saturate(dot(float3(e.x, 0, e.y), normalize(float3(key.x, 0, key.z)))), 3.0));
        return col;
    }

    // 指針式音量表：背光紙、印刷刻度、指針與它的影子。f 是面板座標（pt），k 是左右。
    float3 v_meter(float2 f, int k, float foot, constant VUniforms &u, texture2d<float> print) {
        float2 half_ = V_METER_HALF;
        float2 uv = float2(f.x / half_.x, -f.y / half_.y) * 0.5 + 0.5;
        float lod = max(0.0, log2(max(1.0, float(print.get_width()) * 0.5 * foot / (2.0 * half_.x))) - 0.3);
        float4 ink = print.sample(mipClamp, float2((uv.x + float(k)) * 0.5, uv.y), level(lod));
        // 兩顆燈泡藏在錶面上緣的左右。
        float bulbs = exp(-pow(length((f - float2(-15, 15)) / float2(20, 21)), 2.0)) + exp(-pow(length((f - float2(15, 15)) / float2(20, 21)), 2.0));
        float light = u.lamps.x * (0.34 + 0.78 * bulbs);
        float3 paper = mix(u.meter.rgb, float3(1.0, 0.93, 0.80), 0.10) * light + float3(0.035, 0.033, 0.030);
        float3 col = paper * (1.0 - ink.a) + toLinear(saturate(ink.rgb / max(ink.a, 1e-3))) * ink.a * (0.10 + light);
        // 指針：支點在錶面下方。
        float swing = k == 0 ? u.needles.x : u.needles.y;
        float a = (swing - 0.5) * 1.24;
        float2 pivot = float2(0, -29.0), dir = float2(sin(a), cos(a));
        float2 shift = float2(1.6, -1.8);
        float shadow = sdSegment(f - shift, pivot, pivot + dir * 44.0);
        col *= 1.0 - 0.42 * smoothstep(1.7, 0.2, shadow);
        float needle = sdSegment(f, pivot, pivot + dir * 44.5);
        col = mix(col, float3(0.014, 0.012, 0.012), smoothstep(0.5 + foot * 0.5, 0.5 - foot * 0.5, needle));
        float hub = length(f - pivot) - 11.5;
        col = mix(col, float3(0.012), smoothstep(foot * 0.6, -foot * 0.6, hub));
        // 紅燈
        float red = k == 0 ? u.needles.z : u.needles.w;
        float lamp = length(f - float2(24.6, -16.6));
        col = mix(col, float3(0.10, 0.012, 0.008) + float3(1.7, 0.10, 0.05) * red, smoothstep(1.7 + foot * 0.5, 1.7 - foot * 0.5, lamp));
        col += float3(0.9, 0.05, 0.02) * red * 0.6 * exp(-lamp * lamp / 14.0);
        // 錶框內緣的陰影與玻璃上的一道斜光。
        float inside = -sdBox(f, half_, 3.0);
        col *= smoothstep(-0.6, 3.6, min(inside, min(f.x + half_.x, half_.y - f.y) * 0.62));
        float glare = smoothstep(0.0, 0.6, f.y * 0.9 - f.x * 0.55 - 6.0) * smoothstep(23.0, 13.0, f.y * 0.9 - f.x * 0.55);
        return col + float3(0.050, 0.052, 0.056) * glare;
    }

    // 燈管：燈絲與管內的輝光（加法光，線性）。
    float3 v_glow_tube(VRay ray, int k, constant VUniforms &u, constant GPUAudio &audio) {
        float2 q = v_axis(ray, v_tube(k).xz);
        float R = v_glass(q.y);
        if (q.y < V_TUBE_LOW || q.y > V_TUBE_TOP || abs(q.x) > R) return 0;
        float s = q.x / R, thick = sqrt(max(0.0, 1.0 - s * s));
        float body = smoothstep(V_TUBE_LOW, V_TUBE_LOW + 8, q.y) * smoothstep(V_TUBE_TOP - 2, V_TUBE_TOP - 22, q.y);
        float churn = 0.82 + 0.36 * vnoise(float2(q.x * 0.25 + float(k) * 7.0, q.y * 0.16 - audio.clock.x * 1.3));
        // 輝光被電極擋在兩側，前方只有薄薄一層。
        float sides = smoothstep(3.4, 7.6, abs(q.x));
        float gas = body * thick * churn * (0.16 + 1.05 * sides);
        float3 c = u.glow.rgb * gas * u.lamps.z * 0.95;
        float heat = exp(-pow((abs(q.x) - 0.0) / 0.75, 2.0)) * smoothstep(18.0, 20.5, q.y) * smoothstep(41.0, 38.5, q.y);
        float ends = exp(-pow(q.x / 5.4, 2.0)) * (exp(-pow((q.y - 43.8) / 1.3, 2.0)) + 0.9 * exp(-pow((q.y - 15.0) / 1.3, 2.0)));
        c += float3(1.0, 0.40, 0.10) * u.lamps.y * (1.25 * heat + 0.95 * ends + 0.12 * body * thick);
        return c;
    }
    """
}
