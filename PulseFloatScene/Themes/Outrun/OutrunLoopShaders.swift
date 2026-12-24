/// 爆點：車子的路徑（彈射 → 迴圈 → 回到地面）、捲成迴圈的路面、兩條光帶、火花與光暈，全部是爆點秒數的函數。
enum OutrunLoopShaders {
    /// 其他著色器也要知道車在哪裡，所以路徑另外放在最前面。
    static let path = """
    struct OutrunPose { float3 at, forward, up; };
    constant float outrunRing = 7.6;         // 迴圈半徑
    constant float outrunShift = 4.6;        // 出口比入口遠多少，進出的路才不會重疊
    constant float outrunEnter = 0.36, outrunLeave = 1.62, outrunHome = 2.22;
    constant float3 outrunGate = float3(0.0, 0.0, 16.5);

    // 捲路面：curl 0 是往前的直路，1 是閉合的圓；s 是弧長。
    inline OutrunPose outrun_curl(float s, float curl) {
        float turn = mix(PI * 0.5, 0.10, smoothstep(0.0, 0.8, curl)), k = max(curl, 1e-3) / outrunRing, a = s * k;
        float3 h = float3(cos(turn), 0, sin(turn)), n = float3(-h.z, 0, h.x), up = float3(0, 1, 0);
        OutrunPose p;
        p.at = outrunGate + (h * sin(a) + up * (1 - cos(a))) / k + n * outrunShift * (s / (TAU * outrunRing) - 0.5) * curl;
        p.forward = normalize(h * cos(a) + up * sin(a) + n * outrunShift / (TAU * outrunRing) * curl);
        p.up = up * cos(a) - h * sin(a);
        return p;
    }
    inline float3 outrun_bezier(float3 a, float3 b, float3 c, float3 d, float t, thread float3 &tangent) {
        float u = 1 - t;
        tangent = (b - a) * u * u + (c - b) * 2 * u * t + (d - c) * t * t;
        return a * u * u * u + b * 3 * u * u * t + c * 3 * u * t * t + d * t * t * t;
    }
    // 車（四輪中央的地面）在爆點後 age 秒的位置與方向。
    inline OutrunPose outrun_pose(float age, constant OutrunScene &S) {
        OutrunPose p;
        float3 home = float3(S.car.x, 0, outrunCarZ), ahead = float3(sin(S.car.y), 0, cos(S.car.y));
        p.at = home; p.forward = ahead; p.up = float3(0, 1, 0);
        if (S.drop.y <= 0 || age >= outrunHome) { return p; }
        if (age < outrunEnter) {
            OutrunPose gate = outrun_curl(0, 1);
            float t = age / outrunEnter;
            t = t * (0.42 + 0.58 * t);
            float3 way;
            p.at = outrun_bezier(home, home + ahead * 5.0, gate.at - gate.forward * 3.0 - ahead * 1.5, gate.at, t, way);
            p.forward = normalize(way);
        } else if (age < outrunLeave) {
            // 上坡變慢、下坡變快；正上方剛好在一秒。
            float u = (age - outrunEnter) / (outrunLeave - outrunEnter);
            p = outrun_curl((u + 0.16 / TAU * sin(TAU * u)) * TAU * outrunRing, 1);
        } else {
            OutrunPose gate = outrun_curl(TAU * outrunRing, 1);
            float u = (age - outrunLeave) / (outrunHome - outrunLeave), t = 1 - pow(1 - u, 2.4);
            float3 way;
            p.at = outrun_bezier(gate.at, gate.at + gate.forward * 6.0, home + float3(1.6, 0, 6.5), home, t, way);
            p.forward = normalize(mix(gate.forward, ahead, smoothstep(0.0, 0.62, u)));
        }
        return p;
    }
    inline float3 outrun_place(OutrunPose p, float3 local) { return p.at + cross(p.up, p.forward) * local.x + p.up * local.y + p.forward * local.z; }
    """

