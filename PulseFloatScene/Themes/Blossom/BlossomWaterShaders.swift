/// 光暈的來源，以及最後的合成：樹冠裡的夜色、被燈照亮的空氣、水面與倒影。
enum BlossomWaterShaders {
    static let source = """
    // 縮成 1/4：RGB 是夠亮的花光，A 是樹的覆蓋率（模糊後就是樹冠裡的夜色）。
    fragment float4 blossom_bright(FullscreenOut in [[stage_in]], texture2d<float> tree [[texture(0)]]) {
        float2 t = 1.0 / float2(tree.get_width(), tree.get_height());
        float4 s = tree.sample(linearZero, in.uv + t * float2(-1, -1)) + tree.sample(linearZero, in.uv + t * float2(1, -1))
                 + tree.sample(linearZero, in.uv + t * float2(-1, 1)) + tree.sample(linearZero, in.uv + t * float2(1, 1));
        s *= 0.25;
        float high = max(s.r, max(s.g, s.b));
        return float4(s.rgb * smoothstep(0.50, 0.95, high), s.a);
    }

    // premultiplied 的有色光：alpha 約等於最亮的通道。
    inline float4 coloured(float3 c) { return float4(c, max(c.r, max(c.g, c.b))); }

    fragment float4 blossom_scene(FullscreenOut in [[stage_in]], constant BlossomFrame &f [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]],
                                  texture2d<float> tree [[texture(0)]], texture2d<float> glow [[texture(1)]]) {
        float2 px = in.uv * f.view.xy, p = toUnit(f, px);
        // 爆點的震波把畫面往外推：一圈看得見的空氣，由樹幹跑到兩端；岸與水線不動。
        float shock = 0;
        float2 pushed = in.uv;
        if (audio.drop.y > 0 && audio.drop.x < 0.4) {
            float gap = (shockAway(p) - shockFront(audio.drop.x) - 0.02) / (0.055 + 0.18 * audio.drop.x);
            shock = exp(-gap * gap) * exp(-audio.drop.x / 0.11) * audio.drop.y * smoothstep(0.4, 0.3, audio.drop.x);
            pushed -= normalize(p - trunkHeart + 1e-4) * shock * 0.030 * smoothstep(waterline - 0.02, waterline - 0.20, p.y) * f.view.z / f.view.xy;
        }
        float4 object = tree.sample(linearZero, pushed);
        float4 blur = glow.sample(linearClamp, in.uv) * 0.30;
        float edge = edge_mask(px / f.place.y, f.view.xy / f.place.y, 24);
        float lamp = f.state.x;

        // 樹冠裡的夜色：形狀就是模糊過的樹，淺色桌布上仍是夜晚。
        float cover = smoothstep(0.03, 0.62, blur.a) * edge;
        float haze = 0.84 * cover;
        float3 air = 0;
        for (int i = 0; i < 3; i++) {
            float2 d = (p - float2(i == 0 ? 1.34 : (i == 1 ? 0.55 : 2.18), 0.80)) * float2(1.0, 0.85);
            air += f.lamp.rgb * exp(-dot(d, d) * 11) * (i == 0 ? 0.24 : 0.17);
        }
        // 屏息時只剩樹幹的一點光。
        float2 e = p - trunkHeart - float2(0.02, 0.06);
        air = air * lamp + f.lamp.rgb * 0.20 * exp(-dot(e, e) * 26) * saturate(1 - lamp);
        air += mix(f.lamp.rgb, f.body[1].rgb, 0.4) * audio.drop.y * (0.85 * exp(-dot(e, e) * 16) * exp(-audio.drop.x / 0.12)) + mix(f.pale.rgb, f.body[1].rgb, 0.5) * 0.42 * shock;
        float4 back = float4(f.night.rgb * haze, haze);
        back = back + coloured(air * edge * (0.35 + 0.65 * cover)) * float4(float3(1), 1 - back.a);
        float4 result = back;

        if (p.y > waterline) {
            float d = (p.y - waterline) / (1 - waterline), pixel = 1 / f.view.z;
            float z = 1 / (d + 0.16);
            // 水面的坡度：平常只有一點波紋，大鼓讓岸邊的水一圈圈顫過去。
            float rough = f.water.z;
            float2 slope = 0;
            slope.x = sin(p.x * 9 * z * 0.35 + f.water.x) * 0.5 + sin(p.x * 17 - z * 9 - f.water.y) * 0.5;
            slope.y = sin(z * 21 + p.x * 5 + f.water.y) * 0.6 + sin(z * 37 - p.x * 9 - f.water.x) * 0.4;
            slope *= rough;
            float2 bank = (p - float2(1.62, waterline)) * float2(1, 3.4);
            float reach = length(bank), crest = 0;
            for (int i = 0; i < 6; i++) {
                float4 k = audio.kicks[i];
                float x = reach - 0.10 - k.x * 1.9;
                float ring = k.y * k.y * exp(-x * x * 90) * exp(-k.x * 2.1) * audio.clock.w;
                slope += ring * float2(0.8, 1.0) * sin(x * 46);
                crest += ring * max(0.0, cos(x * 46));
            }
            for (int i = 0; i < 12; i++) {
                float4 r = f.rings[i];
                if (r.w <= 0) continue;
                // 音樂停下來時漣漪跟著花瓣一起淡掉（presence），不會在最後一幀整批消失。
                float x = length((p - r.xy) * float2(1, 3.0)) - 0.008 - r.z * 0.085;
                float ring = r.w * f.state.z * exp(-x * x * 26000) * smoothstep(1.5, 0.2, r.z);
                slope.y += ring * 1.6;
                crest += ring * 0.75;
            }
            // 倒影在垂直方向壓縮，整棵樹才放得進窄窄的水面。
            float2 src = float2(p.x + slope.x * 0.020 * (0.4 + d), waterline - (p.y - waterline) * 2.05 - slope.y * 0.035 * (0.25 + d));
            float2 uv = toPixel(f, src) / f.view.xy;
            float4 image = 0;
            float spread = (0.003 + 0.022 * d + 0.02 * rough) * f.view.z / f.view.y;
            int taps = f.state.w > 0.5 ? 5 : 3;
            for (int i = 0; i < taps; i++) image += tree.sample(linearZero, uv + float2(0, (float(i) / float(taps - 1) - 0.5) * 2 * spread));
            image /= float(taps);
            float4 far = glow.sample(linearClamp, uv) * 0.30;
            // 池面是一片橢圓：越往下越窄，兩端慢慢化開。
            float bay = length(float2((p.x - 1.33) / 1.30, d * 0.62));
            float sides = smoothstep(1.0, 0.55, bay);
            float low = 1 - smoothstep(0.42, 0.98, d);
            float body = 0.92 * edge * sides * low * smoothstep(0.0, pixel * 2, p.y - waterline);
            float3 water = f.night.rgb * 0.9 + f.body[1].rgb * (0.045 + 0.05 * (1 - d));
            float mirror = 0.72 - 0.22 * d;
            water = water * (1 - image.a * mirror) + image.rgb * mirror + far.rgb * 0.55;
            water += f.lamp.rgb * lamp * 0.16 * exp(-pow((p.x - 1.34) / 0.10, 2.0)) * (1 - d);
            water += mix(f.pale.rgb, f.body[1].rgb, 0.4) * crest * 0.42;
            // 水線上一道很細的反光。
            water += f.body[1].rgb * 0.16 * exp(-(p.y - waterline) / 0.006);
            result = float4(softClip(water), 1) * body + back * (1 - body);
        }
        // 光暈：飽和的有色光，浮在夜色之上、實物之下與之間。
        float3 bloom = blur.rgb * 0.62 * edge;
        float4 light = coloured(bloom);
        result = result + light * float4(float3(1 - 0.35 * result.a), 1 - result.a);
        float4 c = object + result * (1 - object.a);
        c.rgb += bloom * 0.30 * object.a;
        c.rgb = softClip(c.rgb);
        c.a = max(saturate(c.a), max(c.r, max(c.g, c.b)));
        // 實物靠近視窗邊緣也要柔和收掉。
        c *= edge_mask(px / f.place.y, f.view.xy / f.place.y, 9);
        return dither(c, px);
    }
    """
}
