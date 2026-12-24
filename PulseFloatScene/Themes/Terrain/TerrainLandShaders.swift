/// 地面、前緣（雕塑模式是四面切面）與稜線。
enum TerrainLandShaders {
    static let source = """
    struct LandOut {
        float4 position [[position]];
        float3 world;
        float3 spot;      // 高度貼圖的 s、v，離地表多深（切面用）
    };
    // 高度貼圖上一點的世界座標。
    inline float3 land_point(constant Land &L, texture2d<float> field, float s, float v) {
        float d = land_distance(L, v);
        return float3(L.place.x + (s * 2.0 - 1.0) * land_half(L, d), land_field(L, field, s, v).x, -(d + L.place.y));
    }
    vertex LandOut terrain_ground_vertex(uint id [[vertex_id]], uint row [[instance_id]], constant Land &L [[buffer(0)]],
                                         constant float2 &mesh [[buffer(2)]], texture2d<float> field [[texture(0)]]) {
        float s = float(id / 2) / (mesh.x - 1.0), v = (float(row) + float(id & 1)) / (mesh.y - 1.0);
        LandOut out;
        out.world = land_point(L, field, s, v);
        out.spot = float3(s, v, 0.0);
        out.position = L.clip * float4(out.world, 1.0);
        return out;
    }
    // 前緣往下的一面；雕塑模式依序是前、右、後、左。
    vertex LandOut terrain_side_vertex(uint id [[vertex_id]], uint side [[instance_id]], constant Land &L [[buffer(0)]],
                                       constant float2 &mesh [[buffer(2)]], texture2d<float> field [[texture(0)]]) {
        float t = float(id / 2) / (mesh.x - 1.0);
        float2 at = side == 0 ? float2(t, 0.0) : (side == 1 ? float2(1.0, t) : (side == 2 ? float2(1.0 - t, 1.0) : float2(0.0, 1.0 - t)));
        LandOut out;
        out.world = land_point(L, field, at.x, at.y);
        float base = -L.detail.w, top = out.world.y;
        if ((id & 1) != 0) out.world.y = base;
        out.spot = float3(at, top - out.world.y);
        out.position = L.clip * float4(out.world, 1.0);
        return out;
    }

    // 谷裡與遠方的霧：高的地方露出來，低的地方沉進去，後面的山腳才會托出前面的稜線。
    inline float land_mist(constant Land &L, float height, float d) {
        if (L.place.z > 0.0) return 0.55 * exp(-height * 5.0);
        float far = 1.0 - exp(-max(d - 3.2, 0.0) * 0.095), low = exp(-height * mix(3.0, 1.05, far));
        return saturate(low * (0.18 + 1.35 * far) + 0.55 * far * far);
    }
    inline float3 land_air(constant Land &L, float3 way) {
        float turn = atan2(way.x, -way.z), sunny = atan2(L.sun.x, -L.sun.z), away = (turn - sunny) / 0.42;
        return mix(L.mist.rgb, land_sky(L, turn * 0.5 + 0.35), 0.5) * (0.55 + 0.75 * exp(-away * away) * L.sky.x);
    }
    inline float3 land_normal(constant Land &L, texture2d<float> field, float2 at, float2 step) {
        float3 a = land_point(L, field, at.x + step.x, at.y) - land_point(L, field, at.x - step.x, at.y);
        float3 b = land_point(L, field, at.x, at.y + step.y) - land_point(L, field, at.x, at.y - step.y);
        return normalize(cross(a, b));
    }
    inline float4 land_shade(constant Land &L, constant GPUAudio &audio, texture2d<float> field, LandOut in, float3 n) {
        float3 way = normalize(in.world - L.eye.xyz), view = -way;
        float4 here = land_field(L, field, in.spot.x, in.spot.y);
        float D = -in.world.z, d = D - L.place.y, h = here.x, tall = smoothstep(0.05, 1.35 * L.shape.x, h), u = land_frequency(L, in.world.x, D);
        float3 sun = normalize(float3(L.sun.x, max(L.sun.y, 0.0) + 0.42, L.sun.z)), key = normalize(float3(-0.55, 0.62, 0.45));
        float facing = saturate(dot(n, view)), rim = pow(1.0 - facing, 3.0), behind = saturate(dot(n, sun));
        float3 tone = land_tone(L, land_mirror(u)), air = land_air(L, way);
        bool pale = L.low.w > 0.5, glass = L.mood.z > 0.5;
        float3 c = mix(L.ground.rgb, L.summit.rgb, tall);
        float a = mix(L.ground.a, L.summit.a, tall);
        if (pale) {
            float lit = saturate(dot(n, key));
            c *= 0.52 + 0.62 * lit + 0.18 * behind;
            c += (glass ? 0.30 : 0.10) * rim * air + mix(c, L.hot.rgb, 0.5) * (glass ? 0.35 : 0.12) * tall * behind;
        } else {
            c *= 0.65 + 0.9 * behind;
            c += air * rim * (glass ? 0.55 : 0.20) * (0.35 + 0.65 * tall);
        }
        if (glass) {
            // 冰：光從背後的月亮穿過來，越靠近稜線越薄越亮；依頻率帶一點顏色。
            float3 inner = pale ? mix(L.summit.rgb, L.hot.rgb, 0.25 + 0.4 * tall) : tone;
            float thin = tall * tall * (0.35 + 0.65 * behind);
            c = mix(c, inner, thin * (pale ? 0.35 : 0.62));
            float3 half_way = normalize(sun + view);
            float shine = pow(saturate(dot(n, half_way)), 48.0) + 0.5 * pow(saturate(dot(n, normalize(key + view))), 30.0);
            c += (pale ? float3(1.0) : mix(tone, float3(1.0), 0.5)) * shine * 0.55 * (1.0 - 0.5 * L.film.w);
        }
        // 縱向的細線：只幫陡坡交代方向。
        float lane = u * 36.0, width = max(fwidth(lane), 1e-4);
        float strand = saturate(1.0 - abs(fract(lane + 0.5) - 0.5) / (width * L.canvas.z * 0.55)) * saturate(0.30 / width) * smoothstep(0.98, 0.72, n.y);
        float3 stroke = pale ? L.low.rgb : tone;
        float faint = strand * (glass ? 0.10 : 0.20) * exp(-d * 0.10) * (1.0 - L.film.w);
        c = mix(c, stroke, faint);
        // 掃過的光從地底透上來。
        c += mix(L.pulse.rgb, L.hot.rgb, 0.3) * here.y * (glass ? 0.45 : 0.12) * (pale ? 0.55 : 1.0);
        float dark = 1.0 - 0.8 * L.film.w;
        c *= dark;
        float mist = land_mist(L, h, d) * L.mist.w * (0.75 + 0.35 * L.mood.w) * (1.0 - 0.75 * L.film.w);
        return float4(mix(c * a, air, mist), mix(a, land_peak(air), mist));
    }
    fragment float4 terrain_ground_fragment(LandOut in [[stage_in]], constant Land &L [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]],
                                            texture2d<float> field [[texture(0)]]) {
        float2 step = max(fwidth(in.spot.xy) * 0.75, 0.75 / float2(L.detail.x, L.grid.w));
        return land_shade(L, audio, field, in, land_normal(L, field, in.spot.xy, step));
    }
    // 切面：精簡模式的前緣往下淡出；雕塑模式看得到一層層的地層，每一層是一小段過去。
    fragment float4 terrain_side_fragment(LandOut in [[stage_in]], constant Land &L [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]],
                                          texture2d<float> field [[texture(0)]]) {
        float4 here = land_field(L, field, in.spot.x, in.spot.y);
        float under = in.spot.z, D = -in.world.z, u = land_frequency(L, in.world.x, D);
        bool pale = L.low.w > 0.5, block = L.place.z > 0.0;
        float3 tone = land_tone(L, land_mirror(u));
        float3 deep = pale ? mix(L.ground.rgb, L.summit.rgb, 0.45) : L.ground.rgb, c = mix(L.summit.rgb * (pale ? 0.92 : 1.0), deep, smoothstep(0.0, 0.7, under));
        float3 lamp = pale ? L.hot.rgb : mix(tone, L.hot.rgb, 0.35);
        c += lamp * exp(-under * (block ? 5.5 : 6.5)) * (0.13 + 0.5 * here.y + 0.22 * here.w) * (pale ? 0.5 : 1.0) * (1.0 - 0.85 * L.film.w);
        float a = L.ground.a;
        if (block) {
            float3 n = normalize(cross(dfdx(in.world), dfdy(in.world)));
            c *= 0.72 + 0.4 * saturate(abs(n.z) * 0.8 + n.x * 0.35);
            float depth = mix(under, under / max(here.x + L.detail.w, 0.05) * 1.05, 0.65);
            float layer = depth * 9.0 + 0.10 * sin(in.world.x * 3.1 + in.world.z * 2.3), w = max(fwidth(layer), 1e-4);
            float strata = saturate(1.2 - abs(fract(layer + 0.5) - 0.5) / (w * 0.75)) * saturate(0.6 / w) * smoothstep(0.05, 0.2, under);
            c = mix(c, pale ? L.low.rgb : tone, strata * 0.34 * exp(-under * 0.9));
            a = mix(a, 1.0, 0.5);
            return float4(c * a, a);
        }
        // 前緣底下幾道越來越淡的地層，像稜線的回聲。
        float layer = sqrt(under * 7.0) * 1.6, w = max(fwidth(layer), 1e-4);
        float strata = saturate(1.0 - abs(fract(layer + 0.5) - 0.5) / (w * 0.6)) * saturate(0.7 / w) * smoothstep(0.02, 0.08, under);
        c = mix(c, pale ? L.low.rgb : tone, strata * 0.34 * exp(-under * 2.6) * (1.0 - L.film.w));
        a = mix(a, 1.0, 0.75);
        float fade = max(smoothstep(0.30, 0.02, under), smoothstep(-0.20, 0.16, in.world.y)) * smoothstep(-0.26, 0.0, in.world.y);
        return float4(c * a, a) * fade;
    }

    // MARK: 稜線
    struct RidgeOut {
        float4 position [[position]];
        float3 color [[flat]];
        float2 span;      // 離中線幾 px、半寬 px
        float alpha;
    };
    vertex RidgeOut terrain_ridge_vertex(uint id [[vertex_id]], uint index [[instance_id]], constant Land &L [[buffer(0)]],
                                         constant GPUAudio &audio [[buffer(1)]], texture2d<float> field [[texture(0)]]) {
        RidgeOut out;
        out.position = float4(0, 0, -1, 1); out.color = 0; out.span = 0; out.alpha = 0;
        // 第 0 條是此刻的頻譜；其餘每一條固定黏在自己的切片上，跟著大地往後退。
        float gap = L.grid.y / L.flow.z, first = floor(L.flow.x / L.grid.y), order = first - float(index) + 1.0;
        float D = index == 0 ? 0.0 : (L.flow.x - order * L.grid.y) / L.flow.z, d = D - L.place.y;
        float end = L.fan.y + (L.place.z > 0.0 ? 0.0 : L.place.y);
        if (D > end || d < L.fan.x - 1e-4) return out;
        // 遠處的線越來越擠：每次抽掉一半，留下的層級固定黏在切片上。
        float tight = gap * (1.0 / (d * d) + 0.30 / d) / L.up.w * L.canvas.y * 0.5 / L.front.w;
        if (L.place.z > 0.0) tight = gap * 0.7 / 8.5 / L.up.w * L.canvas.y * 0.5 / L.front.w;
        float level = max(0.0, log2((L.mood.z > 0.5 ? 7.0 : 2.7) / max(tight, 1e-4)));
        int whole = int(order) & 511;
        float rank = whole == 0 ? 9.0 : float(ctz(uint(whole)));
        float keep = index == 0 ? 1.0 : saturate(rank + 1.0 - level) * smoothstep(0.0, gap * 1.5, D);
        if (keep <= 0.0) return out;

        float n = L.detail.z - 1.0, s = float(id / 2) / n, v = land_row(L, d), e = 1.0 / n;
        float3 at = land_point(L, field, s, v), next = land_point(L, field, min(s + e, 1.0), v), last = land_point(L, field, max(s - e, 0.0), v);
        float4 here = land_field(L, field, s, v);
        float dv = 0.12 / max(d, 0.5) / log(L.fan.y / max(L.fan.x, 1e-3) + 1e-3);
        if (L.place.z > 0.0) dv = 0.02;
        float crest = saturate((here.x - 0.5 * (land_field(L, field, s, v + dv).x + land_field(L, field, s, v - dv).x)) * 9.0 / (1.0 + 0.1 * D));

        float u = land_mirror(land_frequency(L, at.x, D)), h = here.x / L.shape.x;
        float flash = 0.0;
        for (int i = 0; i < 6; i++) {
            float4 snap = audio.snaps[i];
            if (snap.y <= 0.0) continue;
            float patch = smoothstep(0.42, 0.75, vnoise(float2(u * 9.0 + snap.w * 91.0, D * 1.1 + snap.w * 37.0)));
            flash += snap.y * exp(-snap.x / 0.10) * patch;
        }
        flash *= smoothstep(0.25, 0.9, h) * (0.35 + crest) * L.shape.w * exp(-D * 0.10);
        float haze = L.place.z > 0.0 ? 1.0 : exp(-max(d - 3.0, 0.0) * 0.050);
        float bright = (0.10 + 0.22 * smoothstep(0.05, 1.0, h) + 0.62 * crest * smoothstep(0.08, 0.8, h)) * haze;
        // 月光在稜線上鋪成一條路。
        float away = (atan2(at.x - L.eye.x, d) - atan2(L.sun.x, -L.sun.z)) / 0.20;
        if (L.place.z < 0.5) bright *= 1.0 + 1.1 * exp(-away * away) * L.sky.x * (0.4 + 0.6 * crest);
        if (L.mood.z > 0.5) bright *= 0.42;
        float glow = here.y * 0.8 + here.z * 0.22 * haze + flash * 1.1;
        // 雕塑模式沒有地平線：張力時剩下的那條光是最前面的稜線。
        if (index == 0) { bright = 0.80 + 0.25 * here.w; glow += 0.12 * here.w + (L.place.z > 0.0 ? L.sky.z * 2.0 : 0.0); }
        // 新的山脈：兩壁的線整條亮起來。
        bright = mix(bright, 0.24 + 1.3 * bright, L.film.y);
        bright *= 1.0 - 0.9 * L.film.w;
        float heat = saturate(L.hot.w * smoothstep(0.55, 1.35, h) * (0.15 + 0.85 * crest) + 0.75 * min(glow, 1.0));
        float3 tone = mix(land_tone(L, u), mix(L.hot.rgb, L.pulse.rgb, saturate(here.y)), heat);
        bool pale = L.low.w > 0.5;
        float total = bright + glow * (pale ? 0.8 : 1.15);
        out.color = tone * (pale ? 1.0 + 0.8 * glow : max(1.0, total));
        out.alpha = saturate(total) * keep;

        float4 a = L.clip * float4(last, 1.0), b = L.clip * float4(next, 1.0);
        // 往鏡頭移近一點，線才不會被自己所在的坡面吃掉。
        float3 lift = L.eye.xyz + (at - L.eye.xyz) * (1.0 - 0.012);
        float4 c = L.clip * float4(lift, 1.0);
        float2 px = L.canvas.xy * 0.5, way = (b.xy / max(b.w, 1e-3) - a.xy / max(a.w, 1e-3)) * px;
        way = length(way) > 1e-4 ? normalize(way) : float2(1.0, 0.0);
        float half_px = 0.5 * L.front.w * L.canvas.z * ((index == 0 ? 1.7 : mix(0.82, 0.45, saturate((d - 3.0) / 9.0))) + 0.45 * saturate(glow));
        float reach = half_px + 1.0, side = (id & 1) != 0 ? 1.0 : -1.0;
        c.xy += float2(-way.y, way.x) * side * reach / px * c.w;
        out.position = c;
        out.span = float2(side * reach, half_px);
        return out;
    }
    fragment float4 terrain_ridge_fragment(RidgeOut in [[stage_in]]) {
        float cover = saturate(in.span.y + 0.5 - abs(in.span.x)) * min(1.0, in.span.y * 2.0) * in.alpha;
        return float4(in.color * cover, cover);
    }
    """
}
