/// 脈動晶片的鏡頭：板子的景深、散景與星芒、光暈來源與最後的合成。接在 `BoardSolidShaders` 後面。
enum BoardLensShaders {
    static let source = """
    // MARK: 景深
    // 對焦在晶片上；遠處、最近處與兩側漸漸離焦。
    inline float defocus(float2 p) {
        return saturate(smoothstep(52.0, 165.0, p.y) + 0.75 * smoothstep(-74.0, -112.0, p.y) + 0.34 * smoothstep(105.0, 215.0, abs(p.x)));
    }
    fragment float4 board_lens(FullscreenOut in [[stage_in]], constant Board &b [[buffer(1)]], constant float4 &lens [[buffer(4)]], texture2d<float> scene [[texture(0)]]) {
        float2 ndc = float2(in.uv.x * 2 - 1, 1 - in.uv.y * 2);
        float radius = defocus(groundAt(ndc, b).xy) * b.view.z;
        int taps = int(lens.x);
        if (radius < 0.7 || taps < 2) return scene.sample(linearClamp, in.uv);
        float2 px = radius / float2(scene.get_width(), scene.get_height());
        float4 sum = 0;
        float total = 0;
        for (int i = 0; i < taps; i++) {
            float r = sqrt((float(i) + 0.5) / float(taps)), t = float(i) * 2.399963, weight = 0.65 + 0.7 * r * r;
            sum += scene.sample(linearClamp, in.uv + px * r * float2(cos(t), sin(t))) * weight;
            total += weight;
        }
        return sum / total;
    }

    // MARK: 光點：散景、星芒、光條與火花
    struct Flare { float4 at; float4 shape; float4 color; };  // at.w 種類（0 散景、1 星芒、2 光條與火花、3 光柱）；shape：半寬、半高（單位）、角度；color.w 遮蓋力
    struct FlareOut { float4 position [[position]]; float2 local; float2 size [[flat]]; float4 color [[flat]]; float kind [[flat]]; };
    vertex FlareOut board_flare_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Flare *flares [[buffer(0)]], constant Board &b [[buffer(1)]],
                                       constant GPUAudio &a [[buffer(2)]]) {
        Flare f = flares[iid];
        float2 q = (float2(vid & 1, vid >> 1) * 2 - 1) * f.shape.xy;
        float4 p = project(f.at.xyz, b);
        FlareOut out;
        out.position = p + float4(rotate(q, float2(cos(f.shape.z), sin(f.shape.z))) * b.view.x * 2 / a.view.xy * p.w, 0, 0);
        out.local = q; out.size = f.shape.xy; out.color = f.color; out.kind = f.at.w;
        return out;
    }
    fragment float4 board_flare(FlareOut in [[stage_in]]) {
        float2 q = in.local / in.size;
        float light = 0;
        if (in.kind < 0.5) {
            // 失焦的燈：邊緣稍亮的圓盤。
            float r = length(q);
            light = smoothstep(1.0, 0.82, r) * (0.62 + 0.38 * r * r);
        } else if (in.kind < 1.5) {
            float2 s = abs(q);
            float cross_ = exp(-s.y * 26) * pow(saturate(1 - s.x), 3.0) + exp(-s.x * 26) * pow(saturate(1 - s.y), 3.0);
            light = cross_ + 1.6 * exp(-dot(q, q) * 90);
        } else if (in.kind < 2.5) {
            light = exp(-q.y * q.y * 5) * pow(saturate(1 - q.x * q.x), 2.0);
        } else {
            // 光柱：底部最亮、往上散開變淡，中間一道細芯。
            float t = q.x * 0.5 + 0.5, w = 0.30 + 0.70 * t;
            light = (exp(-q.y * q.y / (0.14 * w * w)) * 0.5 + exp(-q.y * q.y / 0.012) * 0.6) * smoothstep(0.0, 0.10, t) * pow(1 - t, 1.6) * (1 - q.y * q.y);
        }
        return float4(in.color.rgb * light, in.color.w * saturate(light));
    }

    // MARK: 光暈來源與合成
    // 底片的曲線：暗部收深；亮部一半逐色壓縮、一半保住色相，銅光才留得住琥珀色；最亮的地方燒成白色。
    inline float3 film(float3 x) {
        x = max(x, 0.0); x *= x / (x + 0.016);
        float m = max(x.r, max(x.g, x.b)), k = (1 - exp(-1.7 * m)) / max(m, 1e-4), white = smoothstep(1.6, 7.0, m);
        return toSRGB(mix(1 - exp(-1.7 * (x + m * 0.35 * white)), x * k, 0.55 * (1 - white)));
    }
    fragment float4 board_bright(FullscreenOut in [[stage_in]], texture2d<float> scene [[texture(0)]]) {
        float2 t = 0.5 / float2(scene.get_width(), scene.get_height());
        float3 sum = 0;
        for (int i = 0; i < 4; i++) {
            float3 c = scene.sample(linearClamp, in.uv + t * float2(i & 1 ? 1 : -1, i & 2 ? 1 : -1)).rgb;
            float m = max(c.r, max(c.g, c.b));
            sum += c * smoothstep(0.45, 2.0, m) / (1 + 0.12 * m);
        }
        return float4(sum * 0.25, 1);
    }
    fragment float4 board_finish(FullscreenOut in [[stage_in]], constant float4 &lens [[buffer(4)]], texture2d<float> scene [[texture(0)]], texture2d<float> bloom [[texture(1)]]) {
        float4 s = scene.sample(linearClamp, in.uv);
        float3 light = bloom.sample(linearClamp, in.uv).rgb * lens.y;
        float3 c = film(s.rgb + light), haze = film(light);
        float alpha = s.a + (1 - s.a) * max(haze.r, max(haze.g, haze.b)) * 0.9;
        float2 ndc = in.uv * 2 - 1;
        float mask = 1 - smoothstep(0.62, 1.0, reach(ndc));
        return dither(float4(c, alpha) * mask, in.position.xy);
    }
    """
}
