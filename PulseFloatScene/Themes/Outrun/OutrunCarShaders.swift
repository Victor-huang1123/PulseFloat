/// 跑車：清漆烤漆反射解析的環境（黃昏的天空、切開的夕陽、掠過的燈），細節（燈條、百葉、擴散器、鈑金縫）直接由車身座標算出。
enum OutrunCarShaders {
    static let text = """
    struct OutrunCarVertex { float4 position; float4 normal; };
    struct OutrunCarOut {
        float4 position [[position]];
        float3 local, world, normal, side;
        float part [[flat]];
        float3 up [[flat]], ahead [[flat]];
    };
    vertex OutrunCarOut outrun_car_vertex(uint id [[vertex_id]], device const OutrunCarVertex *mesh [[buffer(0)]], constant OutrunScene &S [[buffer(1)]]) {
        OutrunCarVertex v = mesh[id];
        float3 p = v.position.xyz, n = v.normal.xyz;
        float part = v.position.w;
        // 車身掛在懸吊上，輪胎留在地面。
        if (part < 2.5 || (part > 4.5 && part < 6.5)) {
            float pitch = S.car.z, roll = S.car.w;
            p.y += S.body.x + p.z * pitch + p.x * roll;
            n = normalize(n + float3(-n.y * roll, 0, -n.y * pitch));
        }
        OutrunPose pose = outrun_pose(S.drop.x, S);
        OutrunCarOut out;
        float3 right = cross(pose.up, pose.forward);
        out.local = v.position.xyz;
        // 在迴圈上稍微放大，遠處仍看得出是同一輛車。
        float ring = S.drop.y * smoothstep(outrunEnter - 0.10, outrunEnter + 0.20, S.drop.x) * smoothstep(outrunLeave + 0.10, outrunLeave - 0.20, S.drop.x);
        out.world = outrun_place(pose, p * (1 + 0.28 * ring));
        out.normal = right * n.x + pose.up * n.y + pose.forward * n.z;
        out.side = right;
        out.up = pose.up;
        out.ahead = pose.forward;
        out.part = part;
        out.position = outrun_project(out.world, S);
        return out;
    }

    // 反射方向 r 看到的世界。
    inline float3 outrun_env(float3 r, float3 at, constant OutrunScene &S) {
        float ahead = smoothstep(-0.35, 0.75, r.z), e = r.y, dusk = 1 - 0.55 * S.mood.x;
        float3 c = mix(S.color[0].rgb * 1.1, S.color[1].rgb * 0.60, exp(-max(e, 0.0) * 3.0));
        c += S.color[2].rgb * (0.08 + 0.34 * ahead) * exp(-max(e, 0.0) * 6.5) * dusk;
        // 鏡頭背後的天空有一道反暮光：車尾的面才有體積。
        c += (S.color[1].rgb * 0.75 + S.color[2].rgb * 0.24) * exp(-sq((e - 0.30) / 0.16)) * (1 - ahead) * dusk;
        if (r.z > 0.05) {
            float2 s = r.xy / r.z * outrunLens - S.sun.xy;
            float disc = smoothstep(S.sun.z * 1.06, S.sun.z * 0.94, length(s));
            c += mix(S.color[4].rgb, S.color[3].rgb, saturate(s.y / S.sun.z * 0.5 + 0.5)) * disc * exp(-max(s.y + S.sun.y, 0.0) / 0.13) * (1.15 - 0.45 * S.drop.z);
            c += S.color[4].rgb * 0.16 * exp(-max(length(s) - S.sun.z, 0.0) / 0.22);
        }
        // 遠山擋住地平線，漆面上才有一條清楚的暗邊。
        c *= 1 - 0.78 * ahead * smoothstep(0.075, 0.055, e);
        // 掠過頭頂的燈在漆面上拉出一道光。
        if (e > 0.02) {
            float z = at.z + r.z / e * 5.0 + fmod(S.road.x, 8.0);
            int pair = clamp(int(floor(z / 8.0 + 0.5)) - 1, 0, 11);
            float x = at.x + r.x / e * 5.0 - outrunRoadX;
            c += S.color[9].rgb * S.lights[pair] * exp(-sq(z - float(pair + 1) * 8.0) / 1.2) * exp(-x * x / 60.0) * 2.4 * S.mood.y;
        }
        float3 road = S.color[0].rgb * 0.35 + S.color[2].rgb * 0.10 * ahead * exp(e * 5.0) + S.color[5].rgb * 0.035;
        return mix(road, c, smoothstep(-0.03, 0.04, e));
    }

    fragment float4 outrun_car_fragment(OutrunCarOut in [[stage_in]], constant OutrunScene &S [[buffer(0)]]) {
        float3 p = in.local, n = normalize(in.normal), v = normalize(S.camera.xyz - in.world);
        int part = int(in.part + 0.5);
        float ax = abs(p.x);
        float3 up = in.up, ahead = in.ahead;
        float bar = S.body.y, heat = S.body.z;
        float3 red = S.color[7].rgb;
        if (part == 4) { return float4(S.color[0].rgb * 0.02, 1); }
        if (part == 6) { return float4(S.color[0].rgb * 0.02 + (S.color[4].rgb + S.color[3].rgb * 0.4) * heat * 1.9, 1); }
        // 沒有朝向鏡頭的法線（圓角內插）推回輪廓上。
        n = normalize(n + v * max(0.0, 0.02 - dot(n, v)));

        float gloss = 1, dark = 1;
        float3 glow = 0, paint = S.color[8].rgb;
        if (part == 0) {
            float arch = min(length(float2(p.z + 1.33, p.y - 0.345)), length(float2(p.z - 1.32, p.y - 0.325)) + 0.02);
            float below = step(p.y, 0.74) * step(0.70, ax);
            float hole = smoothstep(0.405, 0.392, arch) * below;
            dark *= 1 - 0.97 * hole;
            gloss *= 1 - hole;
            dark *= 1 - 0.8 * smoothstep(0.004, 0.0, abs(arch - 0.425)) * below;
            // 鈑金縫：引擎蓋、車門、側面的進氣口。
            float seam = min(abs(ax - 0.60) + 10 * step(-0.62, p.z), abs(p.z + 1.93) + 10 * step(0.60, ax));
            seam = min(seam, abs(p.z + 0.62 + 0.25 * (p.y - 0.5)) + 10 * step(ax, 0.80));
            float w = fwidth(p.x) + fwidth(p.z);
            dark *= 1 - 0.75 * smoothstep(0.004 + w, 0.004, seam) * min(1.0, 0.012 / (w + 1e-4));
            float duct = sdBox(float2(p.z + 0.80 - (p.y - 0.55) * 0.7, p.y - 0.57), float2(0.17, 0.085), 0.03);
            float inlet = smoothstep(0.01, -0.01, duct) * step(0.80, ax);
            dark *= 1 - 0.92 * inlet;
            gloss *= 1 - 0.9 * inlet;
        } else if (part == 1) {
            // 座艙：前後是玻璃，中間是車頂；後窗是一排百葉。
            float roof = smoothstep(-0.50, -0.47, p.z) * smoothstep(0.34, 0.31, p.z) * smoothstep(0.965, 0.98, p.y);
            float spine = smoothstep(0.50, 0.53, ax) * step(p.z, -0.40);
            float metal = max(roof, spine);
            paint = mix(S.color[0].rgb * 0.03, paint, metal);
            if (p.z < -0.50 && ax < 0.505) {
                float step_ = 0.135, t = fract((p.z + 1.90) / step_), w = fwidth(p.z) / step_;
                float slat = smoothstep(0.0, 0.12 + w, t) * smoothstep(1.0, 0.70 - w, t);
                float3 lift = normalize(n - ahead * 0.55 * smoothstep(0.3, 0.9, t) + up * 0.2);
                n = mix(n, lift, saturate(1 - w));
                paint = S.color[8].rgb * 0.7;
                float shadow = mix(0.06, 1.0, mix(slat, 0.6, saturate(w * 1.5)));
                dark *= shadow * smoothstep(0.505, 0.485, ax) + 0.04;
                gloss *= shadow;
            }
        } else if (part == 2) {
            // 車尾：唇翼、貫穿的燈條、黑色飾板、保險桿、擴散器。
            float px = fwidth(p.y) + 1e-5, pxx = fwidth(p.x) + 1e-5;
            float lens = smoothstep(px, -px, sdBox(float2(p.x, p.y - 0.735), float2(0.875, 0.034), 0.03));
            float bay = smoothstep(px, -px, sdBox(float2(p.x, p.y - 0.735), float2(0.905, 0.060), 0.045));
            float panel = smoothstep(0.012, -0.006, sdBox(float2(p.x, p.y - 0.603), float2(0.86, 0.074), 0.03));
            float cell = 0.035, segment = outrun_near(p.x, cell), fine = saturate(1 - pxx / cell * 1.6);
            float ribs = mix(0.80, smoothstep(0.0015, 0.0055 + pxx, segment), fine);
            float taper = smoothstep(0.90, 0.55, ax) * 0.45 + 0.55, line = exp(-sq((p.y - 0.735) / 0.013));
            glow += red * bar * lens * ribs * taper * (0.75 + 1.5 * line);
            // 燈光照亮凹槽、唇翼的下緣與保險桿的上緣。
            float spill = exp(-abs(p.y - 0.735) / 0.042) * (1 - lens) * smoothstep(0.97, 0.80, ax);
            glow += red * bar * spill * 0.05;
            float slats = smoothstep(0.35, 0.60, abs(fract((p.y - 0.53) / 0.0245) - 0.5) * 2) ;
            dark *= 1 - 0.90 * max(bay * (1 - lens), panel * mix(slats, 0.5, saturate(px / 0.012)));
            paint = mix(paint, S.color[0].rgb * 0.03, max(bay, panel));
            float low = smoothstep(0.375, 0.355, p.y);
            if (low > 0) {
                float fin = smoothstep(0.016 + pxx, 0.010, outrun_near(ax + 0.075, 0.15)) * step(ax, 0.58);
                paint = mix(paint, float3(0.004), low);
                dark *= mix(1.0, 0.10 + 0.55 * fin, low);
                gloss *= mix(1.0, 0.25 + 0.5 * fin, low);
                glow += red * bar * 0.045 * low * fin * smoothstep(0.17, 0.36, p.y);
                float fog = smoothstep(px, -px, sdBox(float2(p.x, p.y - 0.235), float2(0.055, 0.016), 0.006));
                glow += red * fog * (0.35 + 0.9 * S.body.w + 0.8 * S.mood.x);
            }
            float marker = smoothstep(px, -px, sdBox(float2(ax - 0.80, p.y - 0.435), float2(0.075, 0.011), 0.005));
            glow += red * marker * (0.22 + 0.25 * bar);
        } else if (part == 3) {
            paint = float3(0.006) + S.color[0].rgb * 0.02;
            float groove = smoothstep(0.004, 0.009, abs(outrun_near(p.x - 0.80 * sign(p.x), 0.085) - 0.0));
            dark *= mix(1.0, groove, 0.7);
            gloss = 0.10;
        } else if (part == 5) {
            paint = float3(0.10);
            gloss = 1.4;
            glow += (S.color[4].rgb + S.color[3].rgb * 0.3) * heat * 0.35;
        } else if (part == 7) {
            float2 q = float2(p.y - (p.z < 0 ? 0.345 : 0.325), p.z - (p.z < 0 ? -1.33 : 1.32));
            float turn = atan2(q.y, q.x) + S.road.x * 2.9, spoke = smoothstep(0.25, 0.45, abs(fract(turn / TAU * 7.0) - 0.5) * 2);
            paint = float3(0.05) * spoke;
            gloss = 0.8 * spoke;
        }

        float3 r = reflect(-v, n);
        float facing = saturate(dot(n, v)), fresnel = 0.055 + 0.945 * pow(1 - facing, 5.0);
        float3 env = outrun_env(r, in.world, S);
        // 深色清漆只留下亮的反射，暗部沉下去才像漆而不是黏土。
        env *= smoothstep(0.02, 0.95, max(env.r, max(env.g, env.b))) * 0.92 + 0.08;
        float3 sky = mix(S.color[0].rgb * 0.5, S.color[1].rgb, 0.5 + 0.5 * n.y);
        float sun = saturate(dot(n, normalize(float3(0, S.sun.y + 0.25, 1.1))));
        float3 c = paint * (sky * 1.6 + S.color[4].rgb * sun * 1.4 + S.color[2].rgb * 0.35) * dark;
        // 金屬漆的底色也帶一點環境，清漆在掠射角變成鏡子。
        c += env * (paint * 1.4 + fresnel * 0.60) * gloss * mix(0.35, 1.0, dark);
        // 夕陽在輪廓勾出的細光。
        float rim = pow(1 - facing, 4.0) * smoothstep(-0.1, 0.7, n.y) * smoothstep(-0.2, 0.3, S.sun.y);
        c += (S.color[3].rgb * 0.5 + S.color[2].rgb * 0.5) * rim * (0.50 + 1.3 * S.drop.z) * gloss * dark;
        // 迴圈上：太陽在圓心，照亮車頂；兩側的燈軌照亮車身。
        c += (S.color[4].rgb * 0.075 * saturate(dot(n, up)) + S.color[9].rgb * 0.060 * (1 - abs(dot(n, up))) + S.color[3].rgb * 0.30 * pow(saturate(dot(n, normalize(up + v))), 48.0)) * S.drop.z * dark * (0.35 + 0.65 * gloss);
        // 排氣與濕地面把紅光反射到車尾下緣。
        c += red * bar * (part == 3 ? 0.018 : 0.035) * smoothstep(0.55, 0.15, p.y) * saturate(-dot(n, ahead)) * dark;
        return float4(c + glow, 1);
    }
    """
}
