/// 夜空、月亮、銀河，以及把所有圖層合成一張畫面。
enum WhaleSkyShaders {
    static let source = """

    // 銀河的座標：x 沿著長度 −1…1、y 離中線的距離。畫面座標是單位長度。
    inline float2 galaxyPlace(float2 along) {
        float x = along.x * 2.75;
        return float2(x, 0.62 + 0.24 * along.x + 0.10 * sin(along.x * 2.2) + along.y);
    }

    // 低解析度的雲放大時取四點平均，前進時抖動的顆粒就看不見了。
    inline float4 soften(texture2d<float> t, float2 uv) {
        float2 d = 0.75 / float2(t.get_width(), t.get_height());
        return (t.sample(linearClamp, uv + d * float2(1, 0.4)) + t.sample(linearClamp, uv + d * float2(-0.4, 1))
            + t.sample(linearClamp, uv + d * float2(-1, -0.4)) + t.sample(linearClamp, uv + d * float2(0.4, -1))) * 0.25;
    }

    fragment float4 whale_scene(FullscreenOut in [[stage_in]], constant WhaleFrame &f [[buffer(0)]],
                                texture2d<float> noise [[texture(0)]], texture2d<float> whale [[texture(1)]],
                                texture2d<float> front [[texture(2)]], texture2d<float> back [[texture(3)]]) {
        float2 plane = fromUV(f, in.uv), screen = plane - f.camera.xy * 0.62;
        float2 half2 = f.view.xy / f.view.z * 0.5;
        float2 q = (in.uv - 0.5) * 2;

        // 夜空：中央最深，往視窗邊緣溶進桌布，邊界有雲氣一樣的起伏。
        float veil = noise.sample(mipRepeat, screen * 0.11 + float2(f.drift.x * 2, 0.2)).g;
        float ring = pow(pow(abs(q.x), 2.5) + pow(abs(q.y), 2.5), 1.0 / 2.5) + (veil - 0.5) * 0.34;
        float air = 1 - smoothstep(0.66, 1.08, ring);
        float horizon = exp(-pow(max(0.0, screen.y + 0.36) / 0.42, 2.0));
        float3 sky = f.deep.rgb * (0.85 + 0.5 * veil) + f.mist.rgb * (0.10 + 0.42 * horizon + 0.12 * veil) * f.mist.w;
        float2 moonAt = float2(1.62, 0.60);
        float moonFar = length(screen - moonAt);
        sky += f.moon.rgb * f.moon.w * f.mist.w * (0.42 * exp(-moonFar * 3.0) + 0.13 * exp(-moonFar * 1.0));
        // 越靠邊越淡的地方用較亮的霧色：在淺色桌布上是藍色的薄霧，不是灰影。
        sky = mix(f.mist.rgb * 1.05 * (0.35 + 0.65 * f.mist.w), sky, smoothstep(0.0, 0.75, air));
        float alpha = f.deep.w;

        // 幾顆真正的星星。
        float2 cell = screen * 4.4, id = floor(cell);
        float2 h = hash22(id + 7.0), g = hash22(id * 1.9 + 3.0);
        float point = length(cell - id - 0.2 - h * 0.6) / 4.4 * f.view.z;
        float star = g.x < 0.34 && f.view.y > 60 * f.view.w ? smoothstep(1.35, 0.35, point / (f.view.w * 0.5 + 0.2)) * (0.25 + 0.75 * g.y) : 0;
        star *= 0.75 + 0.25 * sin(f.drift.z * (1 + floor(h.x * 3)) + h.y * 30);
        sky += f.moon.rgb * star * f.mist.w * smoothstep(-0.35, 0.0, screen.y) * smoothstep(0.24, 0.40, moonFar);

        // 月亮：柔和的圓盤與淡淡的月海。
        float disc = smoothstep(0.205, 0.205 - 2.2 / f.view.z, moonFar);
        if (disc > 0) {
            float2 m = (screen - moonAt) / 0.205;
            float z = sqrt(max(0.0, 1 - dot(m, m)));
            float sea = smoothstep(0.42, 0.62, noise.sample(mipRepeat, m * 0.13 + 0.62).g), pit = noise.sample(mipRepeat, m * 0.42 + 0.2).r;
            float3 face = f.moon.rgb * (0.98 - 0.42 * sea + 0.16 * (pit - 0.4)) * (0.62 + 0.38 * z);
            sky = mix(sky, face * f.moon.w, disc);
            alpha = max(alpha, disc * 0.98);
            air = max(air, disc * smoothstep(1.02, 0.86, max(abs(q.x), abs(q.y))));
        }

        // 爆點：體內的星雲攤成橫貫天空的銀河。
        if (f.stage.x > 0) {
            float u = screen.x / 2.75, middle = 0.62 + 0.24 * u + 0.10 * sin(u * 2.2);
            float off = screen.y - middle, open = f.stage.x;
            float reach = smoothstep(open * 1.35 + 0.02, open * 1.35 - 0.45, abs(u - 0.05));
            float2 gp = float2(u * 0.55 + off * 0.25, off * 0.36 + 0.2);
            float dust = noise.sample(mipRepeat, gp).g, silk = noise.sample(mipRepeat, gp * 2.3 + 0.4).b, lump = noise.sample(mipRepeat, gp * 4.0 + 0.11).g;
            float width = (0.26 + 0.12 * lump) * (0.45 + 0.55 * open), core = exp(-pow(off / width, 2.0)), wide = exp(-pow(off / (width * 2.3), 2.0));
            float lane = smoothstep(0.42, 0.66, dust + 0.22 * silk) * exp(-pow((off + 0.02) / (width * 0.5), 2.0));
            float3 hot = mix(tone(f, 0.5 + 0.45 * u), f.moon.rgb, 0.42);
            float3 warm = tone(f, 0.95 - 0.9 * saturate(u + 0.5));
            float3 gas = hot * core * (0.10 + 0.95 * silk * lump * 1.7 + 0.25 * lump) + warm * warm * wide * (0.10 + 0.80 * dust * dust + 0.55 * silk * silk);
            sky += gas * (1 - 0.80 * lane) * reach * (0.45 + 0.55 * open) * 1.0;
            alpha = max(alpha, saturate(wide * reach * 1.2) * 0.96);
        }
        float amount = alpha * air;
        float4 color = float4(sky * amount, amount);

        float4 behind = soften(back, in.uv), over = soften(front, in.uv), body = whale.sample(linearClamp, in.uv);
        float shore = 1 - smoothstep(0.92, 1.22, ring);
        behind *= shore;
        over *= shore;
        color = behind + color * (1 - behind.a);
        color = body + color * (1 - body.a);
        color = over + color * (1 - over.a);
        return color;
    }

    // 只有夠亮的地方發光。
    fragment float4 whale_emit(FullscreenOut in [[stage_in]], texture2d<float> scene [[texture(0)]], texture2d<float> whale [[texture(1)]]) {
        float4 c = scene.sample(linearClamp, in.uv);
        float m = max(c.r, max(c.g, c.b));
        return float4(c.rgb * smoothstep(0.50, 1.05, m) * 0.9, 0);
    }

    fragment float4 whale_compose(FullscreenOut in [[stage_in]], constant WhaleFrame &f [[buffer(0)]],
                                  texture2d<float> scene [[texture(0)]], texture2d<float> glow [[texture(1)]]) {
        float4 c = scene.sample(linearClamp, in.uv);
        float3 g = glow.sample(linearClamp, in.uv).rgb;
        g = 1 - exp(-g * 0.62);
        c.rgb = softClip(c.rgb + g * (1 - 0.35 * c.rgb));
        c.a = saturate(max(c.a, max(c.a + max(g.r, max(g.g, g.b)) * (1 - c.a) * 0.9, 0.0)));
        // 桌布上的邊緣：四邊都溶掉，看不到矩形。
        float2 size = f.view.xy / f.view.w, at = in.uv * size;
        float2 gap = min(at, size - at);
        float soft = min(26.0, size.y * 0.17);
        float mask = smoothstep(0.0, soft * 1.5, gap.x) * smoothstep(0.0, soft * 0.8, gap.y) * edge_mask(at, size, 14);
        return dither(c * mask, in.position.xy);
    }
    """
}
