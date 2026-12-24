/// 一盞紙天燈：四面紙糊的袋子，由下面的火照亮。每盞是一個矩形，形狀、轉動與紙的明暗都在像素裡解析計算。
enum LanternPaperShaders {
    static let source = """
    struct LanternOut {
        float4 position [[position]];
        float2 p;                      // 燈自己的座標：y 由竹圈 0 到燈頂 1，x 同單位
        float4 look [[flat]];
        float4 air [[flat]];
        float2 grain [[flat]];         // 一個像素、失焦半徑（燈高 = 1）
    };

    LanternOut lantern_place(LanternLight l, uint vid, constant LanternFrame &f) {
        LanternOut out;
        float2 corner = float2(float(vid & 1), float(vid >> 1));
        // 小於兩個像素的燈保持兩個像素大、改用不透明度變小，才不會閃爍。
        float smallest = f.view.w * 2.6, size = max(abs(l.place.z), smallest), upright = l.place.z < 0 ? -1.0 : 1.0;   // 負的燈高是倒影
        float shrink = abs(l.place.z) / size;
        float margin = 0.03 + (l.air.y + f.view.w) / size;
        float2 p = float2(mix(-0.44 - margin, 0.44 + margin, corner.x), mix(-0.17 - margin, 1.02 + margin, corner.y));
        float c = cos(l.place.w), s = sin(l.place.w);
        float2 at = l.place.xy + float2(p.x * c + p.y * s, p.x * s - p.y * c * upright) * size;
        out.position = float4(l.air.x > 0.002 ? lantern_clip(at, f) : float2(-9), 0, 1);
        out.p = p;
        out.look = l.look;
        out.air = float4(l.air.x * min(1.0, shrink * sqrt(shrink)), l.air.yzw);
        out.grain = float2(f.view.w, l.air.y) / size;
        return out;
    }

    // 紙袋的半寬：下窄上寬，頂端收成圓拱。
    inline float lantern_width(float v) {
        float body = mix(0.225, 0.395, smoothstep(-0.25, 0.80, v));
        float c = saturate((v - 0.66) / 0.34);
        return body * sqrt(max(0.0, 1.0 - c * c * sqrt(c)));
    }
    // 內部的光落在紙上：離火越近越亮，再加上紙袋裡來回反射的底光。
    inline float lantern_light(float w, float v) {
        float d = w * w + (v - 0.13) * (v - 0.13);
        return 0.19 + 0.108 / (d + 0.03);
    }
    inline float3 lantern_hue(float3 paper) { return paper / max(paper.r, max(paper.g, paper.b)); }
    // 紙色；小數部分是往金黃色靠多少（燈海聚成月亮時整片變成同一種暖色）。
    inline float3 lantern_dye(float index, constant LanternFrame &f) {
        return mix(f.paper[int(index) % 6].rgb, mix(f.paper[1].rgb, f.flame.rgb, 0.65), saturate(fract(index) * 1.02));
    }
    // 亮度換成顏色：弱的時候是炭火的暗紅，強的時候紙色被火焰燒成金黃。
    inline float3 lantern_tone(float3 paper, float3 flame, float light) {
        light = light > 0.85 ? 0.85 + 0.45 * (1.0 - exp((0.85 - light) / 0.45)) : light;
        float3 low = paper * mix(float3(1.0, 0.30, 0.16), float3(1), saturate(light * 2.2));
        // 越亮越留住紙自己的顏色：藍紙燒旺了是亮藍，不是白。
        float own = mix(0.25, 0.04, saturate((light - 0.85) * 3.0));
        return softClip(low * min(light, 1.0) + flame * mix(lantern_hue(paper), float3(1), own) * max(0.0, light - 0.50) * 0.62);
    }

    // 夜裡的空氣透視：燈變暗、蒙上一層被附近的光染過的霧，但不發白。
    inline float3 lantern_distance(float3 c, float3 around, float fog, constant LanternFrame &f) {
        return c * (1.0 - 0.55 * fog) + (f.haze.rgb * 0.16 + around * 0.22) * fog;
    }
    // 遠燈：看得出形狀與下亮上暗就夠了。
    inline float4 lantern_far(float2 p, float fire, float3 paper, float3 flame, float soft) {
        float w = lantern_width(p.y);
        float a = smoothstep(soft, -soft, abs(p.x) - w) * smoothstep(-soft, soft, p.y + 0.02) * smoothstep(soft, -soft, p.y - 1.0);
        float light = fire * lantern_light(0.30, p.y) * (1.0 - 0.9 * p.x * p.x);
        return float4(lantern_tone(paper, flame, light * 1.15), a);
    }

    fragment float4 lantern_paper(LanternOut in [[stage_in]], constant LanternFrame &f [[buffer(0)]],
                                  texture2d<float> glyphs [[texture(0)]], texture2d<float> glow [[texture(1)]]) {
        float3 tint = lantern_dye(in.look.w, f), flame = f.flame.rgb;
        float fire = in.look.y, soft = max(in.grain.x * 0.75, in.grain.y);
        float2 p = in.p;
        float3 around = glow.sample(linearClamp, in.position.xy / f.view.xy).rgb;
        if (in.grain.x > 0.052) {
            float4 c = lantern_far(p, fire, tint, flame, max(soft, 0.05));
            c.rgb = lantern_distance(c.rgb, around, in.air.z, f);
            return float4(c.rgb, 1) * (c.a * in.air.x);
        }
        float tilt = in.air.w, turn = in.look.x;
        // 近圓的方袋：四個角的接縫略微外凸。
        float square = 1.0 - 0.055 * cos(4.0 * turn);
        float w = lantern_width(p.y) * square;
        float sine = clamp(p.x / max(w, 1e-3), -1.0, 1.0), facing = sqrt(1.0 - sine * sine);
        // 由下往上看：水平的圈在正面往上彎。
        float v = p.y - tilt * w * facing;
        w = lantern_width(v) * square;
        float e = 0.02, slope = (lantern_width(p.y + e) - lantern_width(p.y - e)) / (2.0 * e) * square;
        float edge = (abs(p.x) - lantern_width(p.y) * square) / sqrt(1.0 + min(slope * slope, 60.0));
        float bag = smoothstep(soft, -soft, edge) * smoothstep(-soft, soft, v) * smoothstep(soft, -soft, p.y - 1.0);

        float azimuth = asin(clamp(p.x / max(w, 1e-3), -1.0, 1.0)) + turn;
        float panel = azimuth / (PI * 0.5) + 0.5, u = fract(panel), side = floor(panel);
        float light = fire * lantern_light(w, v);
        // 火焰本身隔著紙是一團模糊的亮。
        float2 blaze = float2(p.x / 0.15, (p.y - 0.10 - 0.03 * fire) / 0.13);
        light += fire * 0.85 * exp(-dot(blaze, blaze));
        light *= 0.70 + 0.30 * facing;
        // 快熄的火：隔著紙只剩一點炭紅。
        float ember = saturate(1.0 - fire * 3.2) * exp(-1.6 * dot(blaze, blaze));
        float glyph = 0;
        if (f.camera.z > 0.5) {
            // 接縫是兩層紙，光透得少；中線與橫向是收摺留下的折痕。
            float seam = min(u, 1.0 - u), px = in.grain.x / max(0.05, w * facing * 1.57);
            light *= 1.0 - 0.36 * smoothstep(0.030 + px, 0.012, seam);
            float fold = abs(u - 0.5), rows = abs(fract(v * 3.0 + 0.12) - 0.5) / 3.0;
            float blur = soft + 0.006;
            light *= 1.0 + 0.12 * smoothstep(blur * 2.0, 0.0, abs(fold - 0.004)) - 0.13 * smoothstep(blur * 2.0, 0.0, abs(rows - 0.012));
            float2 at = float2((u + side * 1.7 + fmod(in.look.z, 100.0)) * 5.0, v * 6.0 + in.look.w);
            // 大片的皺，加上由頂往下繃的細紋。
            float crease = vnoise(at) - 0.5, taut = vnoise(at * float2(5.5, 0.7) + 7.0) + 0.6 * vnoise(at * float2(12.0, 1.6)) - 0.8;
            light *= 1.0 + 0.32 * crease + 0.20 * taut * smoothstep(0.02, 0.0, in.grain.y) * smoothstep(0.05, 0.01, in.grain.x);
            // 頂上被煙燻過，竹圈附近糊了一圈加強的紙。
            light *= 1.0 - 0.22 * smoothstep(0.72, 1.0, v) * (0.5 + vnoise(at * 0.7 + 3.0));
            light *= 1.0 - 0.34 * smoothstep(0.045 + soft, 0.030, v);
        }
        // 四面都寫同一個字：四分之一圈轉回同一個樣子。墨吃掉光，字的周圍反而顯得更亮。
        float2 cell = float2((u - 0.5) / 0.74 + 0.5, (0.80 - v) / 0.56);
        if (all(cell > 0.0) && all(cell < 1.0)) {
            float slot = fmod(in.look.z, 100.0);
            float2 uv = (float2(fmod(slot, 4.0), floor(slot / 4.0)) + clamp(cell, 0.02, 0.98)) / float2(4, 3);
            float lod = log2(max(1.0, 256.0 / 0.56 * soft * 1.1));
            float ink = glyphs.sample(mipClamp, uv, level(lod)).r, halo = glyphs.sample(mipClamp, uv, level(lod + 3.0)).r;
            glyph = ink;
            light *= 1.0 + 0.30 * halo * (1.0 - ink);
        }
        float3 c = lantern_tone(tint, flame, light);
        c = mix(c, c * float3(0.15, 0.08, 0.06), glyph * 0.96);
        c += tint * (0.035 + around * 0.10) * (1.0 - glyph) + float3(0.95, 0.20, 0.05) * ember * 0.85 * saturate(fire * 9.0);

        // 竹圈的開口：看得見裡面發亮的紙、十字的鐵絲與中央燒著的油紙。
        float ring = lantern_width(0.0) * square;
        float2 mouth = float2(p.x / ring, p.y / max(tilt * ring, 1e-3));
        float rim = length(mouth), wide = soft / max(0.02, tilt * ring);
        float open = smoothstep(1.0 + wide, 1.0 - wide, rim) * (1.0 - smoothstep(-soft, soft, v));
        float3 inner = lantern_tone(tint, flame, fire * (0.95 - 0.35 * mouth.y));
        float wire = min(abs(mouth.x - mouth.y * 0.4), abs(mouth.x + mouth.y * 1.9));
        inner *= 1.0 - 0.55 * smoothstep(0.07 + wide * 0.5, 0.02, wire);
        inner = mix(inner, flame * 1.05, saturate(fire * 1.4) * smoothstep(0.50, 0.10, length(float2(mouth.x * 1.3, mouth.y * 0.7 - 0.1))));
        float hoop = smoothstep(0.012 + soft, 0.004, abs(rim - 1.0) * tilt * ring) * step(p.y, tilt * ring);
        inner = mix(inner, tint * (0.10 + 0.20 * fire), hoop * 0.8);
        // 燃燒的油紙垂在圈下，火舌往上舔。
        float lick = 0.050 * min(1.35, fire * 1.5), fy = (p.y + 0.052) / max(lick * 3.6, 1e-3);
        float tongue = smoothstep(soft + 0.3 * lick, 0.0, abs(p.x) - lick * sqrt(saturate(fy)) * saturate(1.25 - fy)) * step(0.0, fy) * step(fy, 1.25);
        float pad = smoothstep(soft, -soft, sdBox(p + float2(0, 0.056), float2(0.050, 0.013), 0.006));

        float a = saturate(bag + open);
        c = mix(inner, c, bag / max(a, 1e-4));
        float below = max(pad, tongue) * (1.0 - bag);
        float3 burn = mix(float3(0.16, 0.07, 0.04) + flame * float3(1.0, 0.45, 0.25) * saturate(fire) * 0.75, flame * 1.08, tongue);
        c = mix(c, burn, below);
        a = max(a, below);
        c = lantern_distance(c, around, in.air.z, f);
        return float4(saturate(c), 1) * (a * in.air.x);
    }

    // 光暈的來源：只要大略的形狀與亮度。
    fragment float4 lantern_glow(LanternOut in [[stage_in]], constant LanternFrame &f [[buffer(0)]]) {
        float3 tint = lantern_dye(in.look.w, f);
        float4 c = lantern_far(in.p, in.look.y, tint, f.flame.rgb, max(0.10, in.grain.x));
        c.rgb += float3(1.0, 0.18, 0.04) * saturate(1.0 - in.look.y * 3.2) * saturate(in.look.y * 9.0) * smoothstep(0.35, 0.0, length(in.p - float2(0, 0.10))) * 2.2;
        float strength = c.a * in.air.x * (1.0 - 0.6 * in.air.z) * saturate(in.look.y * 1.5);
        // 燈海一次上千盞（字的編號加 100 作記號），光暈要照數量調低才不會整片過曝。
        strength *= in.look.z >= 100.0 ? f.moon.w : 1.0;
        // 帶著 alpha：近的燈擋住後面的光，疊在一起時才不會越加越白。
        return float4(c.rgb * strength * (0.45 + 0.55 * in.look.y), c.a * in.air.x);
    }
    """
}
