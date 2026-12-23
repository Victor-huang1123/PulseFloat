/// 不會動的東西（木座、轉盤、面板、管座）只在尺寸或配色改變時光線行進一次，每個像素多次取樣，
/// 存成三張貼圖：主燈下的樣子、真空管照上去的光、轉盤燈圈與錶燈照上去的光。之後每幀只要把燈的亮度乘上去，
/// 鼓點就能真的照亮木頭與唱臂座，而每幀的成本幾乎是零。
enum VinylBake {
    static let source = """
    struct VBakeParams {
        float4 view;   // 寬、高（pt）、每 pt 像素數、每 pt 的世界單位
        float4 trim;   // 飾條顏色（線性）、每軸取樣數
    };
    struct VBakeOut {
        float4 beauty [[color(0)]];  // 主燈下的顏色（線性、premultiplied）
        float4 tubes [[color(1)]];   // rgb 真空管光的反射率、a VU 表開口
        float4 ring [[color(2)]];    // rgb 燈圈與錶燈光的反射率、a 轉盤側面
    };

    inline float v_round_slab(float d2, float y, float half_h, float e) {
        float2 w = float2(d2, abs(y) - half_h) + e;
        return min(max(w.x, w.y), 0.0) + length(max(w, 0.0)) - e;
    }
    inline float v_cylinder(float3 p, float r, float half_h, float e) { return v_round_slab(length(p.xz) - r, p.y, half_h, e); }
    inline float v_smax(float a, float b, float k) { return -smin(-a, -b, k); }
    // 面板座標：x、沿面板往上。
    inline float2 v_face(float3 p) { return float2(p.x - V_METER_C.x, dot(p - V_METER_C, V_UP)); }

    // x 距離、y 材質：1 木、2 轉盤、3 橡膠墊、4 面板、5 開口、6 深色金屬、7 亮金屬、8 飾條、9 電極
    float2 v_map(float3 p) {
        // 木座與前緣的金屬飾條
        float2 q = abs(p.xz - float2(0, 0)) - float2(180, 96) + 12;
        float plan = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - 12;
        float wood = v_round_slab(plan, p.y + 10.5, 10.5, 1.6);
        float2 disc = p.xz - V_DISC.xz;
        float r = length(disc);
        wood = max(wood, -(length(float2(r - 90.5, p.y)) - 1.7));
        float2 best = float2(wood, 1);
        float trim = max(plan - 0.35, abs(p.y + 15.2) - 0.75);
        if (trim < best.x) best = float2(trim, 8);
        // 轉盤
        float platter = v_round_slab(r - V_PLATTER_R, p.y - 4.2, 4.2, 0.7);
        if (platter < best.x) best = float2(platter, r < V_DISC_R + 0.6 && p.y > 7.9 ? 3 : 2);
        // 唱臂座
        float3 a = p - float3(V_PIVOT.x, 0, V_PIVOT.z);
        float base = min(v_cylinder(a - float3(0, 2.5, 0), 14.5, 2.5, 0.8), v_cylinder(a - float3(0, 8, 0), 9.0, 8.0, 0.8));
        if (base < best.x) best = float2(base, a.y > 5.2 ? 6 : 7);
        // 面板：正對鏡頭的斜面，兩個錶框往內挖
        float3 c = p - float3(V_METER_X, 0, 0);
        float2 f = v_face(p);
        float slope = dot(p - V_METER_C, V_FACE);
        float side = abs(c.x) - 70.0;
        float body = v_smax(v_smax(side, max(slope, p.y - 45.0), 2.5), max(29.0 - p.z, p.z - 88.0), 2.5);
        float2 m = float2(abs(f.x) - V_METER_DX, f.y - 0.5);
        float hole = sdBox(m, V_METER_HALF, 3.0);
        body = max(body, -max(hole, -slope - 3.0));
        if (body < best.x) best = float2(body, slope < -2.2 && hole < 0.3 ? 5 : 4);
        // 錶框的細金屬圈
        float bezel = max(abs(hole - 0.9) - 0.55, abs(slope) - 0.5);
        if (bezel < best.x) best = float2(bezel, 7);
        // 管座與電極
        float3 t = p - float3(V_TUBE_X, 0, V_TUBE_Z);
        t.x = abs(t.x) - V_TUBE_DX;
        float socket = v_cylinder(t - float3(0, 3.5, 0), 13.0, 4.5, 0.9);
        if (socket < best.x) best = float2(socket, 6);
        float collar = v_cylinder(t - float3(0, 1.2, 0), 15.5, 1.2, 0.5);
        if (collar < best.x) best = float2(collar, 7);
        float3 plate = abs(t - float3(0, 29.5, 0)) - float3(5.2, 11.5, 3.2);
        float inner = length(max(plate, 0.0)) + min(max(plate.x, max(plate.y, plate.z)), 0.0) - 0.5;
        inner = min(inner, v_cylinder(t - float3(0, 16.0, 0), 8.6, 0.35, 0.2));
        inner = min(inner, v_cylinder(t - float3(0, 43.0, 0), 8.2, 0.35, 0.2));
        if (inner < best.x) best = float2(inner, 9);
        return best;
    }
    float3 v_normal(float3 p) {
        const float2 e = float2(1, -1) * 0.06;
        return normalize(e.xyy * v_map(p + e.xyy).x + e.yyx * v_map(p + e.yyx).x + e.yxy * v_map(p + e.yxy).x + e.xxx * v_map(p + e.xxx).x);
    }
    float v_shadow(float3 p, float3 l, float far, float k, int steps) {
        float shade = 1, t = 0.8;
        for (int i = 0; i < steps && t < far; i++) {
            float d = v_map(p + l * t).x;
            shade = min(shade, k * d / t);
            if (shade < 0.01) return 0;
            t += clamp(d, 0.7, 12.0);
        }
        return shade * shade * (3 - 2 * shade);
    }
    float v_occlusion(float3 p, float3 n) {
        float sum = 0, w = 0.5;
        for (int i = 1; i <= 5; i++) { float h = 1.6 * float(i * i) * 0.5; sum += w * (h - v_map(p + n * h).x) / h; w *= 0.72; }
        return saturate(1.0 - sum);
    }
    // 胡桃木：沿 x 的年輪、細長導管與深淺色帶。
    float3 v_walnut(float3 p, thread float &gloss) {
        float3 s = p + float3(37, 0, 12);
        float bend = (vnoise(float2(s.x * 0.007, s.z * 0.03)) - 0.5) * 34 + (vnoise(float2(s.x * 0.022, s.z * 0.06) + 9) - 0.5) * 9;
        float rings = length(float2(s.z * 0.55 + bend, s.y * 0.8 + 46)) * 0.34;
        float line = fract(rings), grain = smoothstep(0.0, 0.75, line) * smoothstep(1.0, 0.86, line);
        float band = vnoise(float2(s.x * 0.006 + 3, s.z * 0.055 + bend * 0.02));
        float pores = vnoise(float2(s.x * 0.10, s.z * 3.6 + s.y * 2.6)), fine = vnoise(float2(s.x * 0.035, s.z * 2.0 + bend * 0.5 + s.y * 1.6));
        float3 c = mix(float3(0.045, 0.019, 0.0095), float3(0.185, 0.083, 0.040), saturate(0.10 + 0.50 * grain + 0.40 * band));
        c *= 0.72 + 0.52 * fine;
        c *= 1.0 - 0.30 * smoothstep(0.70, 0.90, pores);
        c *= 0.90 + 0.20 * vnoise(float2(s.x * 0.12, s.z * 8.0 + s.y * 6.0));
        gloss = 1.0 - 0.5 * smoothstep(0.68, 0.90, pores);
        return c;
    }
    // 位置 p、法線 n 收到的兩支真空管光（1 約為緊貼燈管旁的木頭）。
    float v_tube_light(float3 p, float3 n) {
        float sum = 0;
        for (int k = 0; k < 2; k++) {
            float3 l = v_tube(k) - p;
            float d2 = dot(l, l), d = sqrt(d2);
            float3 dir = l / d;
            sum += saturate(dot(n, dir) * 0.85 + 0.15) / (1.0 + d2 / 900.0) * v_shadow(p + n * 0.5, dir, max(0.0, d - 13.0), 5.0, 14);
        }
        return sum;
    }

    struct VSurface { float3 beauty, tubes, ring; float aperture, rim; };
    VSurface v_shade(float3 p, float3 rd, int id, constant VBakeParams &b) {
        VSurface s = { float3(0), float3(0), float3(0), 0, 0 };
        if (id == 5) { s.aperture = 1; s.beauty = float3(0.004); return s; }
        float3 n = v_normal(p), albedo = float3(0.05);
        float metal = 0, gloss = 1;
        if (id == 1) albedo = v_walnut(p, gloss);
        else if (id == 2) { albedo = float3(0.62, 0.61, 0.59); metal = 1; }
        else if (id == 3) albedo = float3(0.022) * (0.8 + 0.4 * step(0.5, fract(length(p.xz - V_DISC.xz) * 0.22)));
        else if (id == 4) {
            // 髮絲紋沿面板方向，深色陽極處理。
            float brush = vnoise(float2(p.x * 0.05, dot(p, V_UP) * 3.0)) * 0.6 + vnoise(float2(p.x * 0.2 + 5, dot(p, V_UP) * 7.0)) * 0.4;
            albedo = float3(0.115, 0.111, 0.112) * (0.70 + 0.60 * brush);
            metal = 0.86;
            // 面板上緣的倒角接住主燈。
            albedo += 0.5 * smoothstep(1.6, 0.2, length(float2(dot(p - V_METER_C, V_FACE), p.y - 45.0)));
            n = normalize(n + V_UP * (brush - 0.5) * 0.10);
        }
        else if (id == 6) { albedo = float3(0.035, 0.034, 0.036); metal = 0.4; }
        else if (id == 7) { albedo = float3(0.78, 0.77, 0.75); metal = 1; }
        else if (id == 8) { albedo = b.trim.rgb; metal = 0.85; }
        else if (id == 9) { albedo = float3(0.10, 0.095, 0.09); metal = 0.5; }
        float3 l = normalize(V_KEY_POS - p), r = reflect(rd, n);
        float key = saturate(dot(n, l)) * v_shadow(p + n * 0.3, l, 150, 7.5, 34);
        // 燈在左後方不遠處：越往右前方越暗。
        key *= 720.0 * 720.0 / dot(V_KEY_POS - p, V_KEY_POS - p);
        float ao = v_occlusion(p, n);
        float3 sky = mix(float3(0.10, 0.085, 0.075), float3(0.34, 0.35, 0.38), n.y * 0.5 + 0.5) * ao;
        float3 light = float3(2.7, 2.45, 2.1) * key + sky + float3(0.22, 0.20, 0.18) * saturate(dot(n, V_FACE)) * ao;
        // 車削的轉盤上緣：和唱片一樣的雙扇形高光。
        if (id == 2 && n.y > 0.6) {
            float2 e = normalize(p.xz - V_DISC.xz);
            float th = dot(float3(-e.y, 0, e.x), normalize(l - rd));
            albedo *= 0.34 + 1.25 * exp(-th * th / 0.05);
        }
        float f = pow(1.0 - saturate(-dot(rd, n)), 5.0);
        float3 spec = v_env(r) * (0.35 + 0.65 * ao);
        s.beauty = albedo * light * (1.0 - metal * 0.85) + spec * mix(float3(0.045 + 0.6 * f) * gloss, albedo * (0.9 + 0.1 * f), metal);
        // 真空管：漫射，加上漆面裡的倒影。
        float glow = v_tube_light(p, n);
        float mirror = 0;
        if (n.y > 0.8 && p.y < 3) {
            for (int k = 0; k < 2; k++) {
                VRay back = { p, r };
                float2 q = v_axis(back, v_tube(k).xz);
                if (dot(v_tube(k).xz - p.xz, r.xz) > 0)
                    mirror += smoothstep(12.0, 3.0, abs(q.x)) * smoothstep(4.0, 12.0, q.y) * smoothstep(58.0, 42.0, q.y);
            }
        }
        s.tubes = (max(albedo, 0.05) * (metal > 0.9 ? 0.6 : 1.0) * glow + mirror * 0.05 * gloss) * (id == 9 ? 2.2 : 1.0);
        // 轉盤下緣的燈圈與錶窗的漏光。
        float rim = length(p.xz - V_DISC.xz), spill = 0;
        if (id == 1 && n.y > 0.4) spill = exp(-max(0.0, rim - 88.5) / 6.5) * smoothstep(60.0, 0.0, p.y);
        if (id == 4 || id == 7) { float2 m = v_face(p); spill = 0.55 * exp(-max(0.0, sdBox(float2(abs(m.x) - V_METER_DX, m.y - 0.5), V_METER_HALF, 3.0)) / 2.6); }
        s.ring = max(albedo, 0.05) * spill * (id == 7 ? 0.35 : 1.0);
        s.rim = id == 2 && n.y < 0.5 ? 1 : 0;
        return s;
    }

    fragment VBakeOut vinyl_bake(FullscreenOut in [[stage_in]], constant VBakeParams &b [[buffer(0)]]) {
        int side = max(1, int(b.trim.a));
        float4 beauty = 0, tubes = 0, ring = 0;
        for (int i = 0; i < side * side; i++) {
            float2 at = (floor(in.position.xy) + (float2(i % side, i / side) + 0.5) / float(side)) / b.view.z;
            VRay ray = v_ray(at, b.view);
            float t = (ray.o.y - 48.0) / -ray.d.y, end = (ray.o.y + 21.5) / -ray.d.y;
            float2 hit = 0;
            bool found = false;
            for (int j = 0; j < 90 && t < end; j++) {
                hit = v_map(ray.o + ray.d * t);
                if (hit.x < 0.03) { found = true; break; }
                t += hit.x * 0.92;
            }
            float4 c = 0, g = 0, l = 0;
            if (found) {
                VSurface s = v_shade(ray.o + ray.d * t, ray.d, int(hit.y), b);
                c = float4(s.beauty, 1);
                g = float4(s.tubes, s.aperture);
                l = float4(s.ring, s.rim);
            } else {
                // 落在桌布上的接觸陰影。
                float3 p = ray.o + ray.d * end;
                float2 q = p.xz - float2(4, 3);
                c.a = 0.5 * smoothstep(13.0, -9.0, sdBox(q, float2(178, 94), 14)) * edge_mask(at, b.view.xy, 9);
            }
            // 玻璃罩：邊緣菲涅耳與兩道柔光箱的反光。
            for (int k = 0; k < 2; k++) {
                float3 tube = v_tube(k);
                float2 q = v_axis(ray, tube.xz);
                float R = v_glass(q.y);
                if (q.y < V_TUBE_LOW || q.y > V_TUBE_TOP || abs(q.x) > R) continue;
                float u = q.x / R, edge = pow(abs(u), 5.0), top = smoothstep(V_TUBE_TOP - 9, V_TUBE_TOP - 1, q.y);
                float streak = smoothstep(0.10, 0.0, abs(u + 0.55)) * smoothstep(13, 20, q.y) * smoothstep(51, 44, q.y);
                float thin = smoothstep(0.05, 0.0, abs(u - 0.66)) * smoothstep(15, 22, q.y) * smoothstep(46, 36, q.y);
                float3 shine = float3(1.0, 0.97, 0.92) * (streak * 0.95 + thin * 0.35 + top * (0.06 + 0.60 * smoothstep(0.5, 0.0, abs(u + 0.3)))) + float3(0.24, 0.25, 0.27) * edge;
                float veil = 0.10 + 0.34 * edge;
                c = float4(c.rgb * (1 - veil) + shine, c.a + (1 - c.a) * veil);
                g.rgb += (0.03 + 0.22 * edge) * smoothstep(8, 14, q.y);
            }
            beauty += c; tubes += g; ring += l;
        }
        float w = 1.0 / float(side * side);
        VBakeOut out = { beauty * w, tubes * w, ring * w };
        return out;
    }
    """
}
