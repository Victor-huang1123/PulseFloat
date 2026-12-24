/// 合成：夜空的光害與硝煙、煙火、天際線，以及拉長的水面倒影。
enum CityCompositeShader {
    static let source = """
    // 亮部（煙火與窗光）縮到半解析度：光暈與倒影都從這裡取樣。
    template <bool staged> inline float4 lights_color(FullscreenOut in, texture2d<float> sparks, texture2d<float> city, constant CityView &view) {
        float4 c = city.sample(linearClamp, in.uv);
        float4 fire = sparks.sample(linearClamp, in.uv);
        float3 s = fire.rgb;
        float m = max(c.r, max(c.g, c.b));
        float3 windows = c.rgb * smoothstep(0.24, 0.62, m);
        float hidden = c.a;
        if (staged) hidden *= 1 - saturate(fire.a / max(1e-3, max(s.r, max(s.g, s.b))));
        return float4(min(s, 6.0) * (1 - hidden) + windows, c.a);
    }

    fragment float4 city_lights(FullscreenOut in [[stage_in]], texture2d<float> sparks [[texture(0)]], texture2d<float> city [[texture(1)]],
                                constant CityView &view [[buffer(0)]]) { return lights_color<false>(in, sparks, city, view); }
    fragment float4 city_lights_staged(FullscreenOut in [[stage_in]], texture2d<float> sparks [[texture(0)]], texture2d<float> city [[texture(1)]],
                                       constant CityView &view [[buffer(0)]]) { return lights_color<true>(in, sparks, city, view); }

    // 有色的光：整體壓到 1 以下並保留色相；alpha 等於最亮的通道，淺色桌布上仍是顏色而不是白洞。
    inline float4 city_light(float3 c) {
        float m = max(c.r, max(c.g, c.b));
        if (m < 1e-5) return 0;
        float t = 1 - exp(-m * 1.6);
        float3 hue = mix(c / m, float3(1), 0.28 * smoothstep(1.4, 5.0, m));
        return float4(hue * t, t);
    }

    template <bool staged> inline float4 composite_color(FullscreenOut in, texture2d<float> sparks, texture2d<float> city, texture2d<float> lights,
                                                         texture2d<float> glow, constant CityView &view) {
        float2 size = view.frame.xy, at = in.uv * size;
        float px = view.frame.z, surface = round(view.water.x * px) / px, quality = view.water.z, time = view.beat.w;
        float edge = edge_mask(in.position.xy / view.frame.w, size * px / view.frame.w, 12.0);
        float side = smoothstep(0.0, min(34.0, size.x * 0.14), min(at.x, size.x - at.x));
        float4 out = 0;
        if (at.y < surface) {
            float up = surface - at.y;
            float3 light = view.haze.rgb * view.haze.a * exp(-up / 27.0) * side;
            // 爆炸照亮的空氣與殘留的硝煙。
            float air = edge_mask(in.position.xy / view.frame.w, size * px / view.frame.w, 60.0);
            float smoke = quality > 1.5 ? 0.25 + 1.5 * fbm(at * 0.055 + float2(time * 0.10, time * 0.05), 4) : 0.9;
            for (int i = 0; i < CITY_LIGHTS; i++) {
                float4 l = view.lights[i];
                if (l.z <= 0) continue;
                float2 d = at - l.xy;
                float r2 = dot(d, d);
                light += view.lightColors[i].rgb * l.z * (0.17 * smoke * air * exp(-r2 / (l.w * l.w)) + 0.9 * exp(-r2 / 5.0));
            }
            light += glow.sample(linearClamp, in.uv).rgb * 0.34;
            float3 fire = sparks.sample(linearClamp, in.uv).rgb;
            float4 sky = city_light(light + fire);
            // 白色的煙火在淺色桌布上等於消失：中性配色的光跡壓成銀灰，只有最亮的芯留白。
            float bright = max(fire.r, max(fire.g, fire.b)), share = saturate(bright / max(1e-3, bright + max(light.r, max(light.g, light.b))));
            sky.rgb *= 1 - view.body.a * share * 0.34 * (1 - smoothstep(1.6, 4.5, bright));
            float4 c = city.sample(linearClamp, in.uv);
            // 窗光只在樓面上暈開一點點，樓的剪影才不會被洗掉。
            float3 bloom = glow.sample(linearClamp, in.uv).rgb * 0.10 * c.a;
            out = c + sky * (1 - c.a) + float4(bloom, 0);
            if (staged) {
                float share = saturate(sparks.sample(linearClamp, in.uv).a / max(1e-3, bright));
                float4 near = city_light(fire * share) * c.a;
                out = near + out * (1 - near.a);
            }
        } else {
            float d = at.y - surface, depth = max(1.0, view.water.y), f = saturate(d / depth);
            // 越往下看到越高的地方：下緣正好映出煙火。
            float height = d * 1.3 + d * d * 0.19;
            float sway = 0.35 + d * 0.17;
            float wave = (vnoise(float2(at.x * 0.045, d * 0.75 - time * 0.55)) - 0.5) * 2 + (vnoise(float2(at.x * 0.13 + 9, d * 1.7 - time * 0.9)) - 0.5) * 0.9;
            // 張力讓水面平成一面鏡子。
            if (staged) wave *= 1 - 0.85 * view.calm.x;
            // 跨年的水面更靜：倒影清楚得像另一片天空。tone[0].a 平常是 1。
            float still = staged ? saturate(view.tone[0].a - 1) : 0;
            if (staged) wave *= 1 - 0.55 * still;
            int taps = quality > 1.5 ? 9 : quality > 0.5 ? 6 : 4;
            float4 sum = 0;
            float total = 0;
            for (int i = 0; i < taps; i++) {
                float k = (float(i) + 0.5) / float(taps) - 0.5;
                float2 from = float2(at.x + wave * sway + k * sway * 0.8, surface - max(0.4, height + k * (3.0 + d * 1.5) * (1 - 0.65 * still)));
                float w = 1 - abs(k);
                sum += lights.sample(linearClamp, from / size) * w;
                total += w;
            }
            sum /= max(total, 1e-3);
            float2 soft = float2(at.x + wave * sway, surface - height) / size;
            float3 mirror = sum.rgb * 1.5 + glow.sample(linearClamp, soft).rgb * 0.55;
            if (staged) mirror *= 1 + 0.55 * still;
            // 水平的細波把倒影切成一段段。
            float ripple = 0.55 + 0.9 * vnoise(float2(at.x * 0.10 + time * 0.12, d * 2.6 - time * 0.7));
            if (staged) ripple = mix(ripple, 0.95, 0.8 * view.calm.x);
            float3 light = mirror * mix(1.0, ripple, 0.75) * (1.0 - 0.3 * f) + view.haze.rgb * view.haze.a * 0.45 * exp(-d / 7.0);
            // 河岸路燈在長時間曝光下拉成的光柱；燈的位置與 quay() 相同。
            float gap = 8.5, lane = (at.x + wave * (0.3 + d * 0.10)) / gap, off = (fract(lane) - 0.5) * gap, wide = 0.55 + d * 0.06;
            light += view.warm.rgb * exp(-off * off / (wide * wide)) * exp(-d / 6.5) * (0.22 + 0.30 * hash11(floor(lane) + 4.0)) * mix(1.0, ripple, 0.7);
            // 水面往兩側收窄，下緣是一道弧，不會是矩形。
            float fall = 1 - smoothstep(0.20, 1.0, f / mix(0.30, 1.0, smoothstep(0.0, size.x * 0.20, min(at.x, size.x - at.x))));
            // 映著樓影的水是暗的，映著天空的水透得出桌布，只留一層夜色。
            float4 water = mix(float4(view.haze.rgb * 0.75, 1) * 0.42, float4(mix(view.body.rgb, view.haze.rgb, 0.16), 1) * 0.88, saturate(max(sum.a, 1 - d / 2.0)));
            float4 shine = city_light(light);
            out = shine + water * (1 - shine.a);
            out *= fall * smoothstep(0.0, 1.0, side);
        }
        return dither(out * edge, in.position.xy);
    }

    fragment float4 city_composite(FullscreenOut in [[stage_in]], texture2d<float> sparks [[texture(0)]], texture2d<float> city [[texture(1)]],
                                   texture2d<float> lights [[texture(2)]], texture2d<float> glow [[texture(3)]], constant CityView &view [[buffer(0)]]) {
        return composite_color<false>(in, sparks, city, lights, glow, view);
    }
    fragment float4 city_composite_staged(FullscreenOut in [[stage_in]], texture2d<float> sparks [[texture(0)]], texture2d<float> city [[texture(1)]],
                                          texture2d<float> lights [[texture(2)]], texture2d<float> glow [[texture(3)]], constant CityView &view [[buffer(0)]]) {
        return composite_color<true>(in, sparks, city, lights, glow, view);
    }
    """
}
