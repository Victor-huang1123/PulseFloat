/// 軌道、桿件與有面的東西。mirror 為 -1 時上下顛倒，畫的是水裡的倒影。
enum CoasterSolidShaders {
    static let source = """
    struct TubeOut {
        float4 position [[position]];
        float3 world;
        float3 side, toward;
        float across;
        float fade;
        float4 info [[flat]];
    };

    // 面向鏡頭的細長四邊形，當成圓管來打光；細於一個像素時改用透明度。
    inline TubeOut tube_corner(constant CoasterScene &s, float3 p, float3 axis, float radius, float corner, float mirror) {
        TubeOut out;
        out.world = p;
        p.y *= mirror;
        axis.y *= mirror;
        float3 toward = s.eye.xyz - p;
        float away = max(length(toward), 1e-3);
        float3 side = cross(axis, toward);
        side /= max(length(side), 1e-4);
        float least = 0.55 * s.look.x * away, wide = max(radius, least);
        out.fade = saturate(radius / wide);
        out.fade = 1 - (1 - out.fade) * 0.75;
        out.position = s.view * float4(p + side * wide * corner, 1);
        out.across = corner;
        out.side = side * float3(1, mirror, 1);
        out.toward = toward / away * float3(1, mirror, 1);
        out.info = 0;
        return out;
    }

    struct RailPoint { float4 place, right, up; };

    vertex TubeOut coaster_rail_vertex(uint id [[vertex_id]], uint which [[instance_id]], constant RailPoint *path [[buffer(0)]],
                                       constant CoasterScene &s [[buffer(1)]], constant float4 &mirror [[buffer(2)]]) {
        int count = int(mirror.y), i = int(id >> 1) % count, j = (i + 1) % count, h = (i + count - 1) % count;
        float3 offset = which == 2 ? float3(0, -0.17, 0) : float3(which == 0 ? -0.17 : 0.17, 0, 0);
        float3 p = path[i].place.xyz + path[i].right.xyz * offset.x + path[i].up.xyz * offset.y;
        float3 axis = path[j].place.xyz - path[h].place.xyz;
        TubeOut out = tube_corner(s, p, axis, which == 2 ? 0.042 : 0.028, (id & 1) ? 1.0 : -1.0, mirror.x);
        out.info = float4(which == 2 ? 11 : 10, 0, float(i) / float(count), 0);
        return out;
    }

    struct CoasterBeam { float4 a, b, info; };

    vertex TubeOut coaster_beam_vertex(uint id [[vertex_id]], uint which [[instance_id]], constant CoasterBeam *beams [[buffer(0)]],
                                       constant CoasterScene &s [[buffer(1)]], constant float4 &mirror [[buffer(2)]]) {
        CoasterBeam beam = beams[which];
        float3 a = to_world(s, beam.a.xyz, beam.info.y), b = to_world(s, beam.b.xyz, beam.info.y);
        bool end = (id & 2) != 0;
        TubeOut out = tube_corner(s, end ? b : a, b - a, end ? beam.b.w : beam.a.w, (id & 1) ? 1.0 : -1.0, mirror.x);
        out.info = beam.info;
        return out;
    }

    fragment float4 coaster_tube_fragment(TubeOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]], constant CoasterScene &s [[buffer(1)]],
                                          constant float4 *levels [[buffer(3)]]) {
        float x = clamp(in.across, -1.0, 1.0);
        float3 n = normalize(in.side * x + in.toward * sqrt(max(1 - x * x, 0.0)));
        int kind = int(in.info.x + 0.5);
        float3 paint = float3(0.5);
        float shine = 0.25;
        if (kind == 0) paint = float3(0.38);
        else if (kind == 1) paint = float3(0.44);
        else if (kind == 2) paint = mix(float3(0.62), s.tone[4].rgb, 0.25);
        else if (kind == 3) { paint = float3(0.20, 0.16, 0.13); shine = 0.05; }
        else if (kind == 4) { paint = float3(0.16); shine = 0.12; }
        else if (kind == 5) { paint = mix(float3(0.92, 0.88, 0.80), s.tone[7].rgb, fmod(in.info.z, 3.0) < 0.5 ? 0.55 : 0.05); shine = 0.5; }
        else if (kind == 6) { paint = s.tone[6].rgb; shine = 0.8; }
        else if (kind == 10) { paint = float3(0.66, 0.63, 0.60); shine = 0.7; }
        else if (kind == 11) { paint = mix(s.tone[7].rgb, float3(0.4), 0.15) * 0.8; shine = 0.4; }
        else if (kind == 7) { paint = in.info.w > 0.5 ? float3(0.55, 0.38, 0.28) : mix(led_ramp(s, in.info.z), float3(0.25), 0.6) * 0.5; shine = 0.1; }
        float3 light = park_light(s, levels, in.world, n);
        // 圓管上緣一道天光，讓細線在夜裡仍有輪廓。
        float rim = pow(saturate(n.y * 0.6 + 0.4), 3.0);
        float3 c = paint * light + (s.tone[2].rgb * 0.22 + light * 0.35) * rim * shine;
        if (kind == 5 || kind == 6) c += paint * s.tone[6].rgb * 0.75 * park_power(s, in.world);
        if (kind == 2) c += paint * mix(s.tone[5].rgb, s.tone[6].rgb, 0.8) * kick_ring(audio, distance(in.world, s.wheel.xyz) / wheel_radius) * s.mood.z * 1.6;
        if (kind == 4) {
            // 燈柱本身也是燈管：水面到音量的高度都透著光。
            float level = level_at(levels, in.world.x), y = in.world.y / column_height;
            c += led_ramp(s, in.world.x / column_span * 0.5 + 0.5) * smoothstep(level + 0.01, level - 0.03, y) * (0.5 + 1.6 * y / max(level, 0.1)) * park_power(s, in.world);
        }
        if (kind >= 10) {
            // 列車附近的鐵軌被車燈照亮。
            float gap = in.info.z - s.train.x;
            gap -= round(gap);
            c += s.tone[6].rgb * 0.8 * exp(-gap * gap * 9000.0) * shine * s.train.y;
        }
        return float4(c, 1) * in.fade;
    }

    struct SolidOut {
        float4 position [[position]];
        float3 world, normal, local;
        float stripe;
        float4 info [[flat]]; // 材質、每一份的編號、坐在車上的程度
    };
    struct SolidIn { float4 place, normal; };
    struct CarFrame { float4 place, forward, up; };

    // kind 0 靜態、1 摩天輪車廂（永遠朝下垂）、2 車。
    vertex SolidOut coaster_solid_vertex(uint id [[vertex_id]], uint which [[instance_id]], constant SolidIn *mesh [[buffer(0)]],
                                         constant CoasterScene &s [[buffer(1)]], constant float4 &mirror [[buffer(2)]], constant CarFrame *cars [[buffer(4)]],
                                         constant GPUAudio &audio [[buffer(5)]]) {
        SolidIn v = mesh[id];
        float3 p = v.place.xyz, n = v.normal.xyz;
        int kind = int(mirror.y);
        SolidOut out;
        out.local = p;
        if (kind == 1) {
            float a = s.turn.x + (float(which) + 0.5) * TAU / 24.0, y = s.wheel.w;
            // 大鼓把車廂輕輕盪一下。
            float swing = 0.16 * audio.beat.x * s.mood.z * sin(float(which) * 2.4 + 0.6);
            p = float3(p.x * cos(swing) - p.y * sin(swing), p.x * sin(swing) + p.y * cos(swing), p.z);
            float3 hang = float3(cos(a), sin(a), 0) * wheel_radius;
            p = float3(p.x * cos(y) + p.z * sin(y), p.y, -p.x * sin(y) + p.z * cos(y));
            p += s.wheel.xyz + float3(cos(y), 0, -sin(y)) * hang.x + float3(0, hang.y, 0);
        } else if (kind == 2) {
            CarFrame car = cars[which];
            float3 right = cross(car.forward.xyz, car.up.xyz);
            p = car.place.xyz + right * p.x + car.up.xyz * p.y + car.forward.xyz * p.z;
            n = right * n.x + car.up.xyz * n.y + car.forward.xyz * n.z;
        }
        out.world = p;
        out.normal = n;
        out.position = s.view * float4(p.x, p.y * mirror.x, p.z, 1);
        out.stripe = v.normal.w;
        // 帳篷的布交替用兩種顏色；材質的小數部分記著是哪一種。
        float odd = fract(v.place.w) > 0.2 ? 1 : 0;
        out.info = float4(floor(v.place.w), float(which), kind == 2 ? cars[which].place.w : 0, kind == 0 ? odd : float(kind));
        return out;
    }

    fragment float4 coaster_solid_fragment(SolidOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]], constant CoasterScene &s [[buffer(1)]],
                                           constant float4 *levels [[buffer(3)]]) {
        float3 n = normalize(in.normal);
        int kind = int(in.info.x + 0.5);
        // 鏡頭坐著的那節車不畫乘客，免得擋住視線。
        if (kind == 10 && in.info.z > 0.5) discard_fragment();
        float3 eye = normalize(s.eye.xyz - in.world);
        if (dot(n, eye) < 0) n = -n;
        float3 light = park_light(s, levels, in.world, n);
        float power = park_power(s, in.world), kick = audio.beat.x * s.mood.z;
        float3 warm = s.tone[6].rgb, paint = float3(0.4), own = 0;
        float soft = fwidth(in.stripe) + 1e-4;
        if (kind == 0) {
            float plank = fract(in.world.x * 3.2), seam = smoothstep(0.0, 0.08, plank) * smoothstep(1.0, 0.92, plank);
            paint = float3(0.24, 0.17, 0.12) * (0.75 + 0.25 * hash11(floor(in.world.x * 3.2) + 40)) * (0.55 + 0.45 * seam);
            // 每座帳篷與燈桿底下一灘暖光。
            float2 q = fract(float2(in.world.x / 2.35 + 0.2, in.world.z / 2.9 + 0.62)) - 0.5;
            float spill = hash21(floor(float2(in.world.x / 2.35 + 0.2, in.world.z / 2.9 + 0.62)));
            own = paint * mix(warm, led_ramp(s, spill), 0.35) * power * (0.6 + 1.6 * spill) * exp(-dot(q, q) * 13.0) * saturate(n.y);
            light *= 0.55;
        } else if (kind == 1 || kind == 2) {
            float turns = in.stripe + (kind == 1 || in.world.x > 7.0 ? s.turn.y / TAU : 0);
            float f = abs(fract(turns * 12.0) - 0.5) * 2, stripe = smoothstep(0.5 - soft * 12, 0.5 + soft * 12, f);
            paint = mix(float3(0.95, 0.86, 0.72), s.tone[7].rgb, stripe);
            own = paint * warm * power * (kind == 1 ? 0.16 : 0.55) * (1 + 0.5 * kick);
        } else if (kind == 3) {
            paint = mix(warm, float3(0.9), 0.3) * 0.7;
            own = paint * warm * power * (0.34 + 0.22 * sin(in.stripe * TAU * 10) * step(0.2, in.world.y - 0.82)) * (1 + 0.4 * kick);
        } else if (kind == 4) {
            float f = abs(fract(in.stripe * 8.0) - 0.5) * 2, stripe = smoothstep(0.5 - soft * 8, 0.5 + soft * 8, f);
            float3 cloth = in.info.w > 0.5 ? s.tone[7].rgb : led_ramp(s, 0.12);
            paint = mix(float3(0.92, 0.84, 0.70), cloth, stripe);
            // 帳篷裡點著燈，布是透光的：越低越亮。
            own = paint * warm * power * (0.03 + 0.62 * exp(-max(in.world.y - 0.6, 0.0) * 2.3)) * (1 + 0.35 * kick);
        } else if (kind == 5) {
            paint = s.tone[7].rgb * 0.8;
            own = paint * warm * power * 0.35;
        } else if (kind == 6) {
            paint = s.tone[1].rgb * 1.5 + 0.05;
            own = (warm * 0.10 + led_ramp(s, 0.8) * s.lead.w * 0.22) * power;
        } else if (kind == 7) {
            float pick = fract(in.info.y / 3.0);
            paint = mix(led_ramp(s, pick * 1.4), float3(0.8), 0.25);
            own = warm * power * 0.05;
        } else if (kind == 8) {
            // 漆面：車頭兩道細白線，側面一道。
            float wide = fwidth(in.local.x) + 1e-4, high = fwidth(in.local.y) + 1e-4;
            float line = smoothstep(0.008 + wide, 0.008, abs(abs(in.local.x) - 0.030)) * step(0.2, n.y);
            line = max(line, smoothstep(0.010 + high, 0.010, abs(in.local.y - 0.17)) * step(n.y, 0.6) * step(in.local.z, 0.26));
            paint = mix(s.tone[7].rgb, float3(0.95), line);
            light = min(light, float3(0.50));
            float3 h = normalize(float3(-0.3, 0.9, 0.3) + eye);
            own = (light * 0.9 + s.tone[2].rgb * 0.2) * pow(saturate(dot(n, h)), 40.0) + paint * 0.10 * pow(1 - saturate(dot(n, eye)), 3.0);
        } else if (kind == 9) {
            paint = float3(0.028, 0.028, 0.032);
            light = min(light, float3(0.5));
        } else if (kind == 10) {
            paint = in.local.y > 0.40 ? float3(0.85, 0.62, 0.48) : led_ramp(s, fract(in.info.y * 0.41 + step(0.0, in.local.x) * 0.5));
        } else {
            own = in.info.w > 1.5 ? warm * 5.0 * (0.35 + 0.65 * s.mood.x) : mix(warm, led_ramp(s, 0.5), 0.2) * (1.0 + 1.2 * kick) * power;
            paint = 0;
        }
        return float4(paint * light + own, 1);
    }

    """
}
