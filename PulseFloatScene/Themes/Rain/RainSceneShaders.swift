/// 玻璃外面：建築、街道、積水倒影與燈（失焦的光斑和對焦的燈是同一批，只差半徑）。
enum RainSceneShaders {
    static let text = """
    // 近處的樓：起始柱、寬（柱）、高度（1 是頻譜柱頂）、窗的樣式。每扇窗仍屬於自己那一柱，頻譜照樣讀得出來。
    constant float4 TOWERS[14] = {
        float4(0, 2, 0.74, 0), float4(2, 1, 0.98, 1), float4(3, 2, 0.60, 2), float4(5, 2, 0.88, 0), float4(7, 1, 0.66, 1),
        float4(8, 2, 1.00, 3), float4(10, 1, 0.56, 2), float4(11, 2, 0.80, 1), float4(13, 3, 0.62, 0), float4(16, 1, 1.05, 3),
        float4(17, 2, 0.70, 2), float4(19, 2, 0.93, 1), float4(21, 1, 0.64, 3), float4(22, 2, 0.84, 0)
    };
    // 窗格的寬、高（窗高為 1 的單位）與窗佔格子的比例：公寓、帷幕、橫長窗、直條窗。
    constant float4 WINDOWS[4] = { float4(0.0230, 0.0340, 0.27, 0.28), float4(0.0165, 0.0260, 0.30, 0.27),
                                   float4(0.0420, 0.0310, 0.38, 0.19), float4(0.0150, 0.0440, 0.22, 0.38) };

    // r 牆面明暗（0 天空、約 0.4 遠樓、0.7 以上近樓）、g 窗、b 窗在整柱裡的高度、a 這扇窗的亂數。
    fragment float4 rain_blocks(FullscreenOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]], constant RainUniforms &u [[buffer(1)]]) {
        float A = u.stage.x;
        float2 p = float2(in.uv.x * A, in.uv.y);
        float pitch = A / COLUMNS, px = 1.0 / max(audio.view.y, 1.0);
        float up = (GROUND - p.y) / RISE;
        if (up < 0) return float4(0);
        float wall = 0, window = 0, seed = 0, height = saturate(up);
        // 遠樓：細小的窗，填滿近樓之間與上方。
        float farPitch = pitch * 0.86, farId = floor(p.x / farPitch + 0.31);
        float farTop = 0.62 + 0.42 * hash11(farId + 2.7);
        if (up < farTop) {
            wall = 0.42;
            float2 size = float2(0.0125, 0.0185);
            float2 cell = p / size, id = floor(cell), d = (abs(fract(cell) - 0.5) - float2(0.24, 0.24)) * size / px;
            seed = hash21(id + 91.0);
            window = saturate(0.5 - max(d.x, d.y)) * step(0.52, seed) * step(up, farTop - 0.025) * 0.55;
            height = saturate((GROUND - (id.y + 0.5) * size.y) / RISE);
        }
        for (int i = 0; i < 14; i++) {
            float4 t = TOWERS[i];
            float x0 = (t.x + 0.06) * pitch, x1 = (t.x + t.y - 0.10) * pitch, mid = 0.5 * (x0 + x1);
            float h = hash11(float(i) + 11.3);
            float top = t.z - (h > 0.5 && abs(p.x - mid) > (x1 - x0) * 0.30 ? 0.045 : 0.0);
            bool mast = t.z > 0.9 && abs(p.x - mid) < max(px * 0.7, 0.0016) && up < t.z + 0.10;
            if (mast) { wall = 0.8; window = 0; }
            if (p.x < x0 || p.x > x1 || up > top) continue;
            float4 w = WINDOWS[int(t.w)];
            wall = 0.72 + 0.28 * h - 0.22 * smoothstep(0.010, 0.0, min(p.x - x0, x1 - p.x)) * step(p.x, mid);
            float cols = max(1.0, floor((x1 - x0) / w.x));
            float2 size = float2((x1 - x0) / cols, w.y);
            float2 cell = float2((p.x - x0) / size.x, up * RISE / size.y), id = floor(cell);
            float2 d = (abs(fract(cell) - 0.5) - w.zw) * size / px;
            seed = hash21(id + float2(float(i) * 7.0, 19.0));
            window = saturate(0.5 - max(d.x, d.y)) * step(up, top - 0.03) * step(0.075, up);
            height = saturate((id.y + 0.5) * size.y / RISE);
        }
        return float4(wall, window, height, seed);
    }

    // 建築與地面在 p 的光（up > 0 是樓，地面自己處理）。
    inline float3 building_light(texture2d<float> blocks, float2 p, constant GPUAudio &audio, constant RainUniforms &u) {
        float A = u.stage.x;
        float4 b = blocks.sample(linearClamp, float2(p.x / A, p.y));
        float column = clamp(floor(p.x / A * COLUMNS), 0.0, COLUMNS - 1);
        float3 tone = palette3(audio.color, (column + 0.5) / COLUMNS);
        float up = saturate((GROUND - p.y) / RISE);
        // 遠方的城市光害：貼著地平線最亮，把樓影襯出來。
        float3 haze = mix(tone, u.warm.rgb, 0.35) * (0.006 + 0.052 * exp(-up * 3.0)) * (1 - 0.25 * u.light.y);
        float3 c = u.night.rgb * 1.5 + haze * (1 - b.r * 0.82);
        // 樓下的街燈照亮牆腳。
        c += b.r * mix(u.warm.rgb, tone, 0.45) * 0.07 * exp(-up * 7.0);
        // 每扇窗的明暗差很多（窗簾、辦公室、走廊），約三分之一沒人在。
        float dimness = fract(b.a * 7.3);
        float3 glass = mix(tone, u.warm.rgb, b.a > 0.76 ? 0.88 : 0.04);
        c += b.g * step(0.34, b.a) * glass * window_light(u, column, b.b) * (0.18 + 2.3 * dimness * dimness * dimness);
        // 一樓的店面。
        float unit = p.x * 8.0, store = floor(unit), inside = fract(unit);
        float open = step(0.35, hash11(store + 5.0)), tall = 0.040 + 0.014 * hash11(store + 2.0);
        float pane = smoothstep(tall, tall - 0.005, up) * smoothstep(0.005, 0.010, up) * step(0.07, inside) * step(inside, 0.93);
        pane *= 0.45 + 0.55 * step(0.16, fract(inside * 3.0)) * smoothstep(-0.02, tall, up);
        c += open * pane * mix(u.warm.rgb, tone, step(0.66, hash11(store + 9.0))) * (0.16 + 0.42 * hash11(store + 1.0));
        return c;
    }

    constant float FEET = 0.875;
    // 前景的剪影 0…1：四支燈柱，與一個撐傘走過的人。
    inline float figure(float2 p, constant RainUniforms &u) {
        float A = u.stage.x, d = 1e3;
        for (int i = 0; i < 4; i++) {
            float2 lamp = float2(SPOTS[i].x * A, SPOTS[i].y);
            float side = i % 2 == 0 ? 1.0 : -1.0, reach = SPOTS[i].z * 0.42, thick = SPOTS[i].z * 0.030;
            float2 q = float2((p.x - lamp.x) * side, p.y - lamp.y);
            float foot = GROUND + SPOTS[i].z * 0.62 - lamp.y;
            d = min(d, sdSegment(q, float2(reach, 0.02), float2(reach, foot)) - thick * (1 + smoothstep(0.7, 1.0, q.y / foot)));
            d = min(d, sdSegment(q, float2(0, -0.016), float2(reach, 0.02)) - thick * 0.8);
        }
        float2 q = p - float2(u.walker.x * A, FEET);
        // 傘面、傘柄、身體、頭、兩條走動的腿。
        float2 dome = q - float2(0.004, -0.150);
        float ribs = 0.006 * abs(sin(dome.x * 78.0));
        d = min(d, max(length(dome * float2(1, 1.25)) - 0.064, dome.y + ribs));
        d = min(d, sdSegment(q, float2(0.004, -0.225), float2(0.004, -0.10)) - 0.0016);
        d = min(d, sdSegment(q, float2(-0.004, -0.108), float2(-0.006, -0.062)) - 0.0145);
        d = min(d, length(q - float2(-0.003, -0.137)) - 0.0115);
        float stride = 0.016 * u.walker.y;
        d = min(d, sdSegment(q, float2(-0.007, -0.06), float2(-0.006 + stride, -0.002)) - 0.0050);
        d = min(d, sdSegment(q, float2(-0.005, -0.06), float2(-0.006 - stride, -0.002)) - 0.0050);
        return smoothstep(0.0022, -0.0022, d);
    }

    fragment float4 rain_city(FullscreenOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]], constant RainUniforms &u [[buffer(1)]],
                              texture2d<float> blocks [[texture(0)]]) {
        float2 p = float2(in.uv.x * u.stage.x, in.uv.y);
        float gain = u.light.x;
        float veil = figure(p, u);
        if (p.y < GROUND) {
            float3 c = building_light(blocks, p, audio, u) * (1 - veil * 0.94);
            return float4(c * gain, 1);
        }
        // 積水的柏油路：倒影被粗糙的路面橫向打散，越近越碎。
        float depth = (p.y - GROUND) / (1 - GROUND);
        float rough = vnoise(float2(p.x * 9.0, p.y * 120.0)) - 0.5;
        float puddle = smoothstep(0.35, 0.65, vnoise(float2(p.x * 3.1 + 4.0, p.y * 17.0)));
        float2 m = float2(p.x + rough * mix(0.055, 0.018, puddle) * (0.3 + depth), GROUND - (p.y - GROUND) * 2.5);
        float3 c = building_light(blocks, m, audio, u) * mix(0.28, 0.80, puddle) * (1 - 0.45 * depth);
        c += u.night.rgb * 0.8;
        float curb = smoothstep(0.010, 0.0, abs(p.y - GROUND - 0.006));
        c += curb * mix(u.warm.rgb, audio.color[1].rgb, 0.5) * 0.10;
        // 撐傘的人在路面上的倒影與本人。
        c *= 1 - 0.65 * figure(float2(p.x + rough * 0.02, 2 * FEET - p.y), u) * step(FEET, p.y);
        c *= 1 - veil * 0.94;
        return float4(c * gain, 1);
    }

    constant float2 ZOOM_CENTRE = float2(0.5, 0.6);
    // 失焦的背景：在清楚的街道上取一圈樣本；對焦時半徑縮到零。
    fragment float4 rain_backdrop(FullscreenOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]], constant RainUniforms &u [[buffer(1)]],
                                  texture2d<float> city [[texture(0)]]) {
        float A = u.stage.x, blur = 1 - u.stage.y;
        blur *= blur;
        // 對焦時鏡頭輕輕往前推。
        float2 uv = (in.uv - ZOOM_CENTRE) * (1 - 0.035 * u.stage.y) + ZOOM_CENTRE;
        float radius = 0.075 * blur;
        float lod = max(0.0, log2(max(1.0, radius * float(city.get_height()) * 0.55)));
        float3 c = city.sample(mipClamp, uv, level(lod)).rgb;
        if (blur > 0.002) {
            for (int i = 0; i < 10; i++) {
                float a = float(i) * 2.39996, r = sqrt((float(i) + 0.7) / 10.0) * radius;
                c += city.sample(mipClamp, uv + float2(cos(a) / A, sin(a)) * r, level(lod)).rgb;
            }
            c /= 11.0;
        }
        // 對焦時把暗部壓深：牆面沉下去，窗光才亮得起來。
        c = mix(c * c / (c + 0.022), c, blur);
        return float4(c * mix(2.5, 0.55, blur), 1);
    }

    struct Lamp { float4 place; float4 color; float4 info; };

    vertex QuadOut rain_lamp_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant GPUAudio &audio [[buffer(0)]],
                                    constant RainUniforms &u [[buffer(1)]], const device Lamp *lamps [[buffer(2)]], constant float4 &draw [[buffer(3)]]) {
        uint count = uint(draw.y);
        bool mirrored = iid >= count;
        Lamp lamp = lamps[iid % count];
        float A = u.stage.x, focus = draw.x, kind = lamp.info.y;
        float2 p = lamp.place.xy;
        float light = lamp.info.w, soft = lamp.place.z, sharp = lamp.place.w;
        float3 color = lamp.color.rgb;
        if (kind < 0.5) {
            light *= window_light(u, lamp.info.x, lamp.color.a) * 0.62;
            color = mix(color, u.warm.rgb, 0.30 * u.light.z);
            light *= mix(1.0, 0.55, focus);
        } else if (kind < 1.5) {
            float s = max(u.street[int(lamp.info.x)], 0.75 * u.light.y);
            light *= 0.13 + 0.70 * s;
            soft *= 0.90 + 0.17 * min(s, 1.9);
            sharp *= 0.9 + 0.25 * min(s, 1.6);
        } else {
            p.x += u.cars[int(lamp.info.x)];
            light *= 0.75;
        }
        // 張力把光圈推得更開。
        soft *= 1 + 0.28 * u.stage.z;
        float eased = focus * focus * (3 - 2 * focus);
        float radius = max(mix(soft, sharp, eased), 1.1 / draw.z);
        // 半徑變小時亮度集中，但不必完全守恆：光斑本來就畫得比真的亮。
        light *= mix(1.0, kind > 0.5 && kind < 1.5 ? 9.0 : 4.5, eased) * u.light.x;
        float glow = mix(1.0, kind > 0.5 && kind < 1.5 ? 9.0 : 4.0, eased);
        float2 extent = float2(radius * glow * 1.03);
        if (mirrored) {
            p.y = GROUND + (GROUND - p.y) * 0.32 + (kind > 1.5 ? 0.13 : 0.02);
            light *= kind < 0.5 ? 0.16 : 0.34;
            extent *= float2(mix(0.85, 0.8, eased), mix(1.9, 3.2, eased));
        }
        if (draw.w > 0.5) {
            // 底圖已經有對焦的燈：跟著鏡頭一起放大才會重合，對焦時也不重複加亮。
            float2 centre = ZOOM_CENTRE * float2(A, 1);
            p = centre + (p - centre) / (1 - 0.035 * focus);
            light *= 1 - 0.7 * eased;
        }
        QuadOut out;
        float2 corner = quad_corner(vid);
        out.local = corner * glow * 1.03;
        out.position = stage_position(p + corner * extent, A);
        // 貓眼：靠近畫面兩側的光斑被鏡筒切掉一點。
        out.a = float4(color * light, eased);
        out.b = float4((p.x / A - 0.5) * 0.55, (p.y - 0.5) * 0.20, radius * draw.z, mirrored ? 1 : lamp.info.z * 0.5);
        return out;
    }

    fragment float4 rain_lamp(QuadOut in [[stage_in]]) {
        float d = length(in.local), aa = 1.3 / max(in.b.z, 1.0), focus = in.a.w;
        float3 c = in.a.rgb;
        if (in.b.w > 0.9) {
            // 倒影：被路面拉長、打碎的光柱。
            float g = exp(-d * d * mix(2.6, 0.55, focus)) - 0.075 * (1 - focus);
            float broken = 0.55 + 0.9 * vnoise(float2(in.position.x * 0.05, in.position.y * mix(0.09, 0.42, focus)));
            return float4(c * max(g, 0.0) * broken, 1);
        }
        float disc = smoothstep(1.0 + aa * 0.5, 1.0 - aa - 0.03, d);
        disc *= smoothstep(1.0 + aa * 0.5, 0.94 - aa, length(in.local + in.b.xy * 1.1) * 0.90);
        float body = 0.60 + 0.12 * d * d + 0.55 * smoothstep(0.76, 0.95, d);
        float bokeh = disc * body;
        float point = smoothstep(1.1, 0.6, d) + 0.10 * exp(-d * 1.1) + 0.020 / (1 + d * d) * smoothstep(9.0, 3.0, d);
        point *= smoothstep(9.2, 5.0, d);
        return float4(c * mix(bokeh, point, focus), 1);
    }

    """
}
