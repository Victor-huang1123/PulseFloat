/// 天空、夕陽、濕柏油路與霓虹格線：一個全畫面的 fragment，地面用射線與平面的交點解析計算。
enum OutrunWorldShaders {
    static let text = """
    // MARK: 天空
    // s 是天空座標（地平線 y = 0）；pixel 是一個像素的大小。
    inline float3 outrun_sky(float2 s, float pixel, constant OutrunScene &S, bool stars, thread float &disc) {
        float e = max(s.y, 0.0), x = s.x - S.sun.x;
        float3 c = mix(S.color[2].rgb * 0.62, S.color[1].rgb * 0.62, smoothstep(0.0, 0.20, e));
        c = mix(c, S.color[0].rgb, smoothstep(0.12, 0.50, e));
        float dusk = 1 - 0.75 * S.mood.x;
        c *= mix(1.0, 0.42, smoothstep(0.25, 1.35, abs(x))) * dusk;
        float2 q = float2(x, s.y - S.sun.y);
        float d = length(q), out_ = max(d - S.sun.z, 0.0);
        float up = smoothstep(-S.sun.z * 1.1, S.sun.z * 0.2, S.sun.y);
        c += (S.color[4].rgb * 0.42 * exp(-out_ / 0.055) + S.color[2].rgb * 0.30 * exp(-out_ / 0.20)) * (0.25 + 0.75 * up) * dusk;
        // 貼著地平線的薄雲，下緣被夕陽照亮。
        if (S.frame.z > 0.5) {
            float2 w = float2(s.x * 1.7 + 3.0, s.y * 15.0);
            float n = fbm(w, 3), lit = fbm(w + float2(0.05, -0.5), 3);
            float band = smoothstep(0.50, 0.72, n) * smoothstep(0.03, 0.12, e) * smoothstep(0.46, 0.20, e);
            c = mix(c, mix(S.color[1].rgb * 0.35, S.color[4].rgb * 0.75, saturate(0.35 + (n - lit) * 5.0) * exp(-abs(x) * 0.9)) * dusk, band * 0.55);
        }
        if (stars) {
            float2 g = s * 34.0, i = floor(g), h = hash22(i + 7.0);
            float r = length(fract(g) - 0.25 - h * 0.5) / (34.0 * pixel);
            c += step(0.90, hash21(i)) * (0.3 + h.x) * exp(-r * r * 1.4) * smoothstep(0.16, 0.42, e) * (0.55 + 0.8 * S.mood.x);
        }
        // 夕陽：上緣到下緣的漸層，被一條條往下移動、越往下越寬的橫縫切開。
        disc = smoothstep(pixel, -pixel, d - S.sun.z);
        if (disc > 0) {
            float t = saturate(0.5 + 0.5 * q.y / S.sun.z);
            float3 sun = mix(S.color[4].rgb * 1.05, S.color[3].rgb * 1.55, smoothstep(0.30, 0.95, t));
            sun *= 1 - 0.20 * smoothstep(0.75, 1.0, d / S.sun.z);
            float top = S.sun.y + S.sun.z * 0.62, v = saturate((top - s.y) / (S.sun.z * 1.05));
            float cell = S.sun.z * 1.05 / 7.0, row = fract(v * 7.0 - S.sun.w) - 0.5;
            float gap = mix(0.05, 0.30, v) * smoothstep(0.0, 0.06, v);
            float slit = smoothstep(pixel, -pixel, (abs(row) - gap) * cell) * step(s.y, top);
            c = mix(c, sun, disc * (1 - slit * 0.94));
        }
        return c;
    }

    // MARK: 給路面反射用的天空（低解析度；y 是地平線以上）
    constant float2 outrunMirror = float2(1.7, 0.9);
    fragment float4 outrun_mirror_fragment(FullscreenOut in [[stage_in]], constant OutrunScene &S [[buffer(0)]]) {
        float2 s = float2((in.uv.x * 2 - 1) * outrunMirror.x, (1 - in.uv.y) * outrunMirror.y);
        float disc;
        return float4(outrun_sky(s, outrunMirror.y * fwidth(in.uv.y), S, false, disc), 1);
    }
    inline float2 outrun_mirror_uv(float2 s) { return float2(s.x / outrunMirror.x * 0.5 + 0.5, 1 - s.y / outrunMirror.y); }

    // MARK: 柏油的質地（可以無縫重複；r 顆粒、g 水窪、b 反光的石英、a 波紋）
    inline float outrun_tile(float2 p, float period) {
        float2 i = floor(p), f = fract(p);
        f = f * f * (3 - 2 * f);
        #define H(o) hash21(fmod(i + o, period) + period * 3.1)
        return mix(mix(H(float2(0, 0)), H(float2(1, 0)), f.x), mix(H(float2(0, 1)), H(float2(1, 1)), f.x), f.y);
        #undef H
    }
    fragment float4 outrun_asphalt_fragment(FullscreenOut in [[stage_in]]) {
        float2 u = in.uv;
        float grain = 0.5 * outrun_tile(u * 256, 256) + 0.3 * outrun_tile(u * 128, 128) + 0.2 * outrun_tile(u * 37, 37);
        float pool = 0.50 * outrun_tile(u * 5, 5) + 0.28 * outrun_tile(u * 11, 11) + 0.15 * outrun_tile(u * 23, 23) + 0.07 * outrun_tile(u * 61, 61);
        float glint = pow(outrun_tile(u * 256 + 0.5, 256), 18.0);
        float ripple = 0.6 * outrun_tile(u * 48 + 5, 48) + 0.4 * outrun_tile(u * 97 + 9, 97);
        return float4(grain, pool, glint, ripple);
    }

    // MARK: 全畫面
    struct OutrunWorldOut {
        float4 position [[position]];
        float3 ray;
        float3 car [[flat]];     // 車在地面上的位置與離地高度
        float2 heading [[flat]];
    };
    vertex OutrunWorldOut outrun_world_vertex(uint id [[vertex_id]], constant OutrunScene &S [[buffer(0)]]) {
        float2 p = float2(float((id << 1) & 2), float(id & 2)), px = p * outrun_size(S);
        OutrunWorldOut out;
        out.position = float4(p * float2(2, -2) + float2(-1, 1), 0, 1);
        float2 at = (px - S.screen.xy) * S.screen.w / S.camera.w;
        out.ray = S.forward.xyz + S.right.xyz * at.x - S.up.xyz * at.y;
        OutrunPose pose = outrun_pose(S.drop.x, S);
        out.car = float3(pose.at.x, pose.at.z, pose.at.y);
        out.heading = normalize(pose.forward.xz + float2(0, 1e-4));
        return out;
    }

    // 大鼓的光：每一下由車底出發，在畫面上等速往地平線衝。near 是（車尾距離 ÷ 這一點的距離）。
    inline float outrun_rush(float near, float side, constant GPUAudio &A, float amount) {
        float sum = 0;
        for (int i = 0; i < 6; i++) {
            float4 k = A.kicks[i];
            if (k.y <= 0 || k.x > 0.95) { continue; }
            float gap = near - 0.88 * (1 - k.x / 0.42), power = k.y * k.y;
            float shape = gap < 0 ? exp(-gap * gap / 0.0009) : exp(-gap / 0.13);
            float wide = exp(-max(side - 3.6, 0.0) / (0.6 + 30.0 * power));
            sum += shape * power * wide * exp(-max(k.x - 0.40, 0.0) / 0.12) * smoothstep(1.45, 1.0, near);
        }
        return sum * (0.4 + 0.6 * amount);
    }

    // 爆點裡夕陽放出的光：慢慢轉的光芒，加上每一下大鼓往外擴的一圈日冕。q 以夕陽的中心為原點。
    inline float3 outrun_corona(float2 q, constant OutrunScene &S, constant GPUAudio &A) {
        float r = length(q), out_ = max(r - S.sun.z, 0.0);
        float2 ray = q / max(r, 1e-3);
        float turn = S.drop.x * 0.55, c = cos(turn), s = sin(turn);
        ray = float2(ray.x * c - ray.y * s, ray.x * s + ray.y * c);
        float beam = smoothstep(0.42, 0.85, vnoise(ray * 5.0 + 9.0)) + 0.5 * smoothstep(0.5, 0.9, vnoise(ray * 13.0 + 3.0));
        float3 light = S.color[4].rgb * beam * 0.34 * exp(-out_ / 0.34);
        for (int i = 0; i < 6; i++) {
            float4 k = A.kicks[i];
            if (k.y <= 0 || k.x > 0.8) { continue; }
            float d = (out_ - (k.x + 0.02) * 1.5) / (0.020 + 0.05 * k.x);
            light += (S.color[4].rgb * 0.7 + S.color[9].rgb * 0.3) * exp(d < 0 ? d * 0.45 : -d * d) * k.y * k.y * 0.75 * exp(-k.x / 0.28) * (0.4 + 0.6 * S.mood.y);
        }
        return light * S.drop.z;
    }

    fragment float4 outrun_world_fragment(OutrunWorldOut in [[stage_in]], constant OutrunScene &S [[buffer(0)]], constant GPUAudio &A [[buffer(1)]],
                                          texture2d<float> mirror [[texture(0)]], texture2d<float> asphalt [[texture(1)]]) {
        constexpr sampler ground(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(8));
        float2 px = in.position.xy;
        float mask = outrun_mask(px, S), pixel = S.screen.w;
        float3 ray = in.ray;
        float2 s = float2(ray.x, ray.y) / max(ray.z, 0.05) * outrunLens;
        if (ray.y > 0) {
            float disc;
            float3 c = outrun_sky(s, pixel * outrunLens / S.camera.w, S, S.frame.z > 0.5, disc);
            if (S.drop.z > 0) { c += outrun_corona(s - S.sun.xy, S, A) * (1 - disc); }
            return float4(c * 0.95, 0.95) * max(mask, disc * outrun_rim(px, S));
        }
        if (mask < 0.002) { return float4(0); }
        float reach = S.camera.y / max(-ray.y, 1e-4);
        float3 p = S.camera.xyz + ray * reach;
        float dist = min(p.z, 900.0), z = p.z + S.road.x, x = p.x - outrunRoadX, side = abs(x);
        float amount = S.mood.y, wet = S.road.z;
        float px1 = pixel / S.camera.w * reach, pz1 = px1 * reach / S.camera.y;
        // 斜線在畫面上的寬度也看 z 方向的變化，否則遠處的線會斷成虛線。
        float slope = length(float2(px1, ray.x * pz1));
        float far = exp(-dist / 62.0);

        float4 stone = asphalt.sample(ground, float2(x, z) / 12.0, gradient2d(float2(px1, 0) / 12.0, float2(0, pz1) / 12.0));
        float pool = asphalt.sample(ground, float2(x, z) / 24.0 + 0.37, gradient2d(float2(px1, 0) / 24.0, float2(0, pz1) / 24.0)).g;
        float onRoad = smoothstep(px1, -px1, side - (outrunHalf + 0.25));

        // 反射：越粗糙直向拉得越長，水窪幾乎是鏡子。
        float puddle = smoothstep(0.52 - 0.16 * wet, 0.64 - 0.10 * wet, pool);
        float rough = mix(mix(0.42, 0.13, puddle), 0.05, wet * 0.72);
        float2 m = float2(s.x + (stone.a - 0.5) * 0.050 * (1 - 0.7 * wet) * far, -s.y);
        float spread = rough * (0.10 + m.y * 1.1);
        float3 seen = 0;
        int taps = S.frame.z > 1.5 ? 8 : S.frame.z > 0.5 ? 5 : 3;
        float total = 0;
        for (int i = 0; i < taps; i++) {
            float o = (float(i) + 0.5) / float(taps) * 2 - 1, w = 1 - 0.7 * o * o;
            float2 at = float2(m.x + o * spread * 0.26, max(m.y + o * spread, 0.003));
            seen += mirror.sample(linearClamp, outrun_mirror_uv(at), level(0)).rgb * w;
            total += w;
        }
        seen /= total;
        float grazing = 0.16 + 0.84 * pow(1 - saturate(-normalize(ray).y), 7.0);

        // 柏油：近處看得到顆粒，遠處融進地平線的光。
        float3 tar = (S.color[0].rgb * 0.40 + 0.010) * (0.45 + 1.1 * stone.r);
        float3 field = S.color[0].rgb * 0.42 + S.color[5].rgb * 0.012;
        float gloss = mix(0.55, 1.0, puddle) * mix(0.75, 1.15, wet);
        // 暗下來的黃會變成橄欖綠，倒影往夕陽下緣的顏色靠。
        seen *= mix(float3(1), S.color[4].rgb / max(max(S.color[4].r, S.color[4].g), S.color[4].b), 0.65);
        float3 c = mix(field + seen * grazing * 0.24, tar + seen * grazing * gloss, onRoad);

        // 格線：每一排有自己的開關（張力由遠而近熄掉），大鼓的光沿著它衝出去。
        float near = (outrunCarZ - 2.3) / max(p.z - S.camera.z, 0.4);
        float rush = outrun_rush(near, side, A, amount);
        float row = floor(z / 3.0 + 0.5) * 3.0 - S.road.x;
        float lit = smoothstep(S.road.w * 1.15, S.road.w * 0.85, max(row, 0.0));
        float edgeOn = smoothstep(S.road.w * 1.15, S.road.w * 0.85, dist);
        float gx = outrun_line(outrun_near(side - 4.3, 2.0), 0.026, slope), gz = outrun_line(outrun_near(z, 3.0), 0.032, pz1);
        gx = mix(gx, 0.030, saturate(slope / 0.8));
        gz = mix(gz, 0.030, saturate(pz1 / 1.1));
        float halo = 0.10 * exp(-outrun_near(side - 4.3, 2.0) / 0.12) + 0.10 * exp(-outrun_near(z, 3.0) / 0.16);
        float grid = (max(gx * edgeOn, gz * lit) + halo * lit * far) * (1 - onRoad) * smoothstep(3.55, 4.0, side);
        float power = 0.50 + 0.25 * S.mood.z + 0.75 * S.mood.w;
        float3 neon = S.color[5].rgb;
        c += neon * grid * (power + 13.0 * rush) * mix(0.35, 1.0, far) * exp(-side / 60.0);
        c += neon * rush * ((1 - onRoad) * 0.34 + onRoad * (0.10 + 0.25 * puddle));

        // 路面標線：中央虛線、兩側實線；路肩是一條細細的霓虹。
        float dash = smoothstep(pz1, -pz1, abs(fract(z / 12.0) * 12.0 - 6.0) - 1.6);
        float paint = outrun_line(side, 0.055, slope) * dash + outrun_line(abs(side - 3.02), 0.045, slope);
        float wear = 0.55 + 0.6 * stone.r;
        c = mix(c, S.color[2].rgb * 0.30 + S.color[3].rgb * 0.10, saturate(paint * wear) * 0.55 * onRoad);
        c += S.color[9].rgb * paint * rush * 6.0;
        float kerb = outrun_line(abs(side - outrunHalf - 0.22), 0.030, slope), kerbHalo = exp(-abs(side - outrunHalf - 0.22) / 0.16) * 0.07;
        c += S.color[9].rgb * (kerb + kerbHalo * far) * edgeOn * (0.55 + 0.5 * S.mood.w + 9.0 * rush) * mix(0.4, 1.0, far);

        // hi-hat：路緣的反光片一顆顆閃，濕路面的石英跟著亮一下。
        for (int i = 0; i < 6; i++) {
            float4 h = A.snaps[i];
            if (h.y <= 0 || h.x > 0.30) { continue; }
            float fade = h.y * exp(-h.x / 0.075) * (0.4 + 0.6 * amount);
            float cell = floor(z / 4.0 + 0.5), pick = step(0.42, hash11(cell + floor(h.w * 97.0) * 3.0 + (x > 0 ? 40.0 : 0.0)));
            float2 e = float2(side - 3.32, outrun_near(z, 4.0)) / float2(max(0.07, px1 * 0.9), max(0.16, pz1 * 0.6));
            float dot_ = exp(-dot(e, e)) * min(1.0, 0.16 / max(pz1 * 0.35, 0.02));
            c += (S.color[3].rgb * 0.7 + S.color[9].rgb) * dot_ * pick * fade * 7.0;
            c += (S.color[3].rgb + seen) * stone.b * onRoad * fade * 3.0 * smoothstep(20.0, 4.0, dist) * step(0.45, hash21(floor(float2(x, z) * 2.0) + floor(h.w * 61.0)));
        }

        // 車：接觸陰影、尾燈照在濕路面上的紅光與往鏡頭拉長的倒影。
        float2 off = float2(p.x, p.z) - in.car.xy;
        float2 local = float2(off.x * in.heading.y - off.y * in.heading.x, dot(off, in.heading));
        float ground_ = exp(-max(in.car.z, 0.0) * 1.2);
        float shade = sdBox(local, float2(0.92, 2.05), 0.3);
        c *= 1 - 0.94 * ground_ * smoothstep(0.42, -0.22, shade);
        float back = -2.2 - local.y, wide = max(abs(local.x) - 0.72, 0.0);
        if (back > -0.4) {
            float b = max(back, 0.0);
            float pool_ = 0.55 / (0.55 + b * b * 1.5) * exp(-wide * wide / (0.10 + 0.55 * b)) * smoothstep(-0.4, 0.4, back);
            float streak = exp(-wide * wide / 0.05) * exp(-b / 2.2) * (0.5 + 1.0 * puddle) * (0.6 + 0.8 * stone.r) * smoothstep(-0.4, 0.5, back);
            c += S.color[7].rgb * S.body.y * ground_ * (0.20 * pool_ + 0.16 * streak);
        }
        c += (S.color[3].rgb * 0.5 + S.color[7].rgb * 0.5) * S.body.z * ground_ * 0.5 * exp(-dot(local - float2(0, -2.9), local - float2(0, -2.9)) / 0.5);

        // 落地與彈射各掀起一圈貼地的光。
        if (S.drop.y > 0) {
            float2 from = float2(p.x + 1.05, p.z - outrunCarZ + 2.2);
            float r = length(from), t0 = S.drop.x + 0.017, t1 = S.drop.x - 1.95;
            float ring = exp(-sq((r - 46.0 * t0) / (0.35 + 5.0 * t0))) * exp(-t0 / 0.22);
            if (t1 > 0) { ring += 0.5 * exp(-sq((r - 26.0 * t1) / (0.3 + 3.0 * t1))) * exp(-t1 / 0.10) * smoothstep(0.45, 0.25, t1); }
            c += mix(neon, S.color[9].rgb, 0.4) * ring * (0.3 + 0.9 * stone.r) * 1.6;
            // 繞圈時的大鼓：由圈底往四面八方推開的光環，掃過的格線一起亮。
            float foot = length(float2(p.x, p.z - outrunGate.z)), wave = 0;
            for (int i = 0; i < 6 && S.drop.z > 0; i++) {
                float4 k = A.kicks[i];
                if (k.y <= 0 || k.x > 0.9) { continue; }
                float d = (foot - (k.x + 0.02) * 48.0) / (0.5 + 4.0 * k.x);
                wave += exp(d < 0 ? d * 0.8 : -d * d) * k.y * k.y * exp(-k.x / 0.35);
            }
            c += neon * wave * S.drop.z * (0.4 + 0.6 * amount) * (0.22 + 7.0 * grid);
        }
        float3 haze = S.color[2].rgb * 0.42 * (1 - 0.7 * S.mood.x) * mix(1.0, 0.42, smoothstep(0.25, 1.35, abs(s.x)));
        c = mix(haze, c, saturate(exp(-dist / 240.0) + 0.10));
        return float4(c * 0.95, 0.95) * mask;
    }
    """
}
