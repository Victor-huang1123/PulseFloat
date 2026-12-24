/// 天空、水面與最後的色調處理。
enum CoasterWorldShaders {
    static let source = """
    inline float3 view_ray(constant CoasterScene &s, float2 uv) {
        float2 p = (uv * 2 - 1) * float2(1, -1) * s.eye.w;
        return normalize(s.ahead.xyz + s.right.xyz * p.x * s.right.w + s.up.xyz * p.y);
    }

    // 四周的海岸：方位角的整數倍正弦，繞一圈剛好接上。
    inline float coast_height(float a) {
        return 0.020 + 0.010 * sin(a * 3 + 1.0) + 0.007 * sin(a * 8 + 0.4) + 0.004 * sin(a * 19 + 2.0) + 0.0022 * sin(a * 47);
    }

    inline float3 night_sky(constant CoasterScene &s, float3 d, float pixel, bool stars) {
        float h = max(d.y, 0.0);
        float3 c = mix(s.tone[1].rgb * 0.50, s.tone[0].rgb * 0.8, smoothstep(0.0, 0.36, h));
        // 夏夜最後的餘暉貼著地平線，正後方那一側最亮。
        float west = 0.62 + 0.38 * saturate(-d.z * 0.8 - d.x * 0.3 + 0.1);
        c += s.tone[2].rgb * west * (0.30 * exp(-h * 22.0) + 0.030 * exp(-h * 7.0));
        c += s.tone[6].rgb * 0.020 * exp(-h * 14.0) * s.look.z;
        if (stars) {
            // 一彎細月掛在迴圈上空。
            float3 moon = float3(-0.0190, 0.1610, -0.9868), east = float3(0.99981, 0, -0.01925), north = cross(east, -moon);
            float2 m = float2(dot(d, east), dot(d, north)) / 0.0105;
            if (dot(d, moon) > 0.99) {
                float soft = pixel / 0.0105, disc = smoothstep(1 + soft, 1 - soft, length(m)), bite = smoothstep(1.0 - soft, 1.0 + soft + 0.06, length(m - float2(-0.42, 0.24)));
                c += (mix(s.tone[6].rgb, float3(1), 0.72) * disc * bite * 1.35 + mix(s.tone[1].rgb, s.tone[6].rgb, 0.12) * 0.16 / (1 + dot(m, m) * 0.22) * smoothstep(0.99, 0.9985, dot(d, moon)));
            }
        }
        if (stars && s.look.w > 0.5) {
            // 立方體貼面上的格子：每格最多一顆，大小固定在一個多像素。
            float3 m = abs(d);
            float axis = max(m.x, max(m.y, m.z));
            float2 q = axis == m.x ? d.yz / m.x + 3 : (axis == m.y ? d.xz / m.y + 9 : d.xy / m.z + 17);
            float grid = 110.0;
            float2 cell = floor(q * grid), r = hash22(cell);
            float size = pixel * grid;
            float2 at = fract(q * grid) - (0.2 + 0.6 * r);
            float glow = exp(-dot(at, at) / max(size * size * 0.55, 1e-5));
            float bright = hash21(cell + 31.7), rare = mix(0.90, 0.982, saturate((s.eye.w - 0.156) * 4.0));
            c += mix(s.tone[5].rgb, float3(1), 0.6) * glow * pow(saturate((bright - rare) / (1 - rare)), 2.5) * 1.6 * smoothstep(0.05, 0.22, h) * (1 + 1.5 * s.mood.y);
        }
        return c;
    }

    fragment float4 coaster_backdrop_fragment(FullscreenOut in [[stage_in]], constant CoasterScene &s [[buffer(1)]], constant GPUAudio &audio [[buffer(0)]],
                                              constant float4 *levels [[buffer(3)]], texture2d<float> mirror [[texture(0)]]) {
        float3 d = view_ray(s, in.uv);
        float pixel = s.look.x;
        if (d.y >= 0 || s.eye.y <= 0.02) {
            float3 sky = night_sky(s, d, pixel, true);
            float ridge = coast_height(atan2(d.x, d.z)), e = d.y / max(length(d.xz), 1e-4);
            float land = 1 - smoothstep(ridge - pixel, ridge + pixel, e);
            return float4(mix(sky, s.tone[0].rgb * 0.6 + s.tone[1].rgb * 0.12, land), 1);
        }
        // 水面：反射方向由幾道互相交錯的波決定；掠射時倒影被拉成直的光條。
        float t = s.eye.y / -d.y;
        float3 w = s.eye.xyz + d * t;
        float2 p = w.xz;
        float swell = 1 + 0.9 * audio.beat.x * s.mood.z;
        float2 slope = float2(0);
        // 相位先被低頻噪聲扭過，波峰才不會排成格子；比一個像素還細的波淡掉。
        float bend = 5.0 * vnoise(p * 0.55 + 40), curl_ = 4.0 * vnoise(p.yx * 0.9 + 90), grain = t * t * pixel / max(s.eye.y, 0.3);
        slope += float2(0.9, 0.5) * cos(dot(p, float2(1.7, 1.0)) + s.waves.x + bend) * smoothstep(2.0, 0.3, grain);
        slope += float2(-0.6, 0.9) * cos(dot(p, float2(-2.3, 3.4)) + s.waves.y + curl_) * 0.8 * smoothstep(1.0, 0.15, grain);
        slope += float2(0.3, 1.0) * cos(dot(p, float2(0.9, 6.1)) + s.waves.z + bend + curl_) * 0.7 * smoothstep(0.7, 0.1, grain);
        float near = saturate(1 - t / 40.0);
        slope += float2(1.0, 0.8) * cos(dot(p, float2(9.0, 7.0)) + s.waves.w + 6.0 * vnoise(p * 2.0)) * 0.5 * smoothstep(0.4, 0.05, grain);
        float2 ripple = slope * swell * (0.006 + 0.012 * near);
        // 直的模糊：近處（畫面越下面）拉得越長。
        float below = saturate(-d.y / s.eye.w * 0.8);
        float smear = 0.012 + 0.075 * below;
        int taps = s.look.w > 1.5 ? 14 : (s.look.w > 0.5 ? 6 : 3);
        float jitter = hash21(floor(in.position.xy)) - 0.5;
        float4 seen = 0;
        float total = 0;
        for (int i = 0; i < taps; i++) {
            float u = (float(i) + 0.5 + jitter * 0.6) / float(taps) * 2 - 1, weight = exp(-u * u * 2.2);
            float2 at = in.uv + float2(ripple.x * (0.12 + 0.35 * abs(u)), ripple.y * 1.3 + u * smear * 1.3);
            seen += mirror.sample(linearClamp, at) * weight;
            total += weight;
        }
        seen /= total;
        float3 r = normalize(float3(d.x + ripple.x * 2, max(-d.y, 0.01) + abs(ripple.y) * 1.6, d.z));
        float fresnel = mix(0.42, 0.94, pow(1 - saturate(-d.y), 4.0));
        float3 color = (night_sky(s, r, pixel, false) * (1 - seen.a) + seen.rgb) * fresnel + s.tone[0].rgb * 0.35;
        // 波峰上零星的亮線。
        float crest = pow(saturate(0.5 + 0.28 * (slope.x + slope.y)), 6.0);
        color += (s.tone[2].rgb * 0.10 + seen.rgb * 0.5) * crest * near;
        // 地平線傾斜時的鋸齒：最後一個多像素融進岸影。
        color = mix(color, s.tone[0].rgb * 0.6 + s.tone[1].rgb * 0.12, smoothstep(-2.0 * pixel, 0.0, d.y));
        return float4(color, 1);
    }

    // 俯衝中的動態模糊：由深度算出每個像素在快門時間裡移動了多少，沿著它取樣（只取一部分：全糊掉就看不出是遊樂園了）。跟著鏡頭走的車頭不模糊；鏡頭不動時原樣輸出。
    fragment float4 coaster_motion_fragment(FullscreenOut in [[stage_in]], constant CoasterScene &s [[buffer(1)]],
                                            texture2d<float> scene [[texture(0)]], depth2d<float> depth [[texture(1)]]) {
        constexpr sampler nearest(filter::nearest, address::clamp_to_edge);
        float4 sharp = scene.sample(linearClamp, in.uv);
        float away = min(0.05 / max(depth.sample(nearest, in.uv), 5e-5), 400.0);
        float2 p = (in.uv * 2 - 1) * float2(1, -1);
        float3 world = s.eye.xyz + (s.ahead.xyz + s.right.xyz * p.x * s.eye.w * s.right.w + s.up.xyz * p.y * s.eye.w) * away;
        float4 past = s.before * float4(world, 1);
        if (past.w < 0.05) return sharp;
        float2 move = (past.xy / past.w - p) * float2(0.5, -0.5) * smoothstep(0.55, 1.0, away) * 0.42;
        float2 pixels = move * float2(scene.get_width(), scene.get_height());
        float size = length(pixels), most = 0.045 * float(scene.get_height());
        if (size < 0.5) return sharp;
        move *= min(1.0, most / size);
        int taps = s.look.w > 1.5 ? 10 : 6;
        float jitter = hash21(floor(in.position.xy)) - 0.5;
        float4 sum = sharp;
        float total = 1;
        for (int i = 0; i < taps; i++) {
            float2 at = in.uv + move * ((float(i) + 0.5 + jitter * 0.7) / float(taps) - 0.35);
            float weight = step(depth.sample(nearest, at), 0.05 / 0.60);
            sum += scene.sample(linearClamp, at) * weight;
            total += weight;
        }
        return sum / total;
    }

    // 半解析度的亮部，給 bloom 用；雙線性取樣剛好平均四個像素。
    fragment float4 coaster_bright_fragment(FullscreenOut in [[stage_in]], texture2d<float> scene [[texture(0)]]) {
        float3 c = scene.sample(linearClamp, in.uv).rgb;
        float m = max(c.r, max(c.g, c.b));
        return float4(min(c * smoothstep(0.25, 1.1, m), 12.0), 1);
    }

    fragment float4 coaster_finish_fragment(FullscreenOut in [[stage_in]], constant CoasterScene &s [[buffer(1)]], constant GPUAudio &audio [[buffer(0)]],
                                            texture2d<float> scene [[texture(0)]], texture2d<float> glow [[texture(1)]]) {
        float3 c = scene.sample(linearClamp, in.uv).rgb;
        c += glow.sample(linearZero, in.uv).rgb * 0.105;
        // 保留色相的肩部：越亮越飽滿，最後才往白靠。
        float m = max(c.r, max(c.g, c.b));
        float mapped = 1 - exp(-m * 1.35);
        c = mix(c * (mapped / max(m, 1e-4)), float3(mapped), 0.42 * smoothstep(1.2, 5.0, m));
        float2 size = audio.view.xy / audio.view.z, at = in.position.xy / audio.view.z;
        float edge = edge_mask(at, size, 18.0);
        return dither(float4(toSRGB(c), 1) * edge, in.position.xy);
    }

    """
}
