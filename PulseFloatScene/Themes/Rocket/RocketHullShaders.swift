/// 火箭、發射塔與海岸的網格。
enum RocketHullShaders {
    static let source = """
    struct RocketHullOut {
        float4 position [[position]];
        float3 world, normal, local;
        float2 coord;
        float id [[flat]];
        int material [[flat]];
        float4 look [[flat]];
    };

    vertex RocketHullOut rocket_hull_vertex(uint id [[vertex_id]], const device RocketVertex *vertices [[buffer(0)]], constant RocketView &v [[buffer(1)]],
                                            constant RocketPart *parts [[buffer(2)]], constant float &height [[buffer(3)]]) {
        RocketVertex in = vertices[id];
        constant RocketPart &part = parts[int(in.position.w + 0.5)];
        float4 p = float4(in.position.xyz, 1);
        float3 n = in.normal.xyz;
        RocketHullOut out;
        out.world = float3(dot(part.x, p), dot(part.y, p), dot(part.z, p));
        out.normal = float3(dot(part.x.xyz, n), dot(part.y.xyz, n), dot(part.z.xyz, n));
        out.local = in.position.xyz;
        out.coord = in.coord.xy;
        out.id = in.coord.z;
        out.material = int(in.normal.w + 0.5);
        out.look = part.look;
        // 看不見的零件收成一點，不必送進光柵化。
        out.position = part.look.x > 0.001 ? rocket_clip(out.world, v, height) : float4(0, 0, -2, 1);
        return out;
    }

    // 反鋸齒的細線：x 是離線的距離，w 是線寬。
    inline float rocket_line(float x, float w) { float f = fwidth(x); return (1 - smoothstep(w, w + max(f, 1e-5) * 1.2, abs(x))) * saturate(w * 2.2 / max(f, 1e-5)); }

    fragment float4 rocket_hull_fragment(RocketHullOut in [[stage_in]], bool front [[front_facing]], constant RocketView &v [[buffer(1)]],
                                         constant float4 *levels [[buffer(4)]], texture3d<float> solid [[texture(0)]]) {
        float3 n = normalize(in.normal), p = in.world, eye = float3(0, 0, 1);
        if (n.z < 0) n = -n;
        float3 rel = p - float3(v.anchor.z, 0, 0);
        float3 albedo = float3(0.05);
        float gloss = 0.15, power = 24, metal = 0;
        float3 glow = 0;
        switch (in.material) {
        case 0: {   // 白漆箭身：分段接縫、鉚接線與一圈配色識別帶
            float u = in.coord.x * 12, y = in.coord.y;
            float seams = rocket_line(fract(y * 1.72 + 0.31) - 0.5, 0.010) * 0.55 + rocket_line(fract(y * 6.88 + 0.13) - 0.5, 0.012) * 0.16;
            float ribs = rocket_line(fract(u) - 0.5, 0.014) * 0.16;
            albedo = float3(0.74, 0.75, 0.77) * (0.93 + 0.10 * hash21(float2(floor(u + 0.5), floor(y * 1.72 + 0.81))));
            albedo *= 1 - saturate(seams + ribs);
            float band = smoothstep(4.02, 4.03, y) * (1 - smoothstep(4.13, 4.14, y)) + smoothstep(4.17, 4.175, y) * (1 - smoothstep(4.20, 4.205, y));
            band += smoothstep(0.80, 0.81, y) * (1 - smoothstep(0.88, 0.89, y)) * 0.8;
            albedo = mix(albedo, v.tone[1].rgb * 0.60, band);
            // 結霜：液氧槽的位置最厚，往溫暖的兩端變薄。
            float frost = solid.sample(rocketSolid, float3(in.coord.x * 2.0, y * 0.42, 0.3)).r;
            float cold = smoothstep(1.55, 2.4, y) * (1 - smoothstep(3.0, 3.34, y)) + smoothstep(3.76, 3.9, y) * (1 - smoothstep(4.0, 4.5, y)) * 0.8;
            frost = smoothstep(0.42, 0.72, frost + 0.30 * cold - 0.18) * cold * in.look.z;
            albedo = mix(albedo, float3(0.90, 0.94, 1.0), frost * 0.8);
            // 靠近引擎的地方有返航留下的煙燻。
            albedo *= 1 - 0.32 * (1 - smoothstep(0.5, 1.5, y)) * step(y, 3.3);
            gloss = mix(0.30, 0.04, frost); power = 42;
            break;
        }
        case 1: albedo = float3(0.030, 0.032, 0.036); gloss = 0.32; power = 36; break;
        case 2: {
            albedo = float3(0.24, 0.22, 0.21); gloss = 0.9; power = 18; metal = 1;
            glow = float3(1.0, 0.30, 0.06) * in.look.y * (front ? 1.0 : 1.0) * 1.8 * (1 - smoothstep(0.0, 0.3, in.local.y));
            break;
        }
        case 3: albedo = mix(float3(0.24, 0.25, 0.27), float3(0.36, 0.13, 0.08), 0.35); gloss = 0.22; power = 20; break;
        case 4: {   // 遠處的建築：幾扇還亮著的窗
            albedo = float3(0.035, 0.038, 0.045);
            float2 g = float2(in.coord.x * 6.0, in.coord.y * 5.5), c = abs(fract(g) - 0.5);
            float lit = step(0.80, hash21(floor(g) + in.id * 7.0)) * step(c.x, 0.30) * step(c.y, 0.22) * step(0.5, in.normal.z);
            glow = float3(1.0, 0.62, 0.28) * lit * 0.42;
            break;
        }
        case 5: albedo = float3(0.15, 0.15, 0.155); break;
        case 6: albedo = float3(0.42, 0.43, 0.45); gloss = 0.25; power = 30; break;
        default: albedo = float3(0.20, 0.205, 0.22); gloss = 0.5; power = 20; metal = 0.5; break;
        }
        bool distant = in.material == 4 || in.material == 6 || p.z < -0.9;
        float ground = v.keyTone.w;
        float3 light = 0, shine = 0;
        // 台邊的兩盞泛光燈：由下往上照，越高越暗。
        for (int k = 0; k < 2; k++) {
            float3 lamp = k == 0 ? float3(3.9, 0.10, 2.3) : float3(-3.6, 0.10, 2.2);
            float3 l = lamp - rel;
            float d2 = dot(l, l);
            l /= sqrt(d2);
            float reach = (k == 0 ? 1.0 : 0.20) * 25.0 / (11.0 + d2) * (distant ? 0.16 : 1.0);
            light += v.keyTone.rgb * ground * reach * saturate(dot(n, l));
            shine += v.keyTone.rgb * ground * reach * pow(saturate(dot(n, normalize(l + eye))), power);
        }
        // 軌道上的太陽：從側後方來的硬光，加上地球的藍色反光。
        float3 sun = float3(1.0, 0.80, 0.58) * v.key.w;
        light += sun * saturate(dot(n, v.key.xyz)) * 2.3;
        shine += sun * pow(saturate(dot(n, normalize(v.key.xyz + eye))), power) * 2.0;
        light += float3(0.10, 0.24, 0.52) * v.film.y * (0.20 + 0.55 * saturate(-n.y * 0.7 + 0.3));
        // 夜空與光柱從背後勾出輪廓。
        float rim = pow(1 - saturate(n.z), 3.0) * (1 - 0.75 * saturate(n.y));
        light += (v.night.rgb * 2.0 + v.tone[1].rgb * (0.020 + 0.09 * v.mood.x * (0.4 + v.mood.z * v.mood.w))) * (0.35 + 1.8 * rim) * (1 - v.film.y);
        // 引擎的火光。
        float3 toward;
        float3 fire = rocket_fire_light(p, v, toward);
        light += fire * saturate(dot(n, toward) * 0.75 + 0.25) * 0.75;
        shine += fire * pow(saturate(dot(n, normalize(toward + eye))), power) * 0.6;
        float3 c = albedo * light * (1 - 0.6 * metal) + shine * gloss * mix(float3(1), albedo * 3.0, metal);
        if (metal > 0) c += albedo * (0.10 + 0.5 * rim) * (v.keyTone.rgb * ground * 0.7 + float3(0.2, 0.4, 0.8) * v.film.y * 0.5);
        if (distant) c = mix(c, v.night.rgb * 1.6, 0.35);
        float a = in.look.x;
        return float4(c + glow, 1) * a;
    }

    """
}
