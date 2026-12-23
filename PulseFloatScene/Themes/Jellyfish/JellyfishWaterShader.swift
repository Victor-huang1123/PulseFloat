/// 海水：海雪與浮游生物、渦環、爆點的生物光波前。
enum JellyfishWaterShader {
    static let source = """

    struct SnowOut { float4 position [[position]]; float2 p; float4 color; float soft; };
    // 渦環經過時把附近的顆粒往外推。
    inline float2 jelly_push(constant JellyFrame &f, float2 p) {
        float2 sum = 0;
        for (int i = 0; i < 4; i++) {
            float4 a = f.rings[i * 2], b = f.rings[i * 2 + 1];
            if (b.z <= 0) continue;
            float2 axis = float2(sin(a.z), cos(a.z));
            float2 d = p - (a.xy - axis * b.y * 1.9 * (1.0 - exp(-a.w * 1.9)));
            float reach = b.y * (0.9 + 1.3 * a.w);
            float k = exp(-dot(d, d) / (reach * reach)) * smoothstep(0.0, 0.18, a.w) * exp(-a.w * 1.6) * b.z;
            sum += (normalize(d + 1e-5) * 0.7 - axis * 0.8) * k * b.y * 0.55;
        }
        return sum;
    }
    // 前 draw.x 顆是平常的海雪；其餘只在爆點時被波前點亮。
    vertex SnowOut jelly_snow_vertex(uint vid [[vertex_id]], uint inst [[instance_id]], constant GPUAudio &audio [[buffer(0)]],
                                     constant JellyFrame &f [[buffer(1)]], constant uint4 &draw [[buffer(3)]]) {
        float3 h = hash31(float(inst) * 1.37 + 3.1), g = hash31(float(inst) * 2.11 + 71.7);
        bool bloom = inst >= draw.x;
        float live = f.view.w, settled = 1.0 - live;
        float near = h.z * h.z;
        // 視差用 1/4 的倍數（橫向再減半），漂流距離每 8 單位歸零時才接得起來。
        float speed = (1.0 + floor(near * 3.99)) * 0.25;
        float drift = settled > 0.5 ? 0.0 : f.view.z;
        float2 cell = fract(float2(h.x + drift * speed * 0.5 * (h.y > 0.5 ? 1.0 : 2.0), h.y - drift * speed));
        float2 p = (cell - 0.5) * float2(2.72, 1.06);
        // 靜止位置與漂流中的位置不同：先淡出、再於新位置淡入。
        float fade = abs(2.0 * settled - 1.0);
        fade *= smoothstep(0.0, 0.08, cell.x) * smoothstep(1.0, 0.92, cell.x) * smoothstep(0.0, 0.1, cell.y) * smoothstep(1.0, 0.9, cell.y);
        p += jelly_push(f, p) * live;
        float px = f.map.z / 310.0;
        float size = (0.75 + 1.5 * near) * px, light = 0, base = (0.16 + 0.34 * g.x) * (1.0 - 0.5 * f.drop.z);
        float soft = 0;
        if (!bloom && g.y > 0.93) { size *= 3.4; base *= 0.28; soft = 1; }  // 失焦的大顆粒
        for (int i = 0; i < 6; i++) {
            float age = audio.snaps[i].x, power = audio.snaps[i].y;
            if (power <= 0 || soft > 0) continue;
            float pick = hash21(float2(float(inst) * 0.173, audio.snaps[i].w * 61.0));
            if (pick < 0.02 + 0.06 * power) light += power * exp(-age * 8.0) * (1.0 - exp(-age * 90.0 - 0.7));
        }
        light *= audio.clock.w;
        if (f.drop.x > 0) {
            float2 away = p - f.front.xy;
            float d = length(away), since = f.front.w - jelly_arrival(d) - 0.03 * g.z;
            if (since > 0) {
                float burn = exp(-since * 7.0) * 1.5 + 0.50 * exp(-since * (1.3 + 1.6 * g.x)) * (0.65 + 0.35 * sin(since * (14.0 + 16.0 * g.y) + g.x * TAU));
                burn *= smoothstep(2.35, 1.7, f.front.w) * f.drop.x;
                light += burn * (bloom ? 0.30 + 0.9 * g.y * g.y : soft > 0 ? 0.22 : 0.8);
                p += away / max(d, 1e-3) * 0.050 * (1.0 - exp(-since * 5.0)) * exp(-since * 1.1);
                p += (curl(p * 3.0, 0.5) * 0.010) * since;
            }
            if (bloom) { base = 0; size *= 0.86; }
        } else if (bloom) { base = 0; }
        light *= live;
        float power = base * fade + light;
        float grow = 1.0 + 1.4 * saturate(light);
        float radius = max(size * grow, 0.55);
        float wide = soft > 0 ? 1.0 : 2.2;
        float2 q = float2(vid & 1, vid >> 1) * 2.0 - 1.0;
        SnowOut o;
        o.position = power < 0.004 ? float4(-9, -9, 0, 1) : jelly_place(f, p, q * radius * wide / f.map.z);
        o.p = q * wide;
        float3 cool = palette3(f.tint, 0.15 + 0.7 * saturate(p.x / 2.6 + 0.5));
        o.color = float4(mix(cool, float3(1), 0.10 + 0.30 * saturate(light - 0.5)) * power * min(1.0, size * grow / 0.55), saturate(light));
        o.soft = soft;
        return o;
    }
    fragment JellyOut jelly_snow_fragment(SnowOut in [[stage_in]]) {
        float r2 = dot(in.p, in.p);
        float shape = in.soft > 0 ? smoothstep(1.0, 0.75, r2) * (0.6 + 0.4 * r2) : exp(-r2 * 1.7);
        JellyOut o;
        float3 c = in.color.rgb * shape;
        o.color = jelly_solid(c, 0);
        o.light = float4(c * in.color.a * 0.7, 0);
        return o;
    }

    // MARK: 渦環
    struct RingOut { float4 position [[position]]; float3 at; float power; };
    vertex RingOut jelly_ring_vertex(uint vid [[vertex_id]], uint inst [[instance_id]], constant JellyFrame &f [[buffer(1)]]) {
        float4 a = f.rings[inst * 2], b = f.rings[inst * 2 + 1];
        float age = a.w, phi = float(vid >> 1) / 72.0 * TAU, v = (vid & 1) ? 1.0 : -1.0;
        float th = a.z, pt = b.x;
        float3 U = float3(cos(th), -sin(th), 0), A = float3(sin(th) * cos(pt), cos(th) * cos(pt), sin(pt)), V = cross(U, A);
        float open = 1.0 - exp(-age * 2.4);
        float radius = 0.72 + 0.85 * open;
        // 往後走的同時起了波紋，最後鬆開。
        radius *= 1.0 + 0.022 * sin(phi * 4.0 + b.w * 30.0 - age * 2.0) * open;
        float tube = 0.12 + 0.34 * open;
        float back = 0.50 + 2.1 * (1.0 - exp(-age * 1.9));
        float3 p = (U * cos(phi) + V * sin(phi)) * (radius + v * tube) - A * back;
        RingOut o;
        o.position = b.z > 0 ? jelly_place(f, a.xy + float2(sin(th), cos(th)) * b.y * 0.25, p.xy * b.y) : float4(-9, -9, 0, 1);
        o.at = float3(phi, v, age);
        o.power = b.z * smoothstep(1.35, 0.35, age) * exp(-age * 1.3) * (0.62 + 0.38 * sin(phi)) * f.view.w * f.drop.w;
        return o;
    }
    fragment JellyOut jelly_ring_fragment(RingOut in [[stage_in]], constant JellyFrame &f [[buffer(1)]]) {
        float v = in.at.y;
        float roll = 0.5 + 0.5 * sin(in.at.x * 3.0 + v * 5.0 - in.at.z * 9.0);
        // 捲動的薄霧加一圈細碎的光點，不是一條鐵絲。
        float mist = vnoise(float2(in.at.x * 5.0 / TAU * 6.0, v * 2.2 - in.at.z * 3.0));
        float2 grid = float2(in.at.x * 150.0 / TAU, v * 5.0 + 9.0), cell = floor(grid);
        float2 dot2 = fract(grid) - 0.3 - 0.4 * hash22(cell + 3.0);
        float speck = exp(-dot(dot2, dot2) * 26.0) * step(0.45, hash21(cell)) * hash21(cell + 9.0);
        float shape = (exp(-v * v * 4.0) * (0.12 + 0.42 * mist) + jelly_bump((v - 0.3 * (roll - 0.5)) / 0.30) * 0.16 + speck * 0.9 * exp(-v * v * 3.0)) * smoothstep(1.0, 0.7, abs(v));
        float3 c = mix(mix(f.tint[0].rgb, f.tint[1].rgb, 0.4 + 0.6 * roll), float3(1), 0.15) * shape * in.power * 1.15;
        JellyOut o;
        o.color = jelly_solid(c, 0);
        o.light = float4(c * 0.6, 0);
        return o;
    }

    // MARK: 爆點波前（一圈薄薄的光，主要的光點是被它點亮的浮游生物）
    fragment JellyOut jelly_front_fragment(FullscreenOut in [[stage_in]], constant JellyFrame &f [[buffer(1)]]) {
        float2 p = (in.position.xy - f.view.xy * 0.5) * float2(1, -1) / f.map.xy;
        float2 d = p - f.front.xy;
        float r = length(d), th = atan2(d.y, d.x);
        float warp = (vnoise(float2(cos(th), sin(th)) * 2.6 + f.drop.y * 9.0) - 0.5) * 0.16 * saturate(f.front.z);
        float x = r - f.front.z * (1.0 + warp);
        float veil = 0.55 + 0.9 * vnoise(float2(th * 9.0, x * 5.0 + 20.0));
        float shell = jelly_bump(x / 0.018) * 0.40 + (x < 0 ? exp(x * 7.5) * 0.22 * veil : exp(-x * 60.0) * 0.22);
        float power = shell * exp(-f.front.w * 2.6) * f.drop.x * f.view.w * smoothstep(0.0, 0.05, f.front.w + 0.03);
        float3 c = mix(f.tint[1].rgb, f.tint[2].rgb, saturate(0.5 + p.x * 0.5)) * power;
        JellyOut o;
        o.color = jelly_solid(c, 0);
        o.light = float4(c * 0.5, 0);
        return o;
    }

    """
}
