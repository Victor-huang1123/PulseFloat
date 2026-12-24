/// 光做的東西：頭燈的光柱、火星、鏡面閃光、光的軌道與枕木、車窗連成的光帶、星塵的環。
enum TrainRailShaders {
    static let text = """
    // centroid：很薄的三角形外插出來的顏色會變成黑點或白點。
    struct TrainGlowOut { float4 position [[position]]; float2 uv [[centroid_perspective]]; float4 color [[centroid_perspective]]; float4 kind [[flat]]; };

    // 頭燈：沿著車頭方向張開的光錐，正對鏡頭時變成一圈光暈。
    vertex TrainGlowOut train_beam_vertex(uint vid [[vertex_id]], uint id [[instance_id]], constant TrainScene &S [[buffer(0)]]) {
        float2 c = float2(vid & 1, vid >> 1);
        float3 toEye = normalize(S.eye.xyz - S.lamp.xyz), dir = S.beam.xyz;
        float facing = dot(toEye, dir);
        TrainGlowOut out;
        out.kind = float4(float(id), S.lamp.w, facing, 0);
        out.uv = float2(c.x, c.y * 2 - 1);
        float3 p;
        if (id == 0) {
            float3 across = normalize(cross(dir, toEye));
            float t = c.x * S.lamp.w;
            p = S.lamp.xyz + dir * t + across * out.uv.y * (0.24 + 0.135 * t);
            out.color = float4(float3(1.0, 0.82, 0.55) * S.light.y * 0.62 * smoothstep(1.0, 0.75, abs(facing)), 0);
        } else {
            float r = (0.75 + 1.5 * smoothstep(0.55, 1.0, facing)) * (0.7 + 0.3 * S.light.y);
            out.uv = c * 2 - 1;
            p = S.lamp.xyz + (S.right.xyz * out.uv.x + S.up.xyz * out.uv.y) * r + toEye * 0.6;
            out.color = float4(float3(1.0, 0.80, 0.50) * S.light.y * (0.35 + 0.65 * smoothstep(-0.2, 0.9, facing)), 0);
        }
        out.position = train_project(p, S);
        return out;
    }
    fragment float4 train_beam_fragment(TrainGlowOut in [[stage_in]], constant TrainScene &S [[buffer(0)]], texture3d<float> noise [[texture(2)]]) {
        constexpr sampler tile(filter::linear, address::repeat);
        if (in.kind.x > 0.5) {
            float r = length(in.uv);
            float ray = exp(-abs(in.uv.y) * 22) * (1 - abs(in.uv.x)) * 0.5;
            return float4(in.color.rgb * (exp(-r * r * 26) * 2.4 + 0.16 * sq(saturate(1 - r)) + ray), 0);
        }
        float t = in.uv.x, y = in.uv.y;
        float n = noise.sample(tile, float3(t * 1.3 - S.water.z, y * 0.18, S.water.w)).r;
        float shape = exp(-y * y * 3.6) * saturate(1 - y * y) * pow(saturate(1 - t), 1.6) * (0.55 + 0.9 * n) / (0.35 + 2.4 * t);
        return float4(in.color.rgb * shape * smoothstep(0.0, 0.015, t), 0);
    }

    // 火星：小鼓與 hi-hat 打在輪軌上；每一下的位置與方向由種子決定。
    vertex TrainGlowOut train_spark_vertex(uint vid [[vertex_id]], uint id [[instance_id]], constant TrainScene &S [[buffer(0)]], constant GPUAudio &A [[buffer(1)]]) {
        float4 hit = A.snaps[id / 18];
        float3 h = hash31(float(id % 18) * 7.7 + floor(hit.w * 997.0));
        float h2 = hash11(float(id) * 3.3 + hit.w * 77.0);
        TrainGlowOut out;
        out.kind = float4(0);
        out.uv = float2(vid & 1, vid >> 1) * 2 - 1;
        float life = 0.18 + 0.36 * h.x, t = hit.x;
        bool on = hit.y > 0.12 && t < life && float(id % 18) < 5 + 13 * hit.y && S.drop.y * smoothstep(0.1, 0.2, S.drop.x) * step(S.drop.x, 2.0) < 0.5;
        int wheel = int(h2 * 3);
        float3 from = float3(17 - 4.75 - 2.0 * wheel, 0.06, 0.80);
        float3 v = float3(-3.0 - 8.0 * h.y, 1.0 + 4.5 * h.z, 0.4 + 2.6 * h2) * (0.55 + 0.6 * hit.y);
        float3 p = from + v * t + float3(0, -9.0 * t * t, 0), q = from + v * (t + 0.035) + float3(0, -9.0 * sq(t + 0.035), 0);
        float4 a = train_project(p, S), b = train_project(q, S);
        float2 along = (b.xy / b.w - a.xy / a.w) * S.size.xy * 0.5, n = normalize(along + float2(1e-3, 0));
        float w = 0.40 * S.back.w, len = max(length(along) * 0.5, w);
        float2 offset = n * out.uv.x * (len + w) + float2(-n.y, n.x) * out.uv.y * w * 1.6;
        out.position = on ? float4((a.xy / a.w + offset * 2 / S.size.xy) * a.w, a.z, a.w) : float4(2, 2, 2, 1);
        out.color = float4(mix(float3(1.0, 0.72, 0.35), float3(1.0, 0.35, 0.08), t / life) * 2.4 * (0.35 + 0.65 * hit.y) * sq(1 - t / life) * min(1.4, S.light.w), 0);
        return out;
    }
    fragment float4 train_dot_fragment(TrainGlowOut in [[stage_in]]) {
        return float4(in.color.rgb * exp(-dot(in.uv, in.uv) * 2.6) * saturate(1.4 - 1.4 * dot(in.uv, in.uv)), 0);
    }

    // hi-hat：玻璃、黃銅與天上星塵的十字閃光。
    vertex TrainGlowOut train_glint_vertex(uint vid [[vertex_id]], uint id [[instance_id]], constant TrainScene &S [[buffer(0)]], constant GPUAudio &A [[buffer(1)]]) {
        float4 hit = A.snaps[id / 6];
        int k = id % 6;
        float3 h = hash31(float(k) * 5.1 + floor(hit.w * 997.0) + 13);
        TrainGlowOut out;
        out.uv = float2(vid & 1, vid >> 1) * 2 - 1;
        out.kind = float4(0);
        float t = hit.x / (0.16 + 0.14 * h.z);
        float w = h.x * 49;
        float3 p = float3(trainCarFront - 42.5 + w * 0.85 + 0.4 + train_slip(S), 2.95 + 0.05 * h.y, 1.45);
        float4 at = train_project(p, S);
        float2 sky = float2(mix(0.06, 0.94, h.x), mix(0.05, 0.42, h.y));
        if (k >= 3) at = float4(sky.x * 2 - 1, 1 - sky.y * 2, 0, 1);
        float r = S.back.w * (2.2 + 4.0 * hit.y) * (k >= 3 ? 0.8 : 1.0) * S.size.y / S.back.w / 155.0;
        float seen = k >= 3 ? S.sky.y : S.presence[int(w) / 40][(int(w) / 10) & 3];
        out.position = hit.y > 0.05 && t < 1 ? float4((at.xy / at.w + out.uv * r * 2 / S.size.xy) * at.w, 0, at.w) : float4(2, 2, 2, 1);
        out.color = float4((k >= 3 ? S.tint[4].rgb * 0.8 + 0.5 : float3(1.0, 0.85, 0.62)) * (0.4 + 0.8 * hit.y) * sq(1 - t) * seen, 0);
        return out;
    }
    fragment float4 train_glint_fragment(TrainGlowOut in [[stage_in]]) {
        float2 u = abs(in.uv);
        float star = exp(-u.x * 5 - u.y * 26) + exp(-u.y * 5 - u.x * 26) + 1.4 * exp(-dot(u, u) * 40);
        return float4(in.color.rgb * star * sq(saturate(1 - max(u.x, u.y))) * 1.6, 0);
    }

    struct TrainPathSample { float4 place, along, up; };
    // 光軌離開橋之後才看得見；車尾過了以後慢慢熄滅，最前端正在鋪設的一段最亮。
    inline float train_rail_fade(float s, constant TrainScene &S) {
        float off = smoothstep(-1.0, 1.5, s) * smoothstep(S.arcs.y - 56, S.arcs.y - 72, s);
        float built = smoothstep(0.0, 1.5, S.rail.x - s), left = exp(min(0.0, s - S.rail.y) / 34);
        return off * built * left * S.rail.z;
    }
    // 貼近鏡頭的光會變成一大片，先淡掉。
    inline float train_near(float3 p, constant TrainScene &S) { return smoothstep(9.0, 30.0, dot(S.eye.xyz - p, S.back.xyz)); }
    // id 0、1 是兩條鋼軌，2 是托著它們的一片微光。
    inline TrainGlowOut train_rail_point(uint vid, uint id, constant TrainScene &S, const device TrainPathSample *P, bool mirrored) {
        TrainPathSample a = P[vid / 2];
        float s = float(vid / 2) * S.arcs.z - S.arcs.w, side = float(vid & 1) * 2 - 1;
        float3 z = cross(a.along.xyz, a.up.xyz);
        float centre = id == 2 ? 0 : (float(id) * 2 - 1) * 0.76;
        float depth = max(1.0, dot(S.eye.xyz - a.place.xyz, S.back.xyz)), pixel = depth / S.eye.w * S.back.w;
        float half_ = id == 2 ? 2.4 : max(0.10, pixel * 0.55);
        float3 p = a.place.xyz + z * (centre + side * half_) - a.up.xyz * 0.06;
        if (mirrored) p.y = 2 * S.water.x - p.y;
        TrainGlowOut out;
        out.position = train_project(p, S);
        out.uv = float2(side, s);
        out.kind = float4(float(id), 0, 0, 0);
        float tip = exp(-max(0.0, S.rail.x - s) / 6.0);
        out.color = float4((S.tint[6].rgb * 1.5 + float3(0.25) + 2.5 * tip) * train_rail_fade(s, S) * train_near(a.place.xyz, S) * (id == 2 ? 0.13 : 1.25), 0);
        return out;
    }
    vertex TrainGlowOut train_rail_vertex(uint vid [[vertex_id]], uint id [[instance_id]], constant TrainScene &S [[buffer(0)]], const device TrainPathSample *P [[buffer(2)]]) {
        return train_rail_point(vid, id, S, P, false);
    }
    // 水面倒影裡的同一條光軌。
    vertex TrainGlowOut train_mirror_rail_vertex(uint vid [[vertex_id]], uint id [[instance_id]], constant TrainScene &S [[buffer(0)]], const device TrainPathSample *P [[buffer(2)]]) {
        return train_rail_point(vid, id, S, P, true);
    }
    fragment float4 train_rail_fragment(TrainGlowOut in [[stage_in]]) {
        return float4(in.color.rgb * (in.kind.x > 1.5 ? sq(saturate(1 - abs(in.uv.x))) : 1 - 0.5 * saturate(sq(in.uv.x))), 0);
    }
    // 枕木：每 1.25 m 一根，依序彈出來。
    vertex TrainGlowOut train_sleeper_vertex(uint vid [[vertex_id]], uint id [[instance_id]], constant TrainScene &S [[buffer(0)]], const device TrainPathSample *P [[buffer(2)]]) {
        // 每根有兩面：平躺的頂面與朝外的側面，光軌側對著鏡頭時也看得出是枕木。
        float s = float(id / 2) * 1.25 + 0.4;
        bool face = id % 2 == 1;
        float x = (s + S.arcs.w) / S.arcs.z;
        int i = int(x);
        TrainPathSample a = P[i], b = P[i + 1];
        float3 at = mix(a.place.xyz, b.place.xyz, x - i), z = cross(a.along.xyz, a.up.xyz);
        float pop = saturate((S.rail.x - s) / 5.0), grow = 0.35 + 0.65 * pop;
        float2 c = float2(vid & 1, vid >> 1) * 2 - 1;
        TrainGlowOut out;
        out.uv = c;
        out.kind = float4(0);
        // 哪一面朝著鏡頭就只看得到那一面；快要側對時淡掉，才不會剩一排尖角。
        float turned = abs(dot(a.up.xyz, normalize(S.eye.xyz - at))), seen = face ? 1 - smoothstep(0.15, 0.5, turned) : smoothstep(0.10, 0.30, turned);
        float3 p = at + z * c.x * 1.25 * grow + (face ? a.up.xyz * c.y * 0.10 : a.along.xyz * c.y * 0.20) - a.up.xyz * (face ? 0.24 : 0.14);
        out.position = train_project(p, S);
        // 正對著鏡頭時枕木擠在一起，加總會變成一團白：依畫面上的間距淡掉。
        float4 here = train_project(at, S), ahead = train_project(at + a.along.xyz * 1.25, S);
        float gap = length((ahead.xy / ahead.w - here.xy / here.w) * S.size.xy * 0.5) / S.back.w;
        out.color = float4((S.tint[6].rgb * 0.75 + 0.10 + 1.1 * (1 - pop)) * train_rail_fade(s, S) * train_near(at, S) * 0.75 * seen * smoothstep(0.4, 3.0, gap), 0);
        return out;
    }
    fragment float4 train_sleeper_fragment(TrainGlowOut in [[stage_in]]) { return float4(in.color.rgb * smoothstep(1.0, 0.6, abs(in.uv.x)), 0); }

    // 車窗連成的光帶：沿著列車經過的路，左右各一條。
    vertex TrainGlowOut train_ribbon_vertex(uint vid [[vertex_id]], uint id [[instance_id]], constant TrainScene &S [[buffer(0)]], const device TrainPathSample *P [[buffer(2)]]) {
        TrainPathSample a = P[vid / 2];
        float s = float(vid / 2) * S.arcs.z - S.arcs.w, side = float(vid & 1) * 2 - 1;
        float3 z = cross(a.along.xyz, a.up.xyz) * (id == 0 ? 1.47 : -1.47);
        float behind = S.arcs.x - s, inside = smoothstep(15.5, 17.0, behind) * smoothstep(58.0, 50.0, behind);
        float trail = smoothstep(52.0, 60.0, behind) * exp(-max(0.0, behind - 56) / 24);
        float half_ = mix(0.50, 0.16, smoothstep(56.0, 110.0, behind));
        TrainGlowOut out;
        out.position = train_project(a.place.xyz + z + a.up.xyz * (2.5 + side * half_), S);
        out.uv = float2(side, s);
        out.kind = float4(0);
        int w = clamp(int((58.0 - behind) / 0.85), 0, 49);
        float level = 0.55 + 0.45 * train_level(w, S);
        float off = smoothstep(1.0, 6.0, s) * smoothstep(S.arcs.y - 2, S.arcs.y - 26, s);
        // 急彎裡車廂走的是弦，光帶走的是弧：彎得太急就只留車窗自己的光。
        uint far_ = uint(S.arcs.y + 2 * S.arcs.w) * 2 - 1;
        float bend = dot(P[max(vid / 2, 7u) - 7].along.xyz, P[min(vid / 2 + 7, far_)].along.xyz);
        inside *= smoothstep(0.93, 0.985, bend);
        out.color = float4(mix(float3(1.0, 0.52, 0.17), S.tint[6].rgb * 1.2 + float3(0.15), smoothstep(60.0, 100.0, behind)) * (inside * 0.8 * level + trail * 1.7) * S.rail.w * off * train_near(a.place.xyz, S), 0);
        return out;
    }

    // 光帶不是一片色塊：幾縷細細的光夾著很淡的底。
    fragment float4 train_ribbon_fragment(TrainGlowOut in [[stage_in]]) {
        float u = clamp(in.uv.x, -1.0, 1.0);
        float strands = exp(-sq((u - 0.72) / 0.10)) + exp(-sq((u + 0.72) / 0.10)) + 0.75 * exp(-sq((u - 0.18 * sin(in.uv.y * 0.21)) / 0.16));
        return float4(in.color.rgb * (strands * 0.95 + 0.16 * sq(1 - u * u)), 0);
    }

    // 星塵的環：先聚成一圈，車頭撞穿的那一刻往外、往鏡頭飛散。
    vertex TrainGlowOut train_ring_vertex(uint vid [[vertex_id]], uint id [[instance_id]], constant TrainScene &S [[buffer(0)]]) {
        float3 h = hash31(float(id) + 0.5), h2 = hash31(float(id) * 1.7 + 91.0);
        float t = S.ring.w, gather = smoothstep(-0.60, -0.10, t), gone = max(0.0, t);
        float a = h.x * TAU + 1.6 * t * (0.6 + 0.8 * h.y) * (t < 0 ? 1 : exp(-gone * 2));
        float3 n = S.axis.xyz, u = normalize(cross(float3(0, 1, 0), n)), v = cross(n, u);
        float spread = pow(h.z, 3.0) * (h2.x < 0.5 ? -1 : 1);
        float fly = (1 - exp(-gone * 3.2)) * (3.0 + 15.0 * h2.y * h2.y);
        float R = S.axis.w * (1 + 0.55 * (1 - gather) * (h2.z + 0.3) + 0.16 * spread) + fly;
        float3 p = S.ring.xyz + (u * cos(a) + v * sin(a)) * R + n * (0.8 * (h2.z - 0.5) + fly * (0.9 * h.y - 0.25));
        TrainGlowOut out;
        out.uv = float2(vid & 1, vid >> 1) * 2 - 1;
        out.kind = float4(0);
        float4 at = train_project(p, S);
        float size = (0.05 + 0.13 * pow(h.y, 5.0)) * S.eye.w / max(at.w, 1.0);
        size = clamp(size, 0.55 * S.back.w, 5.0 * S.back.w);
        bool on = t > -0.6 && t < 0.95 && at.w > 1;
        out.position = on ? float4((at.xy / at.w + out.uv * size * 2 / S.size.xy) * at.w, at.z, at.w) : float4(2, 2, 2, 1);
        float flash = exp(-sq(t / 0.10));
        float3 tone = mix(S.tint[6].rgb * 1.4 + 0.2, mix(S.tint[4].rgb * 2.5 + 0.2, float3(1.0, 0.85, 0.6), h2.x), h.y);
        out.color = float4(tone * gather * (1.1 + 3.5 * flash) * (1 - smoothstep(0.25, 0.95, gone + 0.25 * h2.y)), 0);
        return out;
    }
    // 環本身柔和的光。
    vertex TrainGlowOut train_halo_vertex(uint vid [[vertex_id]], constant TrainScene &S [[buffer(0)]]) {
        float2 c = float2(vid & 1, vid >> 1) * 2 - 1;
        float3 n = S.axis.xyz, u = normalize(cross(float3(0, 1, 0), n)), v = cross(n, u);
        float t = S.ring.w, R = S.axis.w * 1.7 + max(t, 0.0) * 15;
        TrainGlowOut out;
        out.position = train_project(S.ring.xyz + (u * c.x + v * c.y) * R, S);
        out.uv = c;
        out.kind = float4(R, max(t, 0.0), 0, 0);
        float on = smoothstep(-0.55, -0.05, t) * exp(-max(t, 0.0) * 8.0) * (1 + 2.2 * exp(-sq(t / 0.09)));
        out.color = float4((S.tint[6].rgb * 1.2 + 0.15) * on, 0);
        return out;
    }
    fragment float4 train_halo_fragment(TrainGlowOut in [[stage_in]], constant TrainScene &S [[buffer(0)]]) {
        float r = length(in.uv) * in.kind.x, d = r - S.axis.w - in.kind.y * 15;
        float w = 1 + in.kind.y * 5;
        return float4(in.color.rgb * (0.95 * exp(-sq(d / (0.13 * w))) + 0.30 * exp(-abs(d) / (0.8 * w)) * smoothstep(1.0, 0.8, length(in.uv))), 0);
    }
    """
}