    static let text = """
    // MARK: 離開地面的路
    struct OutrunRoadOut {
        float4 position [[position]];
        float2 uv;               // 橫向（公尺）、沿路（公尺）
        float4 look;             // 可見度、到車的距離、半寬、受光
        float3 car [[flat]];
        float3 world;
        float flow;
    };
    vertex OutrunRoadOut outrun_road_vertex(uint id [[vertex_id]], constant OutrunScene &S [[buffer(0)]]) {
        float t = float(id / 2) / 220.0, side = id & 1 ? 1.0 : -1.0, curl = S.drop.z, ring = TAU * outrunRing;
        const float lead = 9.0, tail = 9.0;
        float s = t * (ring + lead + tail) - lead;
        OutrunPose p, gate = outrun_curl(0, curl);
        float width = 2.35;
        if (s < 0) {
            float3 way, from = float3(outrunRoadX, 0, outrunGate.z - 9.0);
            float u = 1 + s / lead;
            p.at = outrun_bezier(from, from + float3(0, 0, 5), gate.at - gate.forward * 3.0 - float3(0, 0, 1), gate.at, u, way);
            p.forward = normalize(way);
            p.up = float3(0, 1, 0);
            width = mix(3.4, width, smoothstep(0.0, 1.0, u));
        } else {
            p = outrun_curl(min(s, ring), curl);
            p.at += p.forward * max(s - ring, 0.0);
        }
        float3 across = cross(p.up, p.forward), at = p.at + across * side * width + p.up * 0.02;
        OutrunPose car = outrun_pose(S.drop.x, S);
        OutrunRoadOut out;
        out.position = outrun_project(at, S);
        // 路面的圖樣也跟著里程退後（週期都能整除 24 公尺）。
        out.uv = float2(side * width, s);
        out.flow = s + S.road.x;
        // 路由入口往前長出來，尾端與入口都融進黑暗。
        float grow = smoothstep(0.0, 1.0, curl) * (ring + tail + 6.0);
        out.look = float4(smoothstep(mix(-5.0, -1.0, curl), mix(1.5, 3.0, curl), s) * smoothstep(ring + tail, ring + 1.0, s) * smoothstep(grow, grow - 8.0, s) * smoothstep(0.02, 0.22, curl),
                          0, width, saturate(0.5 + 0.5 * p.up.y));
        out.car = car.at;
        out.world = at;
        return out;
    }
    fragment float4 outrun_road_fragment(OutrunRoadOut in [[stage_in]], bool front [[front_facing]], constant OutrunScene &S [[buffer(0)]], constant GPUAudio &A [[buffer(1)]]) {
        float side = abs(in.uv.x), half_ = in.look.z, px = fwidth(in.uv.x), pz = fwidth(in.uv.y);
        float a = in.look.x;
        if (a < 0.004) { discard_fragment(); }
        float rail = abs(half_ - 0.10 - side), edge = outrun_line(rail, 0.045, px), glow = exp(-rail / 0.22);
        float rib = outrun_line(outrun_near(in.flow, 2.0), 0.03, pz);
        float dash = outrun_line(side, 0.05, px) * smoothstep(pz, -pz, abs(fract(in.flow / 4.0) * 4.0 - 2.0) - 0.8);
        float gap = distance(in.world, in.car);
        float heat = exp(-gap * gap / 5.0);
        // 大鼓：兩道光由圈底往兩側爬上去，在頂端會合。
        float run = 0, climb = min(in.uv.y, TAU * outrunRing - in.uv.y);
        for (int i = 0; i < 6; i++) {
            float4 k = A.kicks[i];
            if (k.y <= 0 || k.x > 0.9) { continue; }
            float d = climb - (k.x + 0.02) * 52.0;
            run += 2.6 * k.y * k.y * (0.4 + 0.6 * S.mood.y) * exp(d < 0 ? d / 5.0 : -d / 0.8) * exp(-k.x / 0.6);
        }
        // 光先跑完一整圈，車才追上去；車回到入口時整圈再亮一次。
        float chase = in.uv.y - (S.drop.x - 0.10) * 105.0;
        run += 2.2 * exp(chase < 0 ? chase / 9.0 : -chase / 1.2) + 1.1 * smoothstep(1.48, 1.62, S.drop.x) * exp(-max(S.drop.x - 1.62, 0.0) / 0.14);
        float3 c = S.color[0].rgb * 0.55 + S.color[1].rgb * 0.12 * in.look.w + S.color[4].rgb * 0.10 * smoothstep(0.7, 0.0, in.look.w);
        c += S.color[5].rgb * (rib * 0.75 + 0.04) * (0.7 + 2.0 * run + 3.0 * heat);
        c += S.color[9].rgb * (edge * (2.2 + 2.0 * run) + glow * 0.22);
        c += (S.color[9].rgb + S.color[5].rgb) * run * 0.16;
        c += S.color[3].rgb * dash * 0.55;
        c += S.color[7].rgb * heat * 0.9;
        c *= 1 - 0.75 * exp(-gap * gap / 1.4);
        a *= 0.96 * outrun_rim(in.position.xy, S);
        return float4(c * a, a);
    }

    // MARK: 尾燈撕成的兩條光帶：沿著車子走過的路
    struct OutrunGlowOut { float4 position [[position]]; float2 uv; float3 color; };
    constant int outrunTrailSteps = 170;
    inline float3 outrun_lamp(float age, float side, constant OutrunScene &S) { return outrun_place(outrun_pose(age, S), float3(side * 0.74, 0.735, -2.2)); }
    vertex OutrunGlowOut outrun_trail_vertex(uint id [[vertex_id]], uint instance [[instance_id]], constant OutrunScene &S [[buffer(0)]]) {
        float t = float(id / 2) / float(outrunTrailSteps), v = id & 1 ? 1.0 : -1.0, side = instance == 0 ? -1.0 : 1.0;
        float now = S.drop.x, age = now * t, e = 0.004;
        float3 a = outrun_view(outrun_lamp(max(age - e, 0.0), side, S), S), b = outrun_view(outrun_lamp(max(age, e), side, S), S);
        float3 at = outrun_view(outrun_lamp(age, side, S), S);
        float2 way = b.xy / max(b.z, 0.3) - a.xy / max(a.z, 0.3);
        float len = length(way);
        way = len > 1e-6 ? way / len : float2(1, 0);
        float unit = max(at.z, 0.3) / (S.camera.w * S.screen.z);
        float thick = max(0.10, 1.4 * unit) * 2.2;
        at.xy += float2(-way.y, way.x) * v * thick;
        OutrunGlowOut out;
        out.position = outrun_clip(at, S, outrun_size(S));
        out.uv = float2(t, v * 2.2);
        float old = now - age;
        // 離鏡頭很近的那一段快速散掉，才不會蓋住畫面。
        // 剛彈射時光帶幾乎正對鏡頭，方向不穩定，先由橫向的眩光撐場。
        float life = S.drop.w * smoothstep(0.05, 0.20, now) * (0.55 * exp(-old / 0.9) + 0.45) * smoothstep(3.0, 6.0, at.z) * mix(1.0, exp(-old / 0.10), smoothstep(0.30, 0.05, age));
        life *= mix(1.0, exp(-old / 0.05), smoothstep(outrunEnter + 0.09, outrunEnter - 0.02, age));
        life *= mix(1.0, exp(-old / 0.10), smoothstep(outrunLeave, outrunLeave + 0.1, age));
        out.color = S.color[7].rgb * (2.6 + 4.0 * exp(-old / 0.05)) * life + S.color[3].rgb * 0.8 * exp(-old / 0.03) * life;
        return out;
    }
    fragment float4 outrun_trail_fragment(OutrunGlowOut in [[stage_in]], constant OutrunScene &S [[buffer(0)]]) {
        float core = exp(-in.uv.y * in.uv.y * 1.3), hot = exp(-in.uv.y * in.uv.y * 7.0);
        float3 c = in.color * (core * 0.65 + hot * 1.1) * outrun_rim(in.position.xy, S);
        return float4(c, saturate(max(c.r, max(c.g, c.b))) * 0.9);
    }

    // MARK: 光斑：0 燈條的橫向眩光、1–2 排氣管的火焰、3 起是彈射與落地的火花、123 起是繞圈時的火花與氣流
    vertex OutrunGlowOut outrun_flare_vertex(uint id [[vertex_id]], uint instance [[instance_id]], constant OutrunScene &S [[buffer(0)]]) {
        float2 corner = float2(id & 1 ? 1.0 : -1.0, id & 2 ? 1.0 : -1.0);
        OutrunPose pose = outrun_pose(S.drop.x, S);
        OutrunGlowOut out;
        out.uv = corner;
        out.color = 0;
        out.position = float4(0, 0, -1, 1);
        float amount = S.mood.y, unit = 1 / S.camera.w;
        if (instance == 0) {
            float3 v = outrun_view(outrun_place(pose, float3(0, 0.735 + S.body.x, -2.24)), S);
            if (v.z < 0.5) { return out; }
            float power = max(S.body.w * (0.35 + 0.35 * amount), max(S.mood.x * S.mood.x * 0.5, S.drop.y * 1.5 * exp(-S.drop.x / 0.20)));
            v.xy += corner * float2(0.95 * (0.45 + 0.75 * saturate(power)), 0.020 + 0.012 * power) * v.z * unit;
            v.z -= 0.25;
            out.position = outrun_clip(v, S, outrun_size(S));
            out.color = S.color[7].rgb * power * 0.9;
        } else if (instance < 3) {
            float side = instance == 1 ? -0.365 : 0.365, heat = S.body.z * (0.9 + 0.1 * sin(S.drop.x * 90 + side * 9));
            float len = 0.10 + 0.8 * heat * S.drop.y;
            float3 at = outrun_place(pose, float3(side + corner.x * (0.10 + 0.05 * heat), 0.285 - 0.05 * corner.y, -2.26 - len * (0.5 - 0.5 * corner.y)));
            float3 v = outrun_view(at, S);
            if (v.z < 0.5 || heat < 0.02) { return out; }
            v.y += corner.y * 0.075;
            out.position = outrun_clip(v, S, outrun_size(S));
            out.color = (S.color[4].rgb * 1.6 + S.color[3].rgb) * heat * 1.6;
        } else if (instance >= 123) {
            // 繞圈時輪胎一路磨出的火花：順著切線甩出去，再往真正的下方掉。每三顆有一道是車後的氣流。
            float k = float(instance), birth = mix(outrunEnter - 0.04, outrunLeave, hash11(k * 1.3)), t = S.drop.x - birth;
            bool wind = instance % 3 == 0;
            float life = wind ? 0.24 : 0.40 + 0.45 * hash11(k * 3.7);
            if (S.drop.y <= 0 || t <= 0 || t > life) { return out; }
            OutrunPose from = outrun_pose(birth, S);
            float spread = hash11(k * 5.9) * 2 - 1;
            float3 p0, p1;
            if (wind) {
                float3 local = float3(spread * 1.9, 0.25 + 1.5 * hash11(k * 8.3), 0.5);
                p0 = outrun_place(from, local);
                p1 = outrun_place(outrun_pose(max(birth - 0.10, outrunEnter - 0.1), S), local);
            } else {
                float3 dir = -from.forward * (1.0 + 7.0 * hash11(k * 2.9)) + from.up * (1.5 + 6.5 * hash11(k * 7.1)) + cross(from.up, from.forward) * spread * 2.4;
                p0 = outrun_place(from, float3(spread < 0 ? -0.8 : 0.8, 0.06, -1.5)) + dir * t - float3(0, 4.9 * t * t, 0);
                p1 = p0 - (dir - float3(0, 9.8 * t, 0)) * 0.045;
            }
            float3 a = outrun_view(p0, S), b = outrun_view(p1, S);
            if (min(a.z, b.z) < 0.6) { return out; }
            float2 way = normalize(a.xy / a.z - b.xy / b.z + 1e-5);
            float3 v = corner.x > 0 ? a : b;
            v.xy += float2(-way.y, way.x) * corner.y * max(wind ? 0.045 : 0.060, 1.9 * S.screen.w * unit * v.z);
            out.position = outrun_clip(v, S, outrun_size(S));
            float fade = 1 - t / life;
            out.color = wind ? (S.color[9].rgb + S.color[3].rgb * 0.4) * 2.0 * fade
                : mix(S.color[7].rgb * 1.5, S.color[4].rgb * 1.4 + S.color[3].rgb, fade) * 5.0 * fade;
            out.color *= 0.6 + 0.4 * amount;
        } else {
            // 彈射與落地時從車底噴出的火花，照拋物線飛。
            float k = float(instance), h = hash11(k * 1.7), start = instance & 1 ? 0.0 : 1.98, t = S.drop.x - start - h * 0.06;
            float life = 0.30 + 0.45 * hash11(k * 3.1);
            if (S.drop.y <= 0 || t <= 0 || t > life) { return out; }
            float3 dir = float3((hash11(k * 5.3) - 0.5) * 7.0, 1.2 + 3.4 * hash11(k * 7.9), (hash11(k * 2.3) - 0.62) * 9.0);
            float3 from = float3(S.car.x + (hash11(k * 9.1) - 0.5) * 1.5, 0.08, outrunCarZ - 2.0);
            float3 p0 = from + dir * t - float3(0, 4.9 * t * t, 0), p1 = p0 - (dir - float3(0, 9.8 * t, 0)) * 0.022;
            if (p0.y < 0) { return out; }
            float3 a = outrun_view(p0, S), b = outrun_view(p1, S);
            if (min(a.z, b.z) < 0.6) { return out; }
            float2 way = normalize(a.xy / a.z - b.xy / b.z + 1e-5);
            float3 v = corner.x > 0 ? a : b;
            v.xy += float2(-way.y, way.x) * corner.y * max(0.014, 1.3 * S.screen.w * unit * v.z);
            out.position = outrun_clip(v, S, outrun_size(S));
            out.color = mix(S.color[3].rgb, S.color[7].rgb, t / life) * 3.0 * (1 - t / life);
        }
        return out;
    }
    fragment float4 outrun_flare_fragment(OutrunGlowOut in [[stage_in]], constant OutrunScene &S [[buffer(0)]]) {
        float2 u = in.uv;
        float shape = exp(-u.y * u.y * 4.5) * sq(1 - smoothstep(0.0, 1.0, abs(u.x)));
        // 迴圈頂端已經在場景的淡出範圍裡，繞圈時只在視窗邊緣淡出。
        float3 c = in.color * shape * max(outrun_mask(in.position.xy, S), S.drop.z * outrun_rim(in.position.xy, S));
        return float4(c, saturate(max(c.r, max(c.g, c.b))) * 0.6);
    }
    """
}
