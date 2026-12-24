/// 會飛的燈：前排與脫手的燈由 CPU 給位置；遠方緩緩上升的小燈與爆點的燈海是盞號與時間的函數。
enum LanternFlightShaders {
    static let source = """
    vertex LanternOut lantern_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant LanternFrame &f [[buffer(0)]],
                                     constant LanternLight *lights [[buffer(1)]]) {
        return lantern_place(lights[iid], vid, f);
    }

    // 水面的倒影：以竹圈下方的水線鏡射，垂直拉長。
    struct LanternMirrorOut { float4 position [[position]]; float2 q; float4 body [[flat]]; float4 look [[flat]]; float fade [[flat]]; };
    vertex LanternMirrorOut lantern_mirror_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant LanternFrame &f [[buffer(0)]],
                                                  constant LanternLight *lights [[buffer(1)]]) {
        LanternLight l = lights[iid];
        float water = f.sparkle.z + 0.012, size = l.place.z;
        // 飛得越高倒影越往下、越淡。
        float top = water + (water - l.place.y) * 0.42;
        LanternMirrorOut out;
        float2 corner = float2(float(vid & 1), float(vid >> 1));
        float2 q = float2(l.place.x + (corner.x - 0.5) * size * 1.5, mix(top - 0.03, top + size * 1.15 + 0.03, corner.y));
        out.position = float4(l.air.x > 0.002 && top < 1.0 ? lantern_clip(q, f) : float2(-9), 0, 1);
        out.q = q;
        out.body = float4(l.place.x, top, size, water);
        out.look = l.look;
        out.fade = l.air.x * exp(-(top - water) * 2.6);
        return out;
    }
    fragment float4 lantern_mirror(LanternMirrorOut in [[stage_in]], constant LanternFrame &f [[buffer(0)]]) {
        float2 q = in.q;
        float row = 1.0 / (0.05 + max(0.0, q.y - f.sparkle.w)), near = saturate((q.y - in.body.w) / 0.18);
        float slow = sin(row * 5.0 + q.x * 3.0 + f.clock.y) + sin(row * 8.6 - q.x * 4.7 + f.clock.z + 1.3);
        float fine = sin(q.x * 9.0 + row * 46.0 - f.clock.y * 2.0) + 0.6 * sin(q.x * 14.0 - row * 71.0 + f.clock.z * 3.0);
        float ruffle = 0.55 + 0.45 * f.fire.z;
        float2 p = float2((q.x - in.body.x + (slow * 0.006 + fine * 0.007) * (0.4 + near) * ruffle) / in.body.z,
                          (q.y - in.body.y + fine * 0.006) / (in.body.z * 1.15));
        float4 c = lantern_far(p, in.look.y, f.paper[int(in.look.w) % 6].rgb, f.flame.rgb, 0.09);
        float strip = 0.72 + 0.28 * fine;
        return float4(c.rgb, 0.75) * (c.a * in.fade * 0.62 * strip * smoothstep(in.body.w - 0.004, in.body.w + 0.012, q.y));
    }

    // 遠方的小燈：從谷底升起，越升越遠、越小，最後融進星空。
    vertex LanternOut lantern_drift_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant LanternFrame &f [[buffer(0)]]) {
        float3 h = hash31(float(iid) * 1.71 + 5.0), k = hash31(float(iid) * 2.33 + 41.0);
        float t = fract(f.clock.x / TAU + h.x);
        float rise = 1.0 - pow(1.0 - t, 1.5);
        float spread = (h.y - 0.5) * (0.55 + 1.9 * k.x * k.x);
        float far = mix(1.0, 0.20 + 0.18 * k.y, rise);
        LanternLight l;
        float size = 0.034 * (0.55 + 0.75 * k.z * k.z) * far;
        float sway = sin(f.clock.y + h.z * TAU) * 0.006 * far;
        l.place = float4(f.camera.y * 0.85 + spread * (1.0 + 0.55 * rise) + sway, mix(0.660, 0.05 + 0.34 * k.y * k.y + 0.05 * abs(spread), rise) + f.camera.x * mix(0.85, 0.30, rise),
                         size, sin(f.clock.y + h.z * TAU + 1.0) * 0.10);
        float lit = saturate(f.fire.x) * (0.62 + 0.22 * sin(f.clock.z * 2.0 + k.x * TAU));
        l.look = float4(h.z * TAU, lit * mix(1.0, 0.72, rise), 0, floor(k.y * 5.99));
        float gone = smoothstep(h.z * 0.6, h.z * 0.6 + 0.4, f.fire.y * 1.05);
        float cleared = f.drop.x < 0.0 ? 1.0 : smoothstep(0.55, 0.25, f.drop.x) + smoothstep(1.75, 2.35, f.drop.x);
        l.air = float4(smoothstep(0.0, 0.05, t) * smoothstep(1.0, 0.72, t) * (1.0 - gone) * cleared, 0, 0.12 + 0.35 * rise, 0.3);
        return lantern_place(l, vid, f);
    }

    // 月面的明暗：幾塊月海。
    inline float lantern_maria(float2 m) {
        float dark = 0.95 * exp(-dot((m - float2(-0.34, -0.30)) / float2(0.30, 0.25), (m - float2(-0.34, -0.30)) / float2(0.30, 0.25)));
        dark += 0.90 * exp(-dot((m - float2(0.14, -0.26)) / float2(0.20, 0.19), (m - float2(0.14, -0.26)) / float2(0.20, 0.19)));
        dark += 0.85 * exp(-dot((m - float2(0.36, -0.02)) / float2(0.20, 0.23), (m - float2(0.36, -0.02)) / float2(0.20, 0.23)));
        dark += 0.85 * exp(-dot((m - float2(-0.56, 0.12)) / float2(0.22, 0.34), (m - float2(-0.56, 0.12)) / float2(0.22, 0.34)));
        dark += 0.55 * exp(-dot((m - float2(-0.20, 0.30)) / float2(0.26, 0.17), (m - float2(-0.20, 0.30)) / float2(0.26, 0.17)));
        dark += 0.60 * exp(-dot((m - float2(0.68, -0.24)) / float2(0.10, 0.13), (m - float2(0.68, -0.24)) / float2(0.10, 0.13)));
        return 1.0 - 0.72 * min(1.0, dark);
    }
    // 光的河：從月亮流出，在天上折兩道彎，流進山谷的開口。
    inline float2 lantern_river(float q, float mouth, float lift) {
        float2 a = float2(0.0, 0.50), b = float2(-1.55, 0.02), c = float2(1.30, 0.20), d = float2(mouth, 0.60 + lift * 0.62);
        float r = 1.0 - q;
        return a * r * r * r + b * 3.0 * r * r * q + c * 3.0 * r * q * q + d * q * q * q;
    }

    // 爆點的燈海：同一批燈依序離地、散進夜空、聚成滿月、流成一條河。
    vertex LanternOut lantern_sea_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant LanternFrame &f [[buffer(0)]]) {
        float a = f.drop.x, count = f.drop.w, n = float(iid) / count, asp = f.view.z;
        float3 h = hash31(float(iid) * 1.37 + 3.0), k = hash31(float(iid) * 2.11 + 91.0);
        // 離地：谷底到處都是人，每個人手上都有一盞；近的在兩岸，遠的在坡上。
        float close = pow(n, 2.4), depth = mix(0.05, 0.62, close);
        float2 ground = float2((h.x - 0.5) * asp * 1.06, mix(0.655, 0.80, close) - 0.10 * h.y * h.y * (1.0 - close));
        ground.y += f.camera.x * mix(0.85, 1.25, close);
        // 燈海：視野裡均勻散開，鏡頭往前飛所以近的往外擴、越來越大。
        float ahead = 1.0 / (1.0 - 0.62 * lantern_ease(0.25, 1.25, a) * (0.25 + 0.75 * close));
        float2 sea = float2((k.x - 0.5) * asp * 1.16, k.y * 1.16 - 0.08);
        sea = float2(0, 0.46) + (sea - float2(0, 0.46)) * mix(0.92, ahead, 0.75);
        sea.y += 0.20 * (0.55 - a) * (0.4 + close);
        float launch = 0.015 + 0.20 * h.z * (1.0 - 0.6 * close), e = lantern_glide(launch - 0.10, launch + 0.52, a);
        float2 at = mix(ground, sea, float2(e * e * (3.0 - 2.0 * e), e));
        float size = 0.165 * depth * mix(0.72, ahead, e);
        // 聚成滿月：外圈的繞進來，內圈的先到。
        float reach = sqrt((float(iid) * 0.754877666 - floor(float(iid) * 0.754877666)) * 0.985 + 0.004);
        float2 m = reach * float2(cos(h.x * TAU), sin(h.x * TAU));
        float g = lantern_glide(0.80 + 0.10 * k.z, 1.22 + 0.06 * reach, a);
        float breath = 1.0 + 0.025 * sin(PI * saturate((a - 1.20) / 0.40));
        float2 centre = float2(0, 0.5), from = at - centre, spot = m * 0.415 * breath;
        float swirl = 1.5 * g * (1.0 - g) * 2.0;
        float2 mixed = mix(from, spot, g);
        at = centre + float2(mixed.x * cos(swirl) - mixed.y * sin(swirl), mixed.x * sin(swirl) + mixed.y * cos(swirl));
        float disc = 0.0215 * sqrt(2400.0 / count) * (0.85 + 0.3 * k.x);
        size = mix(size, disc, g);
        float maria = mix(1.0, lantern_maria(m) * (1.05 - 0.25 * reach * reach), g);
        // 流成河：從左側的邊緣開始剝落。
        float order = saturate(0.5 + 0.5 * dot(m, normalize(float2(1.0, 0.45))) + 0.10 * (k.y - 0.5));
        float start = 1.46 + 0.36 * order, r = saturate((a - start) / 0.52), flow = r * r * (1.6 - 0.6 * r);
        float2 bed = lantern_river(flow, f.camera.y, f.camera.x) + (h.yz - 0.5) * float2(0.30, 0.17) * pow(1.0 - flow, 1.2) * smoothstep(0.0, 0.3, flow);
        at = mix(at, bed, lantern_ease(0.0, 0.42, r));
        size *= mix(1.0, 0.24, flow) * (1.0 + 0.9 * sin(PI * saturate(flow * 1.6)) * k.z);
        maria = mix(maria, 1.0, lantern_ease(0.0, 0.35, r));

        LanternLight l;
        float sway = sin(f.clock.y * 2.0 + h.z * TAU) * (1.0 - g);
        l.place = float4(at.x + sway * 0.02 * depth, at.y, size, sway * 0.12);
        float catch_ = 1.35 - 0.45 * lantern_ease(0.0, 0.5, a);
        l.look = float4(h.y * TAU, (0.55 + 0.45 * k.z) * catch_ * maria + f.drop.z * 0.25, floor(k.x * 11.99), floor(k.y * 5.99));
        float gone = smoothstep(0.80, 1.0, r);
        // 太近的燈只留給專門走位的那幾盞。
        l.air = float4(1.0 - gone, 0.0022 * lantern_ease(0.35, 0.62, depth) * e * (1.0 - g), (0.42 - 0.40 * close) * (1.0 - g), 0.30);
        return lantern_place(l, vid, f);
    }

    // 擦過鏡頭的燈：每一盞有自己的時刻與方位，由遠而近掠過；很近時稍微失焦。
    vertex LanternOut lantern_pass_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant LanternFrame &f [[buffer(0)]]) {
        const float4 lane[10] = {
            float4(0.62, 0.02, 0.86, 2), float4(-0.40, 0.10, 0.66, 0), float4(-0.78, -0.10, 0.98, 3), float4(0.30, -0.10, 0.74, 9),
            float4(-0.22, -0.16, 0.92, 5), float4(0.90, 0.16, 0.70, 7), float4(-0.95, 0.12, 0.78, 6), float4(0.42, 0.18, 1.06, 1),
            float4(-0.58, 0.20, 1.10, 8), float4(0.16, 0.16, 0.60, 4) };
        float4 way = lane[iid % 10];
        float3 h = hash31(float(iid) * 5.3 + 2.0);
        float t = saturate((f.drop.x - way.z + 0.62) / 0.74), z = mix(3.2, 0.24, t);
        LanternLight l;
        float2 at = float2(0, 0.56) + way.xy * float2(0.58, 0.62) / z;
        float size = 0.20 / z;
        l.place = float4(at.x, at.y + size * 0.5 + 0.10 * (1.0 - t), size, 0.10 * sin(h.x * TAU + f.drop.x * 2.4));
        l.look = float4((h.y - 0.5) * 0.7 + 0.5 * (f.drop.x - way.z), 0.92 + 0.3 * f.drop.z, way.w, float(iid % 5));
        float alpha = smoothstep(0.0, 0.22, t) * smoothstep(1.0, 0.94, t);
        l.air = float4(alpha, 0.0050 * smoothstep(0.55, 0.26, z), 0.25 * smoothstep(1.2, 3.0, z), 0.40);
        return lantern_place(l, vid, f);
    }

    // 仙女棒：每一下小鼓在岸上點著一兩支，火花由棒頭向外噴、被重力拉彎。
    struct LanternSparkOut { float4 position [[position]]; float2 p; float3 color [[flat]]; };
    vertex LanternSparkOut lantern_spark_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant LanternFrame &f [[buffer(0)]],
                                                constant GPUAudio &audio [[buffer(1)]]) {
        const uint each = 26;
        float4 hit = audio.snaps[(iid / each) % 6];
        float id = float(iid % each);
        LanternSparkOut out;
        out.position = float4(-9, -9, 0, 1);
        out.p = float2(0);
        out.color = float3(0);
        float power = saturate((hit.y - 0.22) / 0.6);
        float3 h = hash31(id * 3.7 + hit.w * 211.0);
        float life = 0.16 + 0.30 * h.z, t = hit.x / life;
        if (power <= 0.0 || t >= 1.0) return out;
        // 種子每一下都不同：位置落在兩盞燈之間。
        float x = (fract(hit.w * 3.0 + 0.13) - 0.5) * (f.view.z - 0.5);
        float2 tip = float2(x, f.sparkle.z - 0.050);
        float angle = h.x * TAU, speed = (0.20 + 0.55 * h.y) * (0.45 + 0.55 * power) * (0.6 + 0.4 * f.view.z / 2.6);
        float travel = (1.0 - exp(-t * 2.6)) / 2.6 * life * 2.2;
        float2 dir = float2(cos(angle), -abs(sin(angle)) * 0.85 - 0.10);
        float2 head = tip + dir * speed * travel * 1.25 + float2(0, 0.55 * hit.x * hit.x);
        float2 lane_ = normalize(dir * speed * exp(-t * 2.6) + float2(0, 1.1 * hit.x));
        float2 side = float2(-lane_.y, lane_.x), c = float2(float(vid & 1) * 2.0 - 1.0, float(vid >> 1) * 2.0 - 1.0);
        float long_ = 0.004 + 0.016 * (1.0 - t) * power, wide = max(f.view.w * 0.9, 0.0016);
        if (id < 1.0) { head = tip; lane_ = float2(1, 0); side = float2(0, 1); long_ = wide = 0.011 * power * (1.0 - t); }
        float2 q = head + lane_ * c.x * long_ + side * c.y * wide;
        out.position = float4(lantern_clip(q, f), 0, 1);
        out.p = c;
        out.color = mix(float3(1.0, 0.93, 0.72), f.flame.rgb, t) * (1.0 - t * t) * power * 1.2;
        return out;
    }
    fragment float4 lantern_spark(LanternSparkOut in [[stage_in]]) {
        float a = saturate(1.0 - dot(in.p, in.p));
        float3 c = in.color * a * (1.0 + a);
        return float4(min(c, 1.0), saturate(max(c.r, max(c.g, c.b))));
    }
    """
}
