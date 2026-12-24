/// 光暈來源與最後的合成：水面倒影、快門的拖影、調色、四周的消散。
enum RocketFinishShaders {
    static let source = """
    fragment float4 rocket_halo_fragment(FullscreenOut in [[stage_in]], texture2d<float> scene [[texture(0)]]) {
        float2 t = 1.0 / float2(scene.get_width(), scene.get_height());
        float3 c = 0;
        for (int k = 0; k < 4; k++) c += scene.sample(linearClamp, in.uv + t * (float2(k & 1, k >> 1) * 2 - 1)).rgb;
        c *= 0.25;
        float m = max(c.r, max(c.g, c.b));
        return float4(min(c * smoothstep(0.22, 1.1, m), 14.0), 1);
    }

    inline float3 rocket_film_curve(float3 x) { return saturate(x * (2.51 * x + 0.03) / (x * (2.43 * x + 0.59) + 0.14)); }

    fragment float4 rocket_finish_fragment(FullscreenOut in [[stage_in]], constant RocketView &v [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]],
                                           texture2d<float> scene [[texture(0)]], texture2d<float> glow [[texture(1)]], texture3d<float> solid [[texture(2)]]) {
        float2 size = float2(scene.get_width(), scene.get_height()), px = in.position.xy;
        float2 s = rocket_screen(px, v), p = rocket_world(s, v);
        float4 c;
        float shore = rocket_unworld(float2(0, 0), v).y, deep = shore - s.y;
        float3 bloom;
        if (deep > 0) {
            // 水面就是把畫面在水線上翻過來；倒影略微壓縮，整枚火箭才放得進這一小條水。
            float far = deep / (0.35 + deep), lines = 7.0 / (0.22 + deep);
            float wave = solid.sample(rocketSolid, float3(p.x * 0.11 + v.flow.w, lines * 0.55, v.flow.z)).r - 0.5;
            float chop = solid.sample(rocketSolid, float3(p.x * 0.34 - v.flow.w * 2.0, lines * 1.6, 0.4)).r - 0.5;
            float rough = 0.16 + 0.84 * v.film.w;
            float bend = (wave * 0.10 + chop * 0.10) * rough * (0.15 + deep);
            float2 mirror = float2(s.x + bend * 0.75, shore + deep * 1.75 + bend * 1.4);
            float2 at = float2((mirror.x + v.frame.x * 0.5) * v.frame.z, (v.frame.y - mirror.y) * v.frame.z);
            float spread = (0.03 + 0.17 * deep) * (0.25 + rough) * v.frame.z;
            float3 sum = 0;
            for (int k = -2; k <= 2; k++) sum += scene.sample(linearClamp, (at + float2(0, k * spread)) / size).rgb * (k == 0 ? 0.32 : abs(k) == 1 ? 0.22 : 0.12);
            bloom = glow.sample(linearClamp, (at) / size).rgb;
            float3 water = v.night.rgb * 0.35;
            float fresnel = mix(0.86, 0.40, saturate(deep / 2.8)) * (1 + chop * 1.0 * rough);
            c = float4(water + sum * fresnel, 0.94);
            bloom *= fresnel;
            // 小鼓：水面上一片細碎的反光，順著浪尖。
            float spark = 0;
            for (int i = 0; i < 6; i++) {
                float4 hit = audio.snaps[i];
                if (hit.y <= 0) continue;
                float2 cell = float2(p.x * 5.5, lines * 3.0), id = floor(cell), f = fract(cell) - 0.5;
                float k = hash21(id + floor(hit.w * 97.0));
                spark += hit.y * hit.y * exp(-hit.x * 9.0) * step(0.90, k) * exp(-dot(f * float2(1.2, 3.0), f * float2(1.2, 3.0)) * 7.0);
            }
            c.rgb += (0.55 + 0.45 * v.tone[2].rgb) * spark * 1.5 * v.mood.w * smoothstep(0.02, 0.25, deep) * exp(-pow((p.x - v.anchor.z) * 0.13, 2.0));
            // 水線的一道反光。
            c.rgb += (v.tone[1].rgb * 0.05 + sum * 0.25) * exp(-deep * 26);
        } else {
            // 雲層自己算好了每一片的拖影，火箭又跟著鏡頭走：在雲裡幾乎不再抹一次。
            float move = v.camera.w * v.camera.z * v.frame.z * (1 - 0.85 * v.deck.x * rocket_cover(p.y));
            if (abs(move) > 1.0) {
                float4 sum = 0;
                float dim = hash21(px) - 0.5;
                for (int k = -6; k <= 6; k++) sum += scene.sample(linearClamp, (px + float2(0, (k + dim) / 13.0 * move)) / size);
                c = sum / 13;
            } else {
                c = scene.sample(linearClamp, in.uv);
            }
            bloom = glow.sample(linearClamp, in.uv).rgb;
        }
        c.rgb += bloom * v.grade.z;
        // 底片曲線、配色的飽和度，再轉成螢幕的編碼。
        float3 film = rocket_film_curve(c.rgb * v.grade.y);
        film = mix(float3(luma(film)), film, v.grade.x);
        film = toSRGB(film);
        // 四周散開：邊界跟著霧的紋理起伏，看不出矩形。
        float2 edge = min(in.uv, 1 - in.uv);
        float wisp = solid.sample(rocketSolid, float3(in.uv * float2(1.1, 0.5), 0.5)).r - 0.5;
        float mask = smoothstep(0.0, 0.085, edge.x + wisp * 0.035 * smoothstep(0.0, 0.05, edge.x));
        mask *= smoothstep(0.0, in.uv.y < 0.5 ? 0.12 : 0.14, edge.y + wisp * 0.07 * smoothstep(0.0, 0.10, edge.y));
        mask *= edge_mask(px / v.grade.w, size / v.grade.w, 9.0);
        // 亮的地方提早變成不透明：alpha 若等到亮度超過它才跟上，淺色桌布上的光柱會浮出一圈等高線。
        float a = mix(saturate(c.a), 1.0, smoothstep(0.04, 0.55, max(film.r, max(film.g, film.b))));
        return dither(float4(film, a) * mask, px);
    }
    """
}
