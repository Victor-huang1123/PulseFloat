/// 雲以外的一切：閃電、雨、地面的霧與倒影、洞後面的月亮，以及最後的合成。
extension StormShaders {
    static let sky = """
    // MARK: 閃電
    struct StormSegment {
        float4 line;      // 兩端（單位同上）
        float4 look;      // 兩端半寬、亮度、圖層（0 雲後、1 雲前）
    };
    struct StormBoltOut { float4 position [[position]]; float2 at; float4 line [[flat]]; float4 look [[flat]]; };
    vertex StormBoltOut storm_bolt_vertex(uint id [[vertex_id]], uint instance [[instance_id]],
                                          constant StormSegment *segments [[buffer(0)]], constant StormUniforms &u [[buffer(1)]]) {
        StormSegment s = segments[instance];
        float2 a = s.line.xy, b = s.line.zw, along = b - a;
        float l = length(along);
        along = l > 1e-6 ? along / l : float2(0, 1);
        float pad = max(s.look.x, s.look.y) + 2.0 * u.view.z;
        float2 p = (id & 1 ? b + along * pad : a - along * pad) + float2(-along.y, along.x) * (id & 2 ? pad : -pad);
        StormBoltOut out;
        out.position = float4(p.x / (u.view.x * 0.5), p.y * 2.0 - 1.0, 0, 1);
        out.at = p;
        out.line = s.line;
        out.look = s.look;
        return out;
    }
    // alpha 是覆蓋率、R／G 是兩個圖層的亮度：相接的線段互相覆蓋而不相加，才不會有一節一節的亮點。
    fragment float4 storm_bolt(StormBoltOut in [[stage_in]], constant StormUniforms &u [[buffer(1)]]) {
        float2 pa = in.at - in.line.xy, ba = in.line.zw - in.line.xy;
        float h = saturate(dot(pa, ba) / max(dot(ba, ba), 1e-9));
        float width = mix(in.look.x, in.look.y, h), shown = max(width, u.view.z * 0.55);
        float cover = saturate(0.5 + (shown - length(pa - ba * h)) / u.view.z) * min(1.0, width / shown + 0.15);
        float lit = in.look.z * cover;
        return float4(in.look.w < 0.5 ? lit : 0.0, in.look.w < 0.5 ? 0.0 : lit, 0, cover);
    }

    // MARK: 合成
    inline float4 storm_over(float4 under, float4 top) { return top + under * (1.0 - top.a); }
    // 有色的光：alpha 等於最亮的通道，淺色桌布上仍看得出顏色。
    inline float4 storm_light(float3 c) { c = 1.0 - exp(-c); return float4(c, max(c.r, max(c.g, c.b))); }

    inline float3 cool_glow(float3 tint) { return mix(tint, tint * tint, 0.4); }

    // 一層雨：回傳亮度與被高頻打擊點亮的部分。
    inline float2 storm_rain(float2 q, float columns, float rows, float speed, float key, constant StormUniforms &u, constant GPUAudio &audio) {
        float x = (q.x + q.y * 0.16) * columns, column = floor(x);
        float shift = hash21(float2(column, key));
        float y = q.y * rows + u.phase.z * speed + shift * 17.0, row = floor(y);
        float pick = hash21(float2(column + key * 31.0, fmod(row, 64.0 * speed)));
        float amount = u.phase.w;
        if (pick > amount * 0.62) return 0;
        float along = fract(y), side = (fract(x) - 0.5 - (shift - 0.5) * 0.5) / columns;
        // 停在半空時雨絲縮成一顆珠子。
        float bead = u.mood.y, len = mix(0.55 + 0.3 * shift, 0.0, bead) / rows, w = mix(0.0016, 0.0080, bead) * (0.7 + 0.6 * shift) * (14.0 / columns + 0.55);
        w = max(w, u.view.z * 0.5);
        float down = along / rows - 0.08 / rows - w * 2.0;
        float tail = saturate(down / max(len, 1e-4));
        float d = length(float2(side, down - clamp(down, 0.0, len)));
        float line = smoothstep(w + u.view.z * 0.7, w - u.view.z * 0.7, d) * mix(1.0 - 0.75 * tail, 1.0, bead);
        float spark = 0;
        for (int i = 0; i < 6; i++) {
            float4 s = audio.snaps[i];
            if (s.y > 0) spark += s.y * exp(-s.x / 0.07) * step(0.80, fract(pick * 91.7 + s.w * 7.0 + shift));
        }
        return float2(line, line * spark);
    }

    template <bool T>
    inline float4 storm_view(FullscreenOut in, constant StormUniforms &u, constant StormLight *lights, constant GPUAudio &audio, texture2d<float> cloud,
                             texture2d<float> bolts, texture2d<float> halo, constant StormTouchUniforms *touch, constant float4 *vapour) {
        float2 q = float2((in.uv.x - 0.5) * u.view.x, 1.0 - in.uv.y);
        float base = u.levels.x, ground = u.levels.y;
        float3 tint = storm_tint(u, q.x);
        float4 body = cloud.sample(linearClamp, T ? storm_lean(in.uv, u, *touch) : in.uv);
        body.rgb = softClip(body.rgb);
        float4 result = 0;
        int count = int(u.mood.w);

        // 附近的閃電照亮這裡多少。
        float3 near = 0;
        for (int i = 0; i < count; i++) {
            if (lights[i].color.w < 0.5) continue;
            float foot = mix(lights[i].place.x * u.view.y, lights[i].life.z, saturate((base - q.y) / (base - ground)));
            float2 d = float2(q.x - foot, max(0.0, q.y - base) * 2.0);
            near += lights[i].color.rgb * exp(-dot(d, d) * 22.0);
        }

        // 雨幕：雲底往下掛的一層薄霧，加上三層雨絲。
        float under = smoothstep(ground - 0.05, ground + 0.10, q.y) * (1.0 - smoothstep(base - 0.02, base + 0.05, q.y));
        float sides = 1.0 - smoothstep(0.62, 1.14, abs(q.x + q.y * 0.16) / u.view.y + (vnoise(float2(q.x * 4.0 + q.y * 1.5, 3.0)) - 0.5) * 0.16);
        if (u.phase.w > 0 && q.y < base + 0.06) {
            float veil = fbm(float2((q.x + q.y * 0.16) * 5.0 + u.phase.x * 40.0, q.y * 0.9), 3);
            // 夠深的雨幕也讓閃電在淺色桌布上有東西可以襯。
            float a = under * sides * u.phase.w * (0.34 + 0.62 * veil) * mix(0.55, 1.0, smoothstep(ground, base, q.y));
            result = storm_over(result, float4(u.shade.rgb * 0.95 + near * 0.55, 1) * a);
        }

        // 爆點：洞後面的滿月，與它周圍的光。
        float2 moonward = q - float2(u.hole.x * u.view.y, u.hole.y);
        float away = length(moonward);
        if (u.hole.w > 0) {
            float3 pale = mix(tint, float3(1), 0.70);
            // 洞裡是深夜的天空，淺色桌布上月亮才有東西可以襯。
            float night = smoothstep(u.hole.z * 1.45, u.hole.z * 1.05, away) * smoothstep(0.02, 0.07, u.hole.z);
            result = storm_over(result, float4(u.shade.rgb * 0.45 + tint * 0.05, 1) * night * 0.92);
            result = storm_over(result, storm_light(cool_glow(tint) * u.hole.w * (0.95 * exp(-max(0.0, away - 0.10) * 34.0) + 0.16 * exp(-away * 3.4))));
            const float size = 0.100;
            float disc = smoothstep(u.view.z, -u.view.z, away - size) * smoothstep(0.35, 0.8, u.hole.w);
            if (disc > 0) {
                float2 m = moonward / size;
                float seas = smoothstep(0.36, 0.66, fbm(m * 1.9 + 7.1, 3)), limb = sqrt(max(0.0, 1.0 - dot(m, m)));
                result = storm_over(result, float4(pale * (1.0 - 0.16 * seas) * (0.78 + 0.22 * limb), 1) * disc);
            }
        }

        float2 strike = 0, haze = 0;
        if (u.moon.w > 0) { strike = bolts.sample(linearClamp, in.uv).rg; haze = halo.sample(linearClamp, in.uv).rg; }
        float3 hot = mix(tint, float3(1), 0.72), cool = cool_glow(tint);
        float core = saturate(strike.x);
        // 光暈外圈的 alpha 略大於亮度：淺色桌布上閃電周圍是一道深色的光，芯才不會化掉。
        float4 sheath = storm_light(cool * cool * haze.x * 3.4);
        sheath.a = min(1.0, sheath.a * 1.35);
        // 中性配色沒有色相可以襯，光暈壓暗一點。
        sheath.rgb *= mix(0.68, 1.0, saturate(2.5 * (max3(tint.r, tint.g, tint.b) - min3(tint.r, tint.g, tint.b))));
        result = storm_over(result, sheath);
        result = storm_over(result, float4(mix(cool, hot, core), 1) * core);

        if (u.phase.w > 0 && under > 0) {
            float2 r = storm_rain(T ? storm_slant(q, *touch) : q, 34.0, 2.6, 3.0, 1.0, u, audio) * 0.9;
            r += storm_rain(T ? storm_slant(q, *touch) : q, 58.0, 3.7, 3.0, 2.0, u, audio) * 0.6;
            r += storm_rain(T ? storm_slant(q, *touch) : q, 96.0, 5.0, 2.0, 3.0, u, audio) * 0.38;
            float a = saturate(r.x) * under * sides;
            float3 c = mix(u.shade.rgb * 2.6 + tint * 0.16, float3(0.8), 0.10) + near * 1.3 + tint * r.y * 1.4;
            // 停在半空的雨珠映著洞裡的月光。
            c += mix(tint, float3(1), 0.45) * u.mood.y * (0.22 + 0.80 * u.hole.w * exp(-away * 1.5));
            float front = (length(moonward / float2(u.view.y, 1)) - u.shock.x) / 0.07;
            c += tint * u.shock.z * 1.6 * exp(-front * front);
            result = storm_over(result, float4(softClip(c), 1) * a * 0.75);
        }

        if (T) result = storm_night(result, q, in.uv, u, *touch, vapour);
        result = storm_over(result, body * 0.94);
        if (T) result = storm_over(result, storm_beam(q, in.uv, u, *touch, vapour));

        if (u.hole.w > 0) {
            // 月光穿過洞口的光束：沿著往月亮的方向累加雲沒有遮住的部分。
            float2 toward = -moonward / 14.0, at = q + toward * hash21(in.position.xy);
            float open = 0;
            for (int i = 0; i < 14; i++) {
                float2 r = at - float2(u.hole.x * u.view.y, u.hole.y);
                open += (1.0 - cloud.sample(linearClamp, float2(at.x / u.view.x + 0.5, 1.0 - at.y)).a) * step(length(r), u.hole.z + 0.02) * exp(-i * 0.06);
                at += toward;
            }
            float ray = open / 14.0 * exp(-away * 2.0) * smoothstep(u.hole.z * 0.9, u.hole.z + 0.14, away);
            result = storm_over(result, storm_light(cool * ray * u.hole.w * 1.5));
        }
        if (u.shock.z > 0) {
            float r = (length(moonward / float2(u.view.y, 1)) - u.shock.x);
            // 前緣是一道斷續的水氣，後面拖著很淡的一片。
            float torn = 0.25 + 1.1 * smoothstep(0.35, 0.65, fbm(moonward * 6.0 + 3.0, 2));
            float rim = 0.55 * exp(-r * r / 0.0006) * torn + 0.22 * exp(-r * r / 0.012) * step(r, 0.0);
            result = storm_over(result, storm_light(cool * rim * u.shock.z * 0.8));
        }

        // 雲底爬行的閃電在雲的前面。
        core = saturate(strike.y);
        result = storm_over(result, storm_light(cool * haze.y * 2.2));
        result = storm_over(result, float4(mix(cool, hot, core), 1) * core);

        // 雨珠同時墜地：一整排小水冠。
        if (u.shock.w >= 0 && q.y < ground + 0.12) {
            float lit = 0;
            for (int layer = 0; layer < 3; layer++) {
                float cells = 9.0 + 7.0 * layer, x = q.x * cells, cell = floor(x);
                float2 h = hash22(float2(cell, 5.0 + layer));
                float age = u.shock.w - h.y * 0.10;
                if (age < 0) continue;
                float size = 1.25 - 0.3 * layer, line = ground - 0.052 + 0.020 * layer;
                float2 d = float2((fract(x) - 0.35 - 0.3 * h.x) / cells, q.y - line);
                float ring = length(d * float2(1, 5.5)) - age * 0.20 * size;
                lit += smoothstep(0.0055, 0.0, abs(ring)) * exp(-age / 0.12);
                // 水冠：五滴往外上方拋，再落回來。
                for (int k = -2; k <= 2; k++) {
                    float2 toss = hash22(float2(cell * 7.0 + k, 3.0 + layer));
                    float2 fly = float2((k + toss.x - 0.5) * 0.11 * age, (0.35 + 0.65 * toss.y) * age - 2.3 * age * age) * size;
                    lit += smoothstep(0.0058 * size, 0.0018, length(d - fly)) * smoothstep(0.40, 0.20, age);
                }
            }
            result = storm_over(result, float4(mix(tint, float3(1), 0.35), 1) * saturate(lit) * sides * 0.9);
        }

        // 濕的地面：低霧、上下顛倒的倒影、落點的光與漣漪。
        float depth = ground - q.y;
        float fade = smoothstep(-0.075, 0.0, depth) * smoothstep(ground + 0.01, ground * 0.35, depth) * sides;
        if (fade > 0) {
            float wisp = fbm(float2(q.x * 3.2 + u.phase.x * 9.0, q.y * 17.0 - u.phase.y * 3.0), 3);
            float mirror = max(depth, 0.0);
            float2 to = float2(in.uv.x + (wisp - 0.45) * 0.03, 1.0 - (ground + mirror * 4.2));
            float4 above = cloud.sample(linearClamp, float2(to.x, 1.0 - (base + mirror * 3.0)));
            above.rgb += u.moon.rgb * u.hole.w * (1.0 - above.a) * saturate(1.0 - abs(moonward.x) * 4.0);
            // 雨珠墜地時把霧震起來。
            float burst = u.shock.w >= 0 ? exp(-u.shock.w / 0.22) * saturate(u.shock.w / 0.05) : 0.0;
            float a = saturate(fade * (0.24 + 0.34 * wisp) * (1.0 + 0.9 * burst));
            result = storm_over(result, float4(u.shade.rgb * 1.1 + u.moon.rgb * 0.10 + near * 0.8 + tint * (storm_band(u, q.x) * 0.30 + burst * 0.45), 1) * a);
            float3 wet = above.rgb * 0.30;
            if (u.hole.w > 0) {
                float glade = moonward.x * (9.0 + 26.0 * mirror) + (wisp - 0.45) * 2.2;
                wet += mix(tint, float3(1), 0.4) * u.hole.w * (0.55 * exp(-glade * glade) + 0.10 * exp(-glade * glade * 0.10));
            }
            if (u.moon.w > 0 && depth > 0) {
                float2 m = bolts.sample(linearClamp, to).rg * 0.35 + halo.sample(linearClamp, to).rg;
                wet += cool * m.x * 0.8;
            }
            for (int i = 0; i < count; i++) {
                if (lights[i].color.w != 1.0) continue;
                float2 d = float2(q.x - lights[i].life.z, (q.y - ground + 0.012) * 6.0);
                float r = length(d), age = lights[i].life.x;
                wet += lights[i].color.rgb * exp(-r * r * 90.0) * 1.6;
                float ring = (r - 0.05 - age * 1.5) / 0.022;
                wet += tint * lights[i].life.y * exp(-ring * ring) * exp(-age * 6.5) * 0.9;
            }
            result = storm_over(result, storm_light(wet) * fade);
        }

        result *= edge_mask(in.position.xy * u.view.z / u.view.w, float2(u.view.x, 1.0) / u.view.w, 14.0);
        return dither(result, in.position.xy);
    }
    fragment float4 storm_scene(FullscreenOut in [[stage_in]], constant StormUniforms &u [[buffer(0)]], constant StormLight *lights [[buffer(1)]],
                                constant GPUAudio &audio [[buffer(2)]], texture2d<float> cloud [[texture(0)]], texture2d<float> bolts [[texture(1)]],
                                texture2d<float> halo [[texture(2)]]) {
        return storm_view<false>(in, u, lights, audio, cloud, bolts, halo, nullptr, nullptr);
    }
    fragment float4 storm_scene_touch(FullscreenOut in [[stage_in]], constant StormUniforms &u [[buffer(0)]], constant StormLight *lights [[buffer(1)]],
                                      constant GPUAudio &audio [[buffer(2)]], constant StormTouchUniforms &touch [[buffer(3)]],
                                      constant float4 *vapour [[buffer(4)]], texture2d<float> cloud [[texture(0)]], texture2d<float> bolts [[texture(1)]],
                                      texture2d<float> halo [[texture(2)]]) {
        return storm_view<true>(in, u, lights, audio, cloud, bolts, halo, &touch, vapour);
    }

    """
}
