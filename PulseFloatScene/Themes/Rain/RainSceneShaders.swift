/// 玻璃外面：建築、街道、積水倒影與燈（失焦的光斑和對焦的燈是同一批，只差半徑）。
enum RainSceneShaders {
    static let text = """
    // r 牆面明暗、g 窗、b 窗在整柱裡的高度、a 這扇窗的亂數。
    fragment float4 rain_blocks(FullscreenOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]], constant RainUniforms &u [[buffer(1)]]) {
        float A = u.stage.x;
        float2 p = float2(in.uv.x * A, in.uv.y);
        float pitch = A / COLUMNS, px = 1.0 / max(audio.view.y, 1.0);
        float column = clamp(floor(p.x / pitch), 0.0, COLUMNS - 1);
        float h1 = hash11(column + 11.3), h2 = hash11(column + 47.1);
        float up = (GROUND - p.y) / RISE;                 // 0 地面…1 頂
        float top = 0.80 + 0.26 * h1;
        // 遠處的樓影，填滿樓與樓之間。
        float farTop = 0.42 + 0.36 * vnoise(float2(floor(p.x / pitch * 2.6), 3.7));
        float wall = 0.30 * smoothstep(farTop + 0.01, farTop - 0.01, up);
        float window = 0, seed = 0, height = saturate(up);
        float side = abs(fract(p.x / pitch) - 0.5 - (h2 - 0.5) * 0.08);
        float half_ = 0.40 + 0.07 * h2;
        float roof = top - 0.05 * step(0.24, side) * step(0.5, h1);
        if (up < roof && side < half_ && up > 0) {
            wall = 0.62 + 0.38 * (0.5 + 0.5 * h1) - 0.25 * smoothstep(half_ - 0.06, half_, side);
            float cols = 3 + floor(h2 * 2.0), rows = 0.030 + 0.007 * h1;
            float2 cell = float2((fract(p.x / pitch) - 0.5 + half_) / (2 * half_) * cols, (up * RISE) / rows);
            float2 id = floor(cell), f = fract(cell) - 0.5;
            seed = hash21(id + float2(column * 7.0, 19.0));
            float2 cellPx = float2(2 * half_ * pitch / cols, rows) / px;
            float2 d = (abs(f) - float2(0.31, 0.30)) * cellPx;
            window = saturate(0.5 - max(d.x, d.y)) * step(up, roof - 0.03) * step(0.055, up);
            height = saturate((id.y + 0.5) * rows / RISE);
        } else if (up > 0) {
            // 屋頂的天線。
            wall = max(wall, 0.8 * step(abs(p.x - (column + 0.5) * pitch), px * 0.8) * step(up, top + 0.07 * step(0.62, h2)));
        }
        return float4(wall, window, height, seed);
    }

    // 建築與地面在 p 的光（up > 0 是樓，地面自己處理）。
    inline float3 building_light(texture2d<float> blocks, float2 p, constant GPUAudio &audio, constant RainUniforms &u, float lod) {
        float A = u.stage.x;
        float4 b = blocks.sample(linearClamp, float2(p.x / A, p.y));
        float column = clamp(floor(p.x / A * COLUMNS), 0.0, COLUMNS - 1);
        float3 tone = palette3(audio.color, (column + 0.5) / COLUMNS);
        float up = saturate((GROUND - p.y) / RISE);
        // 遠方的城市光害：貼著地平線最亮，把樓影襯出來。
        float3 haze = mix(tone, u.warm.rgb, 0.35) * (0.012 + 0.070 * exp(-up * 3.4)) * (0.7 + 0.6 * u.light.y);
        float3 c = u.night.rgb * 1.5 + haze * (1 - b.r * 0.82);
        // 樓下的街燈照亮牆腳。
        c += b.r * mix(u.warm.rgb, tone, 0.45) * 0.05 * exp(-up * 7.0);
        float occupied = step(0.26, b.a);
        float3 glass = mix(tone, u.warm.rgb, b.a > 0.80 ? 0.85 : 0.06);
        c += b.g * occupied * glass * window_light(u, column, b.b) * (0.7 + 0.9 * fract(b.a * 7.3)) * 1.5;
        // 一樓的店面。
        float shop = smoothstep(0.052, 0.046, up) * smoothstep(0.004, 0.010, up);
        float pane = step(0.10, fract(p.x * 13.0)) * step(0.25, hash11(floor(p.x * 13.0) + 5.0));
        c += shop * pane * mix(u.warm.rgb, tone, step(0.72, hash11(floor(p.x * 13.0) + 9.0))) * 0.75;
        return c;
    }

    fragment float4 rain_city(FullscreenOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]], constant RainUniforms &u [[buffer(1)]],
                              texture2d<float> blocks [[texture(0)]]) {
        float2 p = float2(in.uv.x * u.stage.x, in.uv.y);
        float gain = u.light.x;
        if (p.y < GROUND) return float4(building_light(blocks, p, audio, u, 0) * gain, 1);
        // 積水的柏油路：倒影被粗糙的路面橫向打散，越近越碎。
        float depth = (p.y - GROUND) / (1 - GROUND);
        float rough = vnoise(float2(p.x * 9.0, p.y * 120.0)) - 0.5;
        float puddle = smoothstep(0.35, 0.65, vnoise(float2(p.x * 3.1 + 4.0, p.y * 17.0)));
        float2 m = float2(p.x + rough * mix(0.055, 0.018, puddle) * (0.3 + depth), GROUND - (p.y - GROUND) * 2.5);
        float3 c = building_light(blocks, m, audio, u, 0) * mix(0.22, 0.62, puddle) * (1 - 0.45 * depth);
        c += u.night.rgb * 0.8;
        float curb = smoothstep(0.010, 0.0, abs(p.y - GROUND - 0.006));
        c += curb * mix(u.warm.rgb, audio.color[1].rgb, 0.5) * 0.10;
        return float4(c * gain, 1);
    }

    // 失焦的背景：在清楚的街道上取一圈樣本；對焦時半徑縮到零。
    fragment float4 rain_backdrop(FullscreenOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]], constant RainUniforms &u [[buffer(1)]],
                                  texture2d<float> city [[texture(0)]]) {
        float A = u.stage.x, blur = 1 - u.stage.y;
        blur *= blur;
        // 對焦時鏡頭輕輕往前推。
        float2 uv = (in.uv - float2(0.5, 0.6)) * (1 - 0.035 * u.stage.y) + float2(0.5, 0.6);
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
        return float4(c * mix(1.0, 0.55, blur), 1);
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
            light *= 0.20 + 0.62 * s;
            soft *= 0.94 + 0.16 * min(s, 1.6);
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
        float point = smoothstep(1.1, 0.6, d) + 0.13 * exp(-d * 0.95) + 0.030 / (1 + d * d) * smoothstep(9.0, 3.0, d);
        point *= smoothstep(9.2, 5.0, d);
        return float4(c * mix(bokeh, point, focus), 1);
    }

    """
}
