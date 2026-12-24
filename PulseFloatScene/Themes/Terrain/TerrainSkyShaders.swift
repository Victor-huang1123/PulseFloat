/// 天空（地平線的光、月亮、極光、張力的光線）、稜線上的火花與閃光、光暈來源與收尾。
enum TerrainSkyShaders {
    static let source = """
    fragment float4 terrain_sky_fragment(FullscreenOut in [[stage_in]], constant Land &L [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]]) {
        float2 p = float2(in.uv.x * 2.0 - 1.0, 1.0 - in.uv.y * 2.0);
        float3 ray = L.front.xyz + L.right.xyz * L.right.w * p.x + L.up.xyz * L.up.w * p.y;
        float flat = max(length(ray.xz), 1e-3), slope = ray.y / flat, turn = atan2(ray.x, -ray.z);
        bool block = L.place.z > 0.0, pale = L.low.w > 0.5;
        // 月亮：以它的方向為軸的切平面座標。
        float3 to = L.sun.xyz, side = normalize(cross(to, float3(0, 1, 0))), top = cross(side, to), way = normalize(ray);
        float ahead = dot(way, to);
        float2 disc = float2(dot(way, side), dot(way, top)) / max(ahead, 1e-3) / L.sun.w;
        float r = ahead > 0.0 ? length(disc) : 1e3;
        float3 tint = land_sky(L, turn * 0.5 + 0.35), c = float3(0.0);
        float a = 0.0;

        // 地平線的光：跟著低音呼吸，月亮那一側最亮。
        float sunny = exp(-pow((turn - atan2(to.x, -to.z)) / 0.36, 2.0));
        float rise = slope > 0.0 ? slope : -slope * 2.5, wide = 0.045 + 0.05 * L.mood.w + 0.05 * sunny * L.sky.x;
        float glow = (0.52 * exp(-rise / wide) + 0.10 * exp(-rise / 0.13)) * (0.42 + 0.75 * sunny * L.sky.x) * L.sky.y * smoothstep(1.0, 0.35, abs(p.x));
        if (block) glow = 0.0;
        glow += (block ? 0.34 : 0.26) * L.sky.x * exp(-max(r - 1.0, 0.0) * 1.3);
        // 光芒：太陽越過山稜的那一刻。
        if (L.sky.w > 0.0) {
            float angle = atan2(disc.y, disc.x);
            float beams = 0.55 * vnoise(float2(angle * 5.0 + 20.0, L.film.x * 0.02)) + 0.45 * vnoise(float2(angle * 13.0 + 70.0, 3.0));
            glow += L.sky.w * smoothstep(0.38, 0.8, beams) * exp(-max(r - 1.0, 0.0) * 0.34) * 1.1;
        }
        float3 air = mix(tint, L.moon.rgb, 0.35 * exp(-max(r - 1.0, 0.0) * 1.6));
        c = air * glow;
        // 極光：很淡的簾幕。
        if (!block && L.canvas.w < 0.5 && L.detail.y > 3.5) {
            float fold = turn * 3.0 + 0.5 * vnoise(float2(turn * 2.0, 4.0 + 0.3 * sin(L.skyLow.w)));
            float curtain = pow(0.5 + 0.5 * sin(fold * 2.3 + sin(L.skyLow.w)), 2.0) * (0.55 + 0.45 * vnoise(float2(turn * 26.0 + 1.5 * sin(L.skyMiddle.w), slope * 3.0)));
            float band = smoothstep(0.03, 0.12, slope) * exp(-max(slope - 0.09, 0.0) * 9.0);
            c += land_sky(L, turn * 0.8 + 0.6 + slope) * curtain * band * (0.20 + 0.5 * audio.bands.y * L.mood.y) * (1.0 - 0.8 * L.film.w) * smoothstep(1.0, 0.5, abs(p.x));
            // 星星：每格最多一顆，高頻打擊時閃一下。
            float2 grid = float2(turn, slope) * 26.0, cell = floor(grid), jitter = hash22(cell + 5.0);
            float star = step(0.62, hash21(cell + 31.0)), size = (0.45 + 0.5 * jitter.x) * L.front.w * L.up.w * 2.0 / L.canvas.y;
            float away = length((fract(grid) - 0.2 - 0.6 * jitter) / 26.0) / size;
            float twinkle = 0.35 + 0.5 * jitter.y + audio.beat.w * step(0.6, hash21(cell + 77.0));
            c += mix(tint, float3(1.0), 0.6) * star * exp(-away * away) * twinkle * smoothstep(0.03, 0.10, slope) * smoothstep(1.15, 1.5, r);
        }
        a = pale ? min(1.0, land_peak(c) * 1.02) : land_peak(c);
        // 月面：上亮下淡，幾塊很淡的暗影。
        float edge = fwidth(r) * 0.9 + 0.004, cover = (1.0 - smoothstep(1.0 - edge, 1.0 + edge, r)) * smoothstep(0.0, 0.25, L.sky.x);
        if (cover > 0.0) {
            float sea = smoothstep(0.40, 0.66, fbm(disc * 1.5 + 3.1, 4));
            float limb = sqrt(saturate(1.0 - r * r));
            float3 face = mix(tint, L.moon.rgb, 0.62 + 0.36 * smoothstep(-0.9, 0.4, disc.y)) * (pale ? 0.90 + 0.12 * limb : 0.80 + 0.22 * limb) * (1.0 - 0.13 * sea * (1.0 - L.sky.w));
            face *= min(1.0, L.sky.x) + 0.55 * L.sky.w;
            float solid = cover * mix(0.35, 1.0, smoothstep(-1.1, -0.1, disc.y));
            c = mix(c, face, solid);
            a = mix(a, 1.0, solid);
        }
        // 張力：地平線上只剩一條顫抖的光。
        if (L.sky.z > 0.0) {
            float tremble = 0.010 * L.sky.z * (sin(turn * 46.0 + L.skyLow.w * 9.0) * sin(turn * 17.0 - L.skyMiddle.w * 7.0)) * exp(-turn * turn * 9.0);
            float off = abs(slope - tremble) * L.canvas.y * 0.5 / L.up.w / L.front.w;
            float taper = exp(-pow(turn / (0.16 + 0.34 * L.sky.z), 4.0));
            float line = exp(-off * off * 0.9) * 2.2 + 0.32 * exp(-off * 0.30);
            float3 ember = mix(L.pulse.rgb, float3(1.0), 0.25) * line * taper * L.sky.z;
            c += ember;
            a = max(a, min(1.0, land_peak(ember)));
        }
        return float4(c, a);
    }

    // MARK: 火花與閃光：每一下高頻打擊各一批，完全由經過的秒數決定
    struct SparkOut {
        float4 position [[position]];
        float2 corner;
        float4 color [[flat]];   // w 1 是十字的閃光、0 是拖尾的火花
    };
    constant int SPARKS = 22;
    constant int GLINTS = 20;
    vertex SparkOut terrain_spark_vertex(uint id [[vertex_id]], uint index [[instance_id]], constant Land &L [[buffer(0)]],
                                         constant GPUAudio &audio [[buffer(1)]], texture2d<float> field [[texture(0)]]) {
        SparkOut out;
        out.position = float4(0, 0, -1, 1); out.corner = 0; out.color = 0;
        int batch = SPARKS + GLINTS, one = int(index) % batch;
        float4 snap = audio.snaps[int(index) / batch];
        bool glint = one >= SPARKS;
        if (snap.y <= 0.0 || (!glint && snap.y < 0.45)) return out;
        float3 dice = hash31(float(one) * 7.13 + snap.w * 911.0);
        float life = glint ? 0.10 + 0.22 * dice.z : 0.32 + 0.40 * dice.z, t = snap.x / life;
        if (t >= 1.0) return out;
        // 三個候選裡挑最高的：閃光與火花都落在稜線上。
        float3 best = float3(0.0, -1.0, 0.0);
        float heat = 0.0;
        for (int k = 0; k < 4; k++) {
            float3 roll = hash31(float(one) * 3.7 + float(k) * 19.3 + snap.w * 571.0);
            float D = glint ? roll.y * roll.y * 11.0 : 0.1 + roll.y * 3.6;
            if (L.place.z > 0.0) D = roll.y * L.fan.y;
            float d = D - L.place.y;
            if (d < L.fan.x) continue;
            float4 spot = land_field(L, field, 0.04 + 0.92 * roll.x, land_row(L, d));
            float3 at = float3(L.place.x + ((0.04 + 0.92 * roll.x) * 2.0 - 1.0) * land_half(L, d), spot.x, -D);
            if (spot.x > best.y) { best = at; heat = spot.x / L.shape.x; }
        }
        if (heat < 0.18) return out;
        float grow = L.place.z > 0.0 ? 0.6 : 1.0;
        float3 speed = float3((dice.x - 0.5) * 1.5, 1.1 + 1.5 * dice.y, (dice.z - 0.3) * 0.8) * grow, now = speed;
        float3 at = best + float3(0, 0.015, 0);
        if (!glint) {
            at += speed * snap.x - float3(0, 2.3 * grow * snap.x * snap.x, 0);
            now -= float3(0, 4.6 * grow * snap.x, 0);
        }
        float3 lift = L.eye.xyz + (at - L.eye.xyz) * 0.985;
        float4 c = L.clip * float4(lift, 1.0), ahead = L.clip * float4(lift + now * 0.02, 1.0);
        float2 px = L.canvas.xy * 0.5, way = (ahead.xy / max(ahead.w, 1e-3) - c.xy / max(c.w, 1e-3)) * px;
        way = !glint && length(way) > 1e-4 ? normalize(way) : float2(1, 0);
        float2 corner = float2(id & 1, id >> 1) * 2.0 - 1.0;
        float size = L.front.w * (glint ? 3.0 + 3.6 * dice.x * snap.y : 1.1) * mix(1.15, 0.7, saturate((c.w - 4.0) / 9.0));
        float2 box = glint ? float2(size) : float2(size * (2.4 + 2.0 * (1.0 - t)), size);
        c.xy += (way * corner.x * box.x + float2(-way.y, way.x) * corner.y * box.y) / px * c.w;
        out.position = c;
        out.corner = corner;
        float fade = glint ? sin(min(1.0, 0.35 + t) * PI) : (1.0 - t) * (1.0 - t * t);
        out.color = float4(mix(L.hot.rgb, float3(1.0), 0.25) * fade * (glint ? 1.5 : 1.9) * min(1.3, 0.4 + 0.7 * L.shape.w) * (glint ? 0.45 + 0.55 * snap.y : 1.0), glint ? 1.0 : 0.0);
        return out;
    }
    fragment float4 terrain_spark_fragment(SparkOut in [[stage_in]]) {
        float2 p = abs(in.corner);
        float shape = in.color.w > 0.5
            ? exp(-dot(p, p) * 22.0) + 0.75 * (exp(-p.y * 26.0) * pow(1.0 - p.x, 2.0) + exp(-p.x * 26.0) * pow(1.0 - p.y, 2.0))
            : saturate(1.0 - p.y * p.y) * pow(saturate(0.5 + 0.5 * in.corner.x), 1.5) * saturate(1.0 - pow(p.x, 6.0));
        float3 c = in.color.rgb * shape;
        return float4(c, saturate(land_peak(c)));
    }

    // MARK: 光暈與收尾
    fragment float4 terrain_bright_fragment(FullscreenOut in [[stage_in]], constant Land &L [[buffer(0)]], texture2d<float> scene [[texture(0)]]) {
        float3 c = scene.sample(linearClamp, in.uv).rgb;
        // 亮色風格的山本身就接近白色，只有稜線的光才算發光。
        bool pale = L.low.w > 0.5;
        return float4(min(c, 4.0) * smoothstep(pale ? 1.02 : 0.62, pale ? 2.0 : 1.5, land_peak(c)), 1.0);
    }
    fragment float4 terrain_finish_fragment(FullscreenOut in [[stage_in]], constant Land &L [[buffer(0)]],
                                            texture2d<float> scene [[texture(0)]], texture2d<float> light [[texture(1)]]) {
        float4 c = scene.sample(linearClamp, in.uv);
        float3 g = 1.0 - exp(-light.sample(linearClamp, in.uv).rgb * (0.40 + 0.30 * L.shape.w));
        c.rgb = softClip(c.rgb + g * (1.0 - 0.45 * saturate(land_peak(c.rgb))));
        c.a = saturate(max(c.a + (1.0 - c.a) * land_peak(g) * 0.85, land_peak(c.rgb) * 0.96));
        float2 size = L.canvas.xy / L.front.w, at = in.uv * size, near = min(at, size - at);
        float edge = smoothstep(0.0, size.x * (L.place.z > 0.0 ? 0.03 : 0.085), near.x) * smoothstep(0.0, size.y * (L.place.z > 0.0 ? 0.05 : 0.13), near.y);
        return dither(c * edge, in.position.xy);
    }
    """
}
