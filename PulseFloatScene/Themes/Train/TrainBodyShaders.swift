/// 列車與石橋的材質：黑漆、黃銅與鋼都靠解析的夜景環境反光。
enum TrainBodyShaders {
    static let text = """
    struct TrainVertex { packed_float3 p; packed_float3 n; float code, u, v, w; };
    struct TrainInstance { float4 row0, row1, row2, info; };
    struct TrainBodyOut {
        float4 position [[position]];
        float3 world, normal, local;
        float3 uvw;
        float code [[flat]];
        float4 info [[flat]];
    };
    // flip.x 為 1 時以水面鏡射（倒影貼圖）。
    vertex TrainBodyOut train_body_vertex(uint vid [[vertex_id]], uint id [[instance_id]], const device TrainVertex *V [[buffer(2)]],
                                          const device TrainInstance *I [[buffer(3)]], constant TrainScene &S [[buffer(0)]], constant float4 &flip [[buffer(4)]]) {
        TrainVertex v = V[vid];
        TrainInstance m = I[id];
        float4 p = float4(float3(v.p), 1);
        float3 n = float3(v.n);
        TrainBodyOut out;
        out.world = float3(dot(m.row0, p), dot(m.row1, p), dot(m.row2, p));
        out.normal = float3(dot(m.row0.xyz, n), dot(m.row1.xyz, n), dot(m.row2.xyz, n));
        if (v.code > 14.5) {
            // 風擋：u 由 0 到 1，從這節車的後端走到下一節車的前端。
            TrainInstance next = I[id + uint(m.info.x)];
            float4 q = float4(0, p.yz, 1);
            out.world = mix(out.world, float3(dot(next.row0, q), dot(next.row1, q), dot(next.row2, q)), v.u);
            out.normal = mix(out.normal, float3(dot(next.row0.xyz, n), dot(next.row1.xyz, n), dot(next.row2.xyz, n)), v.u);
        }
        out.local = p.xyz;
        out.uvw = float3(v.u, v.v, v.w);
        out.code = v.code;
        out.info = m.info;
        float3 at = out.world;
        if (flip.x > 0) at.y = 2 * S.water.x - at.y;
        out.position = train_project(at, S);
        return out;
    }

    constant float3 trainKey = float3(-0.30, 0.72, 0.63);
    // 夜空的反光：頭頂的銀河、地平線的微光、水面與窗光。rough 0（鏡面）…1。
    inline float3 train_env(float3 R, float rough, float pool, constant TrainScene &S) {
        float h = R.y, soft = 0.05 + 0.4 * rough;
        float3 sky = mix(S.tint[2].rgb * 1.5, S.tint[1].rgb * 1.4 + S.tint[3].rgb * 0.05, smoothstep(0.0, 0.5, h));
        float3 band = (S.tint[3].rgb * 0.8 + 0.45) * exp(-sq((h - 0.62) / (0.10 + 0.25 * rough))) * mix(1.35, 0.35, rough);
        float key = smoothstep(0.93 - 0.35 * rough, 0.995, dot(R, trainKey)) * mix(2.2, 0.5, rough);
        float3 ground = S.tint[0].rgb * 0.9 + trainWarm * pool * 0.55 * smoothstep(-0.05, -0.6, h);
        float3 c = mix(ground, (sky + band) + (S.tint[5].rgb * 0.4 + 0.6) * key, smoothstep(-soft, soft, h));
        return c * (0.35 + 0.65 * S.sky.y) * (1 + 0.9 * S.sky.x);
    }

    inline float3 train_stone(float3 l, float3 world, float3 N, float seed, float px, constant TrainScene &S, thread float &shade) {
        // 砌石：橫向一皮一皮錯縫，拱圈是放射狀的楔石。
        const float c = 2.6, spring = -2.72;
        float2 uv = abs(N.y) > 0.6 && l.y > -0.7 ? l.xz : abs(N.x) > 0.4 ? float2(l.z, l.y) : l.xy;
        float2 arch = float2(l.x - c, l.y - spring);
        float r = length(arch), joint, id;
        if (arch.y > 0 && r < 2.44 && abs(N.z) > 0.5) {
            float a = atan2(arch.y, arch.x) / PI * 13.0;
            float along = abs(fract(a) - 0.5) * 2, radial = min(abs(r - 2.42), 1.0);
            joint = max(smoothstep(1 - 0.10 - px * 2, 1.0, along), smoothstep(0.03 + px, 0.0, radial));
            id = floor(a) + 40;
            shade = 1.22;
        } else {
            float row = floor(uv.y / 0.37), across = uv.x / 0.65 + 0.5 * fmod(abs(row), 2.0);
            float2 f = float2(abs(fract(across) - 0.5) * 2, abs(fract(uv.y / 0.37) - 0.5) * 2);
            joint = max(smoothstep(1 - 0.05 - px * 3, 1.0, f.x), smoothstep(1 - 0.09 - px * 5, 1.0, f.y));
            id = floor(across) + row * 17;
            shade = 1;
        }
        float tone = 0.72 + 0.5 * hash21(float2(id, seed * 91.0));
        tone *= 0.85 + 0.3 * vnoise(uv * 5 + seed * 40);
        float wet = smoothstep(S.water.x + 1.1, S.water.x, world.y);
        return mix(float3(0.23, 0.245, 0.28), float3(0.30, 0.27, 0.24), hash11(id * 3.1 + seed)) * tone * (1 - 0.55 * joint * saturate(1.4 - px * 4)) * (1 - 0.55 * wet);
    }

    // 車窗裡的小小世界：頂上的燈、兩側的窗簾、偶爾有一位旅客。
    inline float3 train_window(float2 uv, float id, float level, float px, constant TrainScene &S) {
        float2 h = hash22(float2(id * 7.3, 2.1));
        float3 warm = mix(float3(1.0, 0.33, 0.06), float3(1.0, 0.60, 0.25), saturate(level * 1.15));
        float lamp = exp(-sq((uv.x - 0.5) / 0.42) - sq((uv.y - 0.86) / 0.45));
        float light = 0.50 + 0.85 * lamp;
        if (S.size.w < 1) {
            float side = abs(uv.x - 0.5) * 2, hem = 0.70 + 0.14 * smoothstep(0.75, 0.2, uv.y);
            float curtain = smoothstep(hem - 0.05 - px, hem + 0.05 + px, side) * step(0.25, h.y);
            float folds = 0.75 + 0.25 * sin(uv.x * 44);
            light *= mix(1.0, 0.42 * folds, curtain);
            if (h.x < 0.34) {
                float2 p = uv - float2(0.36 + 0.28 * h.y, 0);
                float head = length((p - float2(0, 0.40)) * float2(1, 1.75)) - 0.135, body = length((p - float2(0, 0.0)) * float2(1, 1.1)) - 0.29;
                light *= 1 - 0.80 * smoothstep(0.03 + px, -0.03 - px, min(head, body));
            }
            light *= 1 - 0.5 * smoothstep(0.03 + px, 0.0, abs(uv.y - 0.70));
        }
        return warm * light * (0.030 + 2.5 * pow(level, 1.1));
    }

    fragment float4 train_body_fragment(TrainBodyOut in [[stage_in]], constant TrainScene &S [[buffer(0)]]) {
        float3 V = normalize(S.eye.xyz - in.world), N = normalize(in.normal);
        if (dot(N, V) < 0) N = -N;
        float px = fwidth(in.local.x) + fwidth(in.local.y);
        float dist = length(S.eye.xyz - in.world), NV = saturate(dot(N, V)), F = pow(1 - NV, 5.0);
        float3 R = reflect(-V, N);
        int code = int(in.code + 0.5);
        // 在橋上時才有橋面反射上來的窗光；飛行中的車廂由自己的光帶照亮。
        float pool = code == 10 ? 0 : max(train_pool(in.world.x, S), S.light.z * 0.5 * smoothstep(9.0, 0.0, abs(in.world.x - 8.0 - train_slip(S)))) * in.info.w + S.rail.w * 0.6;
        float key = saturate(dot(N, normalize(trainKey)));
        float3 night = (0.35 + 0.65 * S.sky.y) * (1 + 0.8 * S.sky.x) * float3(1);
        float3 amb = mix(S.tint[0].rgb * 1.6 + trainWarm * pool * 0.35, S.tint[1].rgb * 1.6 + S.tint[2].rgb * 0.9, N.y * 0.5 + 0.5) * night;
        float3 keyLight = (S.tint[2].rgb * 1.2 + 0.30) * key * night;
        float smear = S.presence[1].z > 0 ? 0.86 * saturate(S.presence[1].z / 1.2) * smoothstep(30.0, 15.0, dist) : 0;
        float3 c;
        switch (code) {
        case 0: c = (float3(0.010, 0.012, 0.017) + S.tint[7].rgb * 0.02) * (amb * 5 + keyLight * 2) + train_env(R, 0.10, pool, S) * (0.13 + 0.87 * F); break;
        case 1: c = float3(1.0, 0.60, 0.22) * (train_env(R, 0.22, pool, S) * 1.35 + amb * 0.35 + keyLight * 0.45); break;
        case 2: c = float3(0.62, 0.030, 0.022) * (amb * 1.7 + keyLight * 1.5) + train_env(R, 0.25, pool, S) * (0.05 + 0.6 * F); break;
        case 3: c = float3(0.66, 0.70, 0.76) * (train_env(R, 0.28, pool, S) * 1.15 + amb * 0.4 + keyLight * 0.5); break;
        case 4: c = float3(0.030, 0.032, 0.038) * (amb * 2.4 + keyLight * 1.6) + train_env(R, 0.7, pool, S) * (0.07 + 0.25 * F); break;
        case 5: {
            float plank = in.local.y < 1.9 || in.local.y > 3.1 ? abs(fract(in.local.x / 0.186) - 0.5) * 2 : 0;
            float grain = 0.86 + 0.28 * vnoise(float2(in.local.x * 9 + in.info.z * 31, in.local.y * 1.3));
            float3 paint = S.tint[7].rgb * grain * (1 - 0.45 * smoothstep(0.80 - px * 2, 1.0, plank) * saturate(1.5 - px * 9) * (1 - smear));
            c = paint * (amb * 2.4 + keyLight * 1.7) + train_env(R, 0.22, pool, S) * (0.05 + 0.7 * F);
            break;
        }
        case 6: {
            float seam = abs(fract(in.local.x / 1.02) - 0.5) * 2;
            c = float3(0.085, 0.095, 0.115) * (amb * 1.9 + keyLight * 1.8) * (1 + 0.35 * smoothstep(0.93 - px, 1.0, seam)) + train_env(R, 0.55, pool, S) * (0.07 + 0.5 * F);
            break;
        }
        case 7: {
            float id = in.info.x + in.uvw.z;
            c = train_window(in.uvw.xy, id + in.info.z * 57, train_level(int(id + 0.5), S), fwidth(in.uvw.x), S);
            float glint = 0;
            c += train_env(R, 0.05, pool, S) * (0.10 + 0.9 * F) + glint;
            break;
        }
        case 8: c = float3(1.0, 0.80, 0.50) * (0.25 + 5.5 * S.light.y) * (0.55 + 0.45 * NV); break;
        case 15: c = float3(0.050, 0.046, 0.050) * (amb * 2.4 + keyLight * 1.8) * (0.55 + 0.45 * abs(2 * fract(in.uvw.x * 6.0) - 1)) + train_env(R, 0.6, pool, S) * 0.05; break;
        case 9: c = float3(0.022, 0.023, 0.028) * (amb * 3 + keyLight * 2) + train_env(R, 0.30, pool, S) * 0.10; break;
        case 10: {
            float shade = 1;
            float3 stone = train_stone(in.local, in.world, N, in.info.z, px * 0.5, S, shade);
            float lit = train_pool(in.world.x, S), fire = S.light.z * smoothstep(7.0, 0.0, abs(in.world.x - 8.0 - train_slip(S)));
            // 簷口接住車窗的光，往下很快變弱；拱腹由水面的反光微微照亮。
            float fall = exp((in.world.y + 0.2) * 1.05), out_ = smoothstep(0.0, 0.7, abs(N.z) + max(N.y, 0.0));
            float3 bounce = S.tint[2].rgb * 0.9 * saturate(-N.y * 0.7 + 0.3) * exp(-(in.world.y - S.water.x) * 0.5);
            c = stone * shade * (amb * 2.1 + keyLight * 1.7 + bounce * night + trainWarm * (lit * 3.2 + fire * 1.5) * fall * out_);
            break;
        }
        case 12: {
            float glow = 0.35 + 1.5 * S.light.z;
            float2 p = in.uvw.xy - float2(0.45, 0);
            float who = min(length((p - float2(0, 0.52)) * float2(1, 1.0)) - 0.15, length(p * float2(1, 0.95)) - 0.36);
            c = float3(1.0, 0.34, 0.07) * glow * (0.6 + 0.7 * exp(-sq(in.uvw.y - 0.2) * 5)) * (1 - 0.8 * smoothstep(0.05, -0.05, who)) + train_env(R, 0.05, pool, S) * 0.08;
            break;
        }
        case 11: c = float3(0.72, 0.30, 0.15) * (amb * 0.8 + keyLight * 0.8) + float3(0.92, 0.48, 0.28) * train_env(R, 0.22, pool, S) * 1.1; break;
        case 13: c = float3(0.95, 0.62, 0.26) * (amb * 1.3 + keyLight * 1.1) + float3(0.9, 0.6, 0.3) * train_env(R, 0.4, pool, S) * 0.35; break;
        default: c = in.info.y > 0 ? S.tint[6].rgb * (0.25 + 5.0 * S.drop.z) : float3(1.0, 0.50, 0.17) * (0.05 + 1.4 * S.light.x); break;
        }
        // 貼著鏡頭掠過的車廂：快門裡移動的距離比一扇窗還長，窗與窗柱糊成一條橫貫畫面的光。
        if (smear > 0 && (code == 5 || code == 7 || code == 13)) {
            float y = (in.local.y - 2.02) / 0.98, band = smoothstep(-0.04, 0.03, y) * smoothstep(1.04, 0.97, y);
            float hem = 0.78 + 0.45 * exp(-sq((y - 0.86) / 0.30)) - 0.30 * exp(-sq((y - 0.70) / 0.035)) - 0.22 * exp(-sq((y - 0.24) / 0.10));
            float drift = vnoise(float2(in.local.x * 0.35 + in.info.z * 40, y * 13.0)), thread_ = vnoise(float2(in.local.x * 0.2 + in.info.z * 70, y * 31.0));
            float3 river = mix(float3(1.0, 0.36, 0.08), float3(1.0, 0.64, 0.30), drift) * hem * (0.45 + 2.2 * drift * drift + 3.4 * sq(sq(thread_)));
            c = mix(c, river * 2.0, smear * band);
        }
        // 遠處溶進地平線的光裡。
        float fog = code == 7 ? 0 : (1 - exp(-max(0.0, dist - 58) * 0.0085)) * 0.8;
        c = mix(c, S.tint[2].rgb * 1.2 * S.sky.y, fog * (S.drop.y > 0 && code != 10 ? 0.6 : 1));
        return float4(c, 1);
    }
    """
}
