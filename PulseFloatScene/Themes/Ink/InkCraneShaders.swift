/// 鶴的 MSL。每隻三個 instance：遠側的翅膀、身體、近側的翅膀；翅膀是沿翼展彎曲的帶狀網格，身體是一個方塊裡的幾筆。
/// 單位是鶴的身長尺度（翼展一側約 1），頭朝 −x。
enum InkCraneShaders {
    static let source = """
    // MARK: 鶴
    struct InkCrane { float4 place, look; };
    struct InkCraneOut { float4 position [[position]]; float2 p; float4 look [[flat]]; float pixel [[flat]]; float part [[flat]]; };

    vertex InkCraneOut ink_crane_vertex(uint id [[vertex_id]], uint instance [[instance_id]], constant InkUniforms &u [[buffer(0)]], const device InkCrane *cranes [[buffer(1)]]) {
        InkCrane crane = cranes[instance / 3];
        float part = float(instance % 3);
        float size = crane.place.z * u.sheet.w;
        InkCraneOut out;
        float2 local;
        if (part > 0.5 && part < 1.5) {
            uint corner = min(id, 3u);
            local = float2(corner & 1, corner >> 1) * float2(2.1, 0.62) + float2(-1.05, -0.26);
            out.p = local;
        } else {
            // 翅膀：a 是抬起的角度，翅尖慢半拍；從側面略偏上看，近側的翅膀因此偏下、遠側偏上。
            float span = min(float(id >> 1) / 12.0, 1.0) * 1.03, across = float(id & 1) * 1.16 - 0.08, near = part > 1.5 ? 1.0 : -1.0;
            float raise = 0.36 + 0.92 * sin(crane.look.x), lag = -0.80 * cos(crane.look.x), a = raise + lag * span * 0.5;
            float lead = -0.07 - 0.13 * sin(PI * min(span * 1.05, 1.0)) + 0.34 * pow(span, 2.4) + (near > 0 ? 0.0 : -0.07);
            float chord = mix(0.40, 0.33, span) * (1 - 0.74 * smoothstep(0.70, 1.03, span));
            local = float2(lead + chord * across, -0.045 - 0.98 * span * sin(a) + near * 0.30 * span * cos(a) + across * chord * 0.16);
            out.p = float2(span, across);
        }
        float c = cos(crane.place.w), n = sin(crane.place.w);
        // 頭朝左：仰角為負時頭往上。
        float2 turned = float2(c * local.x + n * local.y, c * local.y - n * local.x);
        float2 at = u.sheet.xy + crane.place.xy * u.sheet.zw + turned * size;
        out.position = float4(at / u.view.xy * float2(2, -2) + float2(-1, 1), 0, 1);
        out.look = crane.look;
        // 飛不出畫紙：靠近上緣就淡掉。
        out.look.y *= smoothstep(0.0, 0.05, (at.y - u.sheet.y) / u.sheet.w);
        out.pixel = 1 / max(size, 0.5);
        out.part = part;
        return out;
    }

    // 粗細沿途改變的一筆。
    inline float ink_line(float2 p, float2 a, float2 b, float from, float to) {
        float2 pa = p - a, ba = b - a;
        float h = saturate(dot(pa, ba) / dot(ba, ba));
        return length(pa - ba * h) - mix(from, to, h);
    }

    fragment float4 ink_crane_fragment(InkCraneOut in [[stage_in]], constant InkUniforms &u [[buffer(0)]], texture2d<float> noise [[texture(2)]]) {
        bool indigo = u.clock.w > 0.5;
        // 宣紙：留白的身體、墨色的飛羽；瓷青紙：淡金的身體、深色的飛羽用泥金勾邊。
        float3 white = indigo ? mix(u.disc.rgb, float3(1), 0.25) : float3(0.985, 0.975, 0.945), ink = u.ink.rgb;
        float3 dark = indigo ? u.paper.rgb * 0.42 : ink, line = ink;
        float cover, black = 0, stroke = 0, red = 0;
        if (in.part > 0.5 && in.part < 1.5) {
            float2 p = in.p;
            float soft = max(in.pixel * 0.8, 0.004);
            float trunk = smin(ink_line(p, float2(-0.17, 0.0), float2(0.06, 0.005), 0.088, 0.078), ink_line(p, float2(0.04, 0.0), float2(0.34, 0.03), 0.078, 0.022), 0.05);
            // 頸子微微下彎，再抬起頭。
            float neck = min(ink_line(p, float2(-0.20, 0.0), float2(-0.42, 0.022), 0.056, 0.032), ink_line(p, float2(-0.42, 0.022), float2(-0.66, -0.030), 0.032, 0.026));
            float head = length((p - float2(-0.685, -0.036)) * float2(0.8, 1)) - 0.036;
            float beak = ink_line(p, float2(-0.71, -0.034), float2(-0.88, -0.018), 0.017, 0.003);
            float legs = min(ink_line(p, float2(0.30, 0.03), float2(0.86, 0.075), 0.013, 0.008), ink_line(p, float2(0.30, 0.035), float2(0.84, 0.110), 0.012, 0.007));
            float plume = ink_line(p, float2(0.22, 0.015), float2(0.46, 0.065), 0.050, 0.008);
            float shape = min(min(smin(trunk, neck, 0.04), min(head, beak)), min(legs, plume));
            cover = smoothstep(soft, -soft, shape - 0.35 * in.pixel);
            black = max(smoothstep(soft, -soft, plume), smoothstep(soft, -soft, min(beak, legs)));
            black = max(black, smoothstep(-0.30, -0.44, p.x) * smoothstep(-0.665, -0.60, p.x));
            stroke = smoothstep(-0.020 - in.pixel, 0.0, shape) * 0.75;
            red = smoothstep(soft, -soft, length((p - float2(-0.695, -0.062)) * float2(0.7, 1)) - 0.022);
        } else {
            float span = in.p.x, across = in.p.y;
            float2 rate = float2(fwidth(span), fwidth(across)) + 1e-4;
            // 飛羽一根根斜著往翅尖排，外緣是一片片圓弧；翅尖的初級飛羽分開成指狀。
            float row = span * 12.5 - across * 1.6, f = abs(fract(row) - 0.5) * 2;
            float finger = smoothstep(0.72, 0.95, span), edge = 1.0 - 0.13 * f * f - 0.10 * finger * f;
            float tip = 1.0 - 0.10 * pow(abs(fract(across * 3.5) - 0.5) * 2, 2.0);
            cover = smoothstep(rate.y, -rate.y, across - edge) * smoothstep(-rate.y, rate.y, across) * smoothstep(rate.x, -rate.x, span - tip) * smoothstep(-0.02, 0.01, span);
            float brush = noise.sample(inkTiled, float2(span * 0.18 + in.look.w, across * 0.55), level(1)).g;
            // 丹頂鶴飛起來，黑的是次級飛羽（翅膀內側的後緣），翅尖是白的。
            black = smoothstep(0.50, 0.62, across + (brush - 0.5) * 0.5) * (1 - smoothstep(0.58, 0.72, span));
            float quill = smoothstep(0.80 - 0.10 * rate.x * 12.5, 1.0, f) * smoothstep(0.38, 0.62, across + 0.35 * finger);
            float rim = max(smoothstep(0.11, 0.02, across), smoothstep(edge - 0.10, edge - 0.02, across));
            stroke = max(quill * 0.70, rim * 0.80) * (0.65 + 0.7 * brush);
            // 遠側的翅膀退後一點。
            if (in.part < 0.5) { white = mix(white, indigo ? u.mist.rgb : u.paper.rgb * 0.86, 0.42); }
        }
        // 縮得很小的時候線會糊成一片：少畫一些線。
        float fine = 1 - 0.55 * smoothstep(0.02, 0.09, in.pixel);
        float3 c = mix(white, dark, saturate(black));
        c = mix(c, line, saturate(stroke) * fine * (indigo && black < 0.5 ? 0.75 : 1.0));
        c = mix(c, float3(0.80, 0.16, 0.11), red);
        // 剛從濕墨裡出來時整隻都是墨，飛起來才顯出黑白。
        c = mix(c, ink, in.look.z);
        float a = cover * in.look.y * 0.965;
        return float4(c * a, a);
    }
    """
}
