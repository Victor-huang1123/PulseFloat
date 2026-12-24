/// 星塵：尾鰭與鰭尖灑落、噴氣孔噴出的星星，以及爆點時飛出身體、攤成銀河再飛回來的星星。
enum WhaleStarShaders {
    static let source = """

    struct StarOut {
        float4 position [[position]];
        float2 at;
        float3 color;
        float flare;
    };

    inline float3 bodyPoint(constant WhaleFrame &f, device const WhaleNode *nodes, float s, float2 off) {
        float x = saturate(s) * float(kNodes - 1);
        int i = min(int(x), kNodes - 2);
        float t = x - float(i);
        WhaleNode a = nodes[i], b = nodes[i + 1];
        float3 up = mix(a.up.xyz, b.up.xyz, t), side = cross(a.forward.xyz, a.up.xyz);
        return mix(a.position.xyz, b.position.xyz, t) + (up * off.x + side * off.y) * kMother;
    }

    // counts: x 每下大鼓的星塵、y 每下小鼓的星星、z 飛成銀河的星星。
    vertex StarOut whale_star_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant WhaleFrame &f [[buffer(0)]],
                                     constant WhaleSpray *kicks [[buffer(1)]], constant WhaleSpray *snaps [[buffer(2)]],
                                     constant int4 &counts [[buffer(3)]], device const WhaleNode *nodes [[buffer(4)]]) {
        StarOut out;
        out.position = float4(2, 2, 0, 1);
        out.at = float2(vid & 1, vid >> 1) * 2 - 1;
        out.color = 0;
        out.flare = 0;
        int id = int(iid), kickTotal = counts.x * 6, snapTotal = counts.y * 6;
        float3 plane = 0;
        float size = 0, light = 0, hue = 0;
        float unit = f.view.w / f.view.z;                       // 1 pt
        if (id < kickTotal) {
            WhaleSpray burst = kicks[id / counts.x];
            int n = id % counts.x;
            float age = burst.info.x, power = burst.info.y;
            float3 h = hash31(float(n) + burst.info.z * 977), k = hash31(float(n) * 2.3 + burst.info.z * 431 + 5);
            if (power <= 0 || h.z > 0.25 + 0.75 * power) return out;
            float3 from = n % 5 == 4 ? burst.c.xyz : (n % 2 == 0 ? burst.a.xyz : burst.b.xyz);
            float life = 0.55 + 0.85 * k.x;
            if (age > life) return out;
            float slow = (1 - exp(-age * 3.0)) / 3.0;
            float3 v = float3(-0.35 - 1.1 * h.x, (h.y - 0.36) * 1.7, (k.y - 0.4) * 1.0) * (0.45 + 0.75 * power);
            float3 p = from + float3(k.z - 0.6, h.x - 0.5, h.y - 0.5) * float3(0.30, 0.12, 0.2) + v * slow + float3(0, -0.13 * age * age, 0);
            plane = toPlane(f, p);
            size = (0.50 + 1.15 * pow(k.z, 4.0)) * unit;
            light = power * pow(1 - age / life, 1.3) * 1.25 * (0.7 + 0.3 * sin(age * 22 + h.x * 40));
            hue = 0.05 + 0.5 * h.y;
        } else if (id < kickTotal + snapTotal) {
            // 噴氣：一柱星星往上，散成一朵再慢慢落下。
            int j = id - kickTotal, n = j % counts.y;
            WhaleSpray blow = snaps[j / counts.y];
            float age = blow.info.x, power = blow.info.y;
            float3 h = hash31(float(n) + blow.info.z * 613 + 31), k = hash31(float(n) * 1.7 + blow.info.z * 257 + 9);
            if (power <= 0 || h.z > 0.20 + 0.80 * power) return out;
            float life = 0.40 + 0.65 * k.x;
            if (age > life) return out;
            float rise = (0.45 + 1.25 * h.y) * (0.55 + 0.65 * power), slow = (1 - exp(-(age + 0.02) * 4.2)) / 4.2;
            float turn = h.x * TAU, fan = (0.10 + 0.42 * h.y) * k.y;
            float3 p = blow.a.xyz + blow.b.xyz * rise * slow * 1.9 + float3(cos(turn), 0, sin(turn)) * fan * slow * 2.2 + float3(-0.10 * age, -0.20 * age * age, 0);
            plane = toPlane(f, p);
            size = (0.50 + 1.0 * pow(k.z, 4.0)) * unit;
            light = power * pow(1 - age / life, 1.2) * 1.15;
            hue = 0.72 + 0.28 * h.x;
        } else {
            int n = id - kickTotal - snapTotal;
            float3 h = hash31(float(n) + 401), k = hash31(float(n) * 1.31 + 911);
            float age = f.drop.x, leave = 0.34 + 0.34 * h.x, back = 1.52 + 0.42 * k.x;
            float go = smoothstep(leave, leave + 0.42, age), home = smoothstep(back, back + 0.40, age);
            float place = go * (1 - home);
            if (place <= 0) return out;
            float s = 0.10 + 0.72 * h.y;
            float3 inBody = bodyPoint(f, nodes, s, float2((k.y - 0.5) * 0.10, 0.02));
            float3 start = toPlane(f, inBody);
            // 銀河在很遠的天空：平移只跟著一部分。
            float spread = (k.y + k.z + h.z - 1.5) * 0.62, u = (h.x * 2 - 1);
            u = mix(u, u * abs(u), 0.35);
            float2 sky = float2(u * 2.75, 0.62 + 0.24 * u + 0.10 * sin(u * 2.2) + spread) + f.camera.xy * 0.62;
            float2 d = sky - start.xy, turn = float2(-d.y, d.x);
            float curl = sin(place * PI) * (home > 0 ? -0.22 : 0.30) * (0.5 + h.z);
            plane = float3(mix(start.xy, sky, place) + turn * curl, 1);
            size = (0.42 + 1.5 * pow(k.z, 9.0)) * unit * (1 + 0.35 * sin(place * PI));
            light = smoothstep(0.0, 0.12, place) * (0.30 + 0.90 * k.z * k.z) * (0.75 + 0.25 * sin(age * 9 + h.y * 50));
            hue = 0.5 + 0.5 * u * 0.9;
        }
        if (light <= 0.004) return out;
        float glint = size > 1.8 * unit ? 1.0 : 0.0;
        out.flare = glint;
        out.position = toClip(f, plane.xy + out.at * size * (glint > 0 ? 3.2 : 2.0), 0.5);
        out.color = mix(tone(f, hue), f.moon.rgb, 0.45) * light;
        return out;
    }

    fragment float4 whale_star(StarOut in [[stage_in]]) {
        float r = length(in.at) * (in.flare > 0 ? 3.2 : 2.0);
        float v = exp(-r * r * 1.6) * 1.3 + exp(-r * 1.9) * 0.20;
        if (in.flare > 0) {
            float2 a = abs(in.at) * 3.2;
            v += (exp(-a.x * 7) * exp(-a.y * 1.5) + exp(-a.y * 7) * exp(-a.x * 1.5)) * 0.55;
        }
        v *= saturate((1 - length(in.at)) * 3);
        float3 c = in.color * v;
        return float4(c, saturate(max(c.r, max(c.g, c.b)) * 0.92));
    }
    """
}
