/// 發光的東西：龍珠與火焰、眼睛穿過霧的光、衝擊環、金箔。
enum DragonLightShaders {
    static let source = """
    struct DragonQuadOut { float4 position [[position]]; float2 uv; float away; float4 color [[flat]]; };

    // MARK: 龍珠
    vertex DragonQuadOut dragon_pearl_vertex(uint id [[vertex_id]], constant DragonScene &s [[buffer(1)]]) {
        float2 q = float2(float(id & 1) * 2 - 1, float(id >> 1) * 2 - 1) * 4.5;
        DragonQuadOut out;
        out.position = dragon_project(s.pearl.xyz + float3(q * s.pearl.w, 0), s);
        out.uv = q;
        out.away = out.position.w;
        out.color = 0;
        return out;
    }
    fragment DragonPixel dragon_pearl_fragment(DragonQuadOut in [[stage_in]], constant DragonScene &s [[buffer(1)]], depth2d<float> depth [[texture(1)]]) {
        float r = length(in.uv), power = s.pearlLight.w;
        float behind = dragon_distance(depth.read(uint2(in.position.xy))) - in.away;
        float seen = smoothstep(-0.03, 0.03, behind);
        float3 tint = s.pearlLight.rgb;
        // 珠：內裡有緩緩轉的光紋，邊緣一圈反光。
        float ball = smoothstep(1.03, 0.97, r);
        float3 n = float3(in.uv, sqrt(max(0.0, 1 - r * r)));
        float swirl = 0.5 + 0.5 * sin(5 * n.x + 4 * n.y * n.z + 3 * sin(2.5 * n.y + s.eye.z * 2) + s.eye.z * 4);
        float shine = pow(saturate(dot(n, normalize(DRAGON_KEY + float3(0, 0, 1)))), 60.0);
        float3 core = mix(tint * tint * 0.80, tint * 0.72 + 0.28, saturate(n.z * n.z * 0.70 + 0.22 * swirl - 0.05)) * (0.40 + 0.62 * power);
        core += tint * pow(1 - n.z, 2.5) * 0.7 + shine * 0.8 * s.look.x;
        // 火焰：三道往後上方飄的火舌，貼著珠的邊緣。
        float flame = 0;
        for (int k = 0; k < 3; k++) {
            float side = float(k) - 1, y = in.uv.y - 0.35, tall = (k == 1 ? 2.3 : 1.65) * (0.62 + 0.38 * min(power, 1.4));
            float h = saturate(y / tall), sway = side * (0.75 - 0.35 * h) - 0.42 * h * h + 0.16 * h * sin(h * 5 - s.eye.z * 12 + side * 2);
            float wide = 0.42 * pow(1 - h, 0.8) * smoothstep(-0.9, 0.3, y);
            float d = abs(in.uv.x - sway) / max(wide, 0.02);
            flame = max(flame, smoothstep(1.0, 0.25, d) * smoothstep(0.0, 0.12, 1 - h) * step(-0.9, y) * (0.95 - 0.55 * h));
        }
        float halo = exp(-max(r - 1, 0.0) * 1.35) * 0.30 * smoothstep(4.4, 2.2, r);
        float3 light = tint * (flame * 0.85 + halo * power * 0.8);
        float3 c = dragon_encode(core).rgb * ball + dragon_encode(light).rgb * (1 - ball);
        float alpha = max(ball, max(c.r, max(c.g, c.b)));
        DragonPixel out;
        float on = seen * saturate(s.pearl.w * 80);
        out.color = float4(c, alpha) * on;
        out.glow = float4((core * ball * 0.55 + tint * flame * 0.5) * power * on, ball * on);
        return out;
    }

    // MARK: 眼睛：張力高時穿過雲霧，只剩兩點光與橫向的光芒。
    vertex DragonQuadOut dragon_gaze_vertex(uint id [[vertex_id]], uint which [[instance_id]], constant DragonScene &s [[buffer(1)]]) {
        float2 q = float2(float(id & 1) * 2 - 1, float(id >> 1) * 2 - 1);
        float side = which == 0 ? 1.0 : -1.0;
        float3 at = float3(DRAGON_EYE.xy, DRAGON_EYE.z * side) * float3(1.12, 1, 1.12);
        float3 p = s.headP.xyz + dragon_head_turn(at, s) * s.headY.w;
        float facing = dot(normalize(dragon_head_turn(float3(0.72, 0.05, 0.69 * side), s)), dragon_view(p, s));
        DragonQuadOut out;
        out.position = dragon_project(p + float3(q * float2(0.34, 0.16) * s.headY.w * 1.5, 0), s);
        out.uv = q;
        out.away = out.position.w;
        out.color = float4(mix(s.pearlLight.rgb, s.gold.rgb, 0.35), s.burst.z * smoothstep(0.05, 0.5, facing));
        return out;
    }
    fragment DragonPixel dragon_gaze_fragment(DragonQuadOut in [[stage_in]]) {
        float2 q = in.uv * float2(2.1, 1.0);
        // 上眼瞼往鼻樑斜切下來，是兩隻眼睛而不是兩顆燈。
        float almond = smoothstep(0.30, 0.16, length(q * float2(1.0, 1.7))), pupil = smoothstep(0.075, 0.035, length(q * float2(1.6, 0.7)));
        float halo = exp(-dot(in.uv, in.uv) * 9.0) * 0.26, streak = exp(-abs(in.uv.y) * 26) * exp(-in.uv.x * in.uv.x * 5) * 0.35;
        float edge = smoothstep(1.0, 0.6, length(in.uv));
        float3 c = in.color.rgb * ((almond * 1.5 + halo + streak) * (1 - 0.9 * pupil)) * in.color.a * edge;
        float3 e = dragon_encode(c).rgb;
        DragonPixel out;
        out.color = float4(e, max(e.r, max(e.g, e.b)));
        out.glow = float4(c * 0.8, 0);
        return out;
    }

    // MARK: 衝擊環：在雲裡推開的一圈霧浪。
    vertex DragonQuadOut dragon_ring_vertex(uint id [[vertex_id]], constant DragonScene &s [[buffer(1)]]) {
        float2 q = float2(float(id & 1) * 2 - 1, float(id >> 1) * 2 - 1);
        DragonQuadOut out;
        out.position = dragon_project(s.center.xyz + float3(q * 3.8 * float2(1, 0.66), 0), s);
        out.uv = q * 3.8;
        out.away = out.position.w;
        out.color = 0;
        return out;
    }
    fragment DragonPixel dragon_ring_fragment(DragonQuadOut in [[stage_in]], constant DragonScene &s [[buffer(1)]], depth2d<float> depth [[texture(1)]]) {
        float r = length(in.uv), a = atan2(in.uv.y, in.uv.x) / TAU, front = s.burst.x;
        float rough = fbm(float2(cos(a * TAU), sin(a * TAU)) * 2.6 + 3, 3) - 0.45;
        float d = r - front + rough * 0.9 * (1 - 0.85 * s.center.w) * smoothstep(0.0, 1.5, front);
        float wall = exp(-d * d * mix(34.0, 130.0, s.center.w)) * mix(1.0, 0.75, s.center.w) + (1 - 0.7 * s.center.w) * 0.30 * exp(-max(-d, 0.0) * 3.2) * smoothstep(0.05, -0.05, d);
        float2 warp = float2(fbm(in.uv * 1.7 + 4, 3), fbm(in.uv * 1.7 + 19, 3)) * 1.6;
        float curl = smoothstep(0.25, 0.75, fbm(in.uv * 2.6 - normalize(in.uv + 1e-4) * front * 0.8 + warp, 4));
        float3 tint = mix(mix(s.pearlLight.rgb, s.cloudHigh.rgb, saturate(front * 0.45)), s.gold.rgb * 1.4, s.center.w);
        float3 c = tint * wall * mix(0.18 + 1.15 * curl, 0.75, s.center.w) * s.burst.y;
        // 光束：由中心往外的長條。
        float rays = pow(0.5 + 0.5 * sin(a * TAU * 9 + 2 * sin(a * TAU * 4)), 5.0) * exp(-r * 0.9) * smoothstep(front + 0.6, front - 0.2, r) * smoothstep(0.0, 0.35, r);
        c += mix(s.pearlLight.rgb, s.gold.rgb, s.center.w) * rays * s.burst.y * (0.45 + 0.8 * s.center.w) + s.gold.rgb * s.center.w * s.burst.y * (2.6 * exp(-r * r * 20) + 0.55 * exp(-r * 2.6));
        c *= dragon_border(in.position.xy, s) * smoothstep(-0.15, 0.25, dragon_distance(depth.read(uint2(in.position.xy))) - in.away);
        float3 e = dragon_encode(c).rgb;
        DragonPixel out;
        out.color = float4(e, max(e.r, max(e.g, e.b)));
        out.glow = float4(c * 0.30, 0);
        return out;
    }

    // MARK: 金箔：咬住龍珠的地方炸開，再翻著面飄落；位置是秒數的函數。
    vertex DragonQuadOut dragon_leaf_vertex(uint id [[vertex_id]], uint which [[instance_id]], constant DragonScene &s [[buffer(1)]], constant float4 &from [[buffer(4)]]) {
        float3 h = hash31(float(which) + 11.3), g = hash31(float(which) * 1.7 + 402.1);
        float t = max(s.look.w - 0.05 * g.z, 0.0), turn = h.x * TAU, rise = h.y * 2 - 1;
        float3 way = float3(cos(turn) * 1.9, rise * 0.75 + 0.28, sin(turn) * 1.1) * (0.35 + 1.05 * g.x);
        float drag = (1 - exp(-t * 4.2)) / 1.9;
        float3 p = from.xyz + way * drag * 1.75;
        p.y -= 0.42 * t * t * (0.6 + 0.8 * g.y);
        p.x += 0.10 * sin(t * (4 + 4 * h.z) + g.x * TAU) * saturate(t * 2);
        float spin = t * (7 + 9 * g.z) + h.z * TAU, roll = g.y * TAU + t * 2.6;
        float3 x = float3(cos(roll), sin(roll), 0), y = float3(-sin(roll) * cos(spin), cos(roll) * cos(spin), sin(spin)), n = cross(x, y);
        float2 q = float2(float(id & 1) * 2 - 1, float(id >> 1) * 2 - 1);
        float size = 0.009 + 0.021 * h.z * h.z, shown = smoothstep(0.0, 0.05, t) * smoothstep(1.02, 0.55 + 0.25 * g.x, s.look.w);
        DragonQuadOut out;
        out.position = dragon_project(p + (x * q.x + y * q.y * 1.35) * size, s);
        out.uv = q;
        out.away = out.position.w;
        float shine = pow(abs(n.z), 6.0) * 1.3 + pow(saturate(dot(reflect(float3(0, 0, -1), n), DRAGON_KEY)), 10.0) * 2.0;
        out.color = float4(mix(s.gold.rgb, s.metal.rgb, 0.25) * (0.22 + shine), shown);
        return out;
    }
    fragment DragonPixel dragon_leaf_fragment(DragonQuadOut in [[stage_in]]) {
        // 鱗片形：一端圓、一端收尖。
        float2 q = in.uv;
        float d = length(float2(q.x, q.y > 0 ? q.y : q.y * (1.0 - 0.25 * abs(q.x)))) - 0.95 + 0.30 * smoothstep(0.2, -1.0, q.y) * abs(q.x);
        float a = smoothstep(0.06, -0.06, d) * in.color.a;
        float3 c = in.color.rgb * (0.75 + 0.35 * smoothstep(-0.5, 0.0, d));
        DragonPixel out;
        out.color = dragon_encode(c) * a;
        out.glow = float4(c * 0.30, 1) * a;
        return out;
    }
    """
}
