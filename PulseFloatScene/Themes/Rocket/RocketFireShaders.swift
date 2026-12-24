/// 發光的東西：引擎火焰、真空中的藍色尾焰、燈、分離時的氣環、冰屑與水珠。每個都是一片四邊形。
enum RocketFireShaders {
    static let source = """
    struct RocketSpark {
        float4 place;   // 世界座標、半徑
        float4 axis;    // 方向 xy、長度、種類
        float4 color;   // 線性顏色、強度
        float4 extra;   // 依種類：火焰是時間、地面高度、擴散
    };
    struct RocketSparkOut {
        float4 position [[position]];
        float2 at;      // 四邊形裡的位置（沿軸、橫向，單位是世界單位）
        float2 world;
        uint id [[flat]];
    };

    vertex RocketSparkOut rocket_spark_vertex(uint corner [[vertex_id]], uint id [[instance_id]], const device RocketSpark *sparks [[buffer(0)]],
                                              constant RocketView &v [[buffer(1)]], constant float &height [[buffer(3)]]) {
        RocketSpark s = sparks[id];
        float2 q = float2(corner & 1, corner >> 1) * 2 - 1;
        float2 axis = s.axis.xy, side = float2(-axis.y, axis.x);
        float2 at;
        if (s.axis.w < 1.5) {          // 火焰
            float wide = s.place.w * (s.axis.w < 0.5 ? 3.4 : 4.6) + s.axis.z * (s.axis.w < 0.5 ? 0.10 : 0.30);
            at = float2(mix(-s.place.w * 2.0, s.axis.z * 1.25, q.x * 0.5 + 0.5), q.y * wide);
        } else {
            at = q * s.place.w * (s.axis.w < 2.5 ? 5.0 : s.axis.w < 3.5 ? 1.25 : 1.6);
        }
        RocketSparkOut out;
        out.world = s.place.xy + axis * at.x + side * at.y;
        out.position = rocket_clip(float3(out.world, s.place.z), v, height);
        out.at = at;
        out.id = id;
        return out;
    }

    // 溫度 → 顏色：外焰暗紅、本體橘、芯是帶金的白。
    inline float3 rocket_heat(float t) {
        t = max(t, 0.0);
        return float3(1.0, 0.36, 0.07) * t * 2.2 + float3(1.0, 0.72, 0.30) * t * t * 3.2 + float3(0.95, 0.95, 0.85) * t * t * t * 2.6;
    }

    fragment float4 rocket_spark_fragment(RocketSparkOut in [[stage_in]], const device RocketSpark *sparks [[buffer(0)]], texture3d<float> solid [[texture(0)]]) {
        RocketSpark s = sparks[in.id];
        float2 p = in.at;
        float r = s.place.w;
        float3 c = 0;
        if (s.axis.w < 0.5) {
            float L = s.axis.z, u = p.x / L, time = s.extra.x;
            if (u > 1.25) return 0;
            float2 q = float2(p.x * 0.42 - time * 9.0, p.y * 0.55);
            float n = solid.sample(rocketSolid, float3(q * 0.55, 0.21)).r - 0.5, m = solid.sample(rocketSolid, float3(q * 1.7 + 0.3, 0.63)).r - 0.5;
            float grow = smoothstep(0.0, 0.9, u);
            float y = p.y + (n * 0.9 + m * 0.35) * r * (0.35 + 2.4 * grow);
            float w = r * (0.92 + 0.45 * smoothstep(0.0, 0.25, u) + 0.75 * u) * (1 - 0.72 * smoothstep(0.45, 1.2, u)) + 0.02;
            float e = y / w;
            float along = smoothstep(-0.12, 0.05, p.x) * (1 - smoothstep(0.45, 1.08, u + n * 0.35));
            float outer = exp(-e * e * 1.7) * along;
            float inner = exp(-e * e * 7.0) * smoothstep(-0.05, 0.05, p.x) * (1 - smoothstep(0.15, 0.85, u));
            // 激波鑽石：間距隨著噴流變寬，亮度逐顆遞減。
            float pitch = r * 3.0, k = p.x / pitch, f = abs(fract(k) - 0.5) * 2;
            float2 dd = float2((1 - f) * 0.5 * pitch / (r * 0.95), p.y / (r * 0.62 * (0.35 + f)));
            float gems = exp(-dot(dd, dd) * 1.6) * step(0.0, p.x) * exp(-k * 0.20) * (1 - smoothstep(0.55, 0.95, u));
            c = rocket_heat(outer * (0.36 + 0.75 * n + 0.45 * m) + inner * 0.50 * (0.75 + 0.8 * m)) + float3(1.0, 0.84, 0.58) * gems * 3.0;
            c += float3(1.0, 0.42, 0.12) * 0.12 * exp(-p.y * p.y / (r * r * 9 + L * L * 0.0016)) * along;
            // 打到台面就被導焰槽帶走。
            c *= smoothstep(s.extra.y - 0.16, s.extra.y + 0.05, in.world.y);
        } else if (s.axis.w < 1.5) {
            // 真空中的尾焰：向外張開、又淡又冷，只有噴口附近亮。
            float L = s.axis.z, u = max(p.x, 0.0) / L, w = r + 0.24 * L * pow(u, 0.72);
            float e = p.y / w, shell = exp(-pow(abs(e) - 0.72, 2.0) * 16) * 0.5 + exp(-e * e * 2.2);
            float falloff = exp(-u * 4.2) * (1 - smoothstep(0.6, 1.2, u)) * smoothstep(-r, r * 0.4, p.x);
            c = s.color.rgb * shell * falloff * 1.6;
            float2 k = p / float2(r * 3.2, r * 0.75);
            c += (s.color.rgb * 0.5 + 0.5) * 7.0 * exp(-dot(k, k)) * step(-r * 0.6, p.x);
        } else if (s.axis.w < 2.5) {
            float d = length(p) / r;
            c = s.color.rgb * (exp(-d * d * 2.4) * 2.4 + 0.20 * exp(-d * 1.25) * (1 - smoothstep(3.5, 5.0, d)));
        } else if (s.axis.w < 3.5) {
            // 分離的氣環：沿著箭身方向壓扁的圓環，邊緣是亂的。
            float2 q = p / float2(r * 0.34, r);
            float a = atan2(q.y, q.x), n = solid.sample(rocketSolid, float3(cos(a) * 0.3 + 0.5, sin(a) * 0.3 + 0.5, s.extra.x * 0.5)).r;
            float d = length(q) - 0.72 - 0.3 * (n - 0.5);
            c = s.color.rgb * (exp(-d * d * 38) * (0.3 + 1.2 * n) + 0.18 * exp(-max(d, 0.0) * 9) * step(length(q), 1.2) * n);
        } else {
            // 冰屑：不規則的薄片，翻面時閃一下。
            float2 q = p / r;
            float d = max(abs(q.x + q.y * 0.35), abs(q.y * 1.35 - q.x * 0.2));
            c = s.color.rgb * (1 - smoothstep(0.72, 1.0, d));
        }
        c *= s.color.a;
        float top = max(c.r, max(c.g, c.b));
        return float4(c, 1 - exp(-top * (s.axis.w > 3.5 ? 1.6 : 0.8)));
    }

    """
}
