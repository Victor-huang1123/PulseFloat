/// 手指帶來的光：疊在畫好的唱機上（加法），只在有人碰的時候多這一層。
extension VinylShaders {
    static let touch = """
    struct VTouch {
        float4 contact;   // 手指在唱片上的 xz、亮度、唱片多出來的轉速（rad/s）
        float4 lights;    // 左右燈管、按下那一圈的半徑、經過秒數（負的是沒有）
    };
    fragment float4 vinyl_touch(FullscreenOut in [[stage_in]], constant VUniforms &u [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]],
                                constant VTouch &t [[buffer(2)]]) {
        float2 at = in.position.xy / u.view.z;
        VRay ray = v_ray(at, u.view);
        float3 sum = 0, hue = toSRGB(u.glow.rgb);
        for (int k = 0; k < 2; k++) {
            float power = k == 0 ? t.lights.x : t.lights.y;
            if (power <= 0) continue;
            float2 q = v_axis(ray, v_tube(k).xz);
            float d = max(0.0, length(q - float2(0, clamp(q.y, 20.0, 45.0))) - 10.0);
            if (d > 70) continue;
            float s = saturate(1 - pow(abs(q.x) / 12.0, 2.0)), body = d <= 0 ? sqrt(s) : 0.0;
            float churn = 0.75 + 0.5 * vnoise(float2(q.x * 0.25 + float(k) * 7.0, q.y * 0.16));
            sum += hue * power * (0.38 * body * churn + 0.34 * exp(-d / 5.0) + 0.15 * exp(-d / 17.0));
            sum += float3(1.0, 0.62, 0.30) * power * 0.45 * exp(-pow(q.x / 1.6, 2.0)) * smoothstep(17.0, 21.0, q.y) * smoothstep(43.0, 38.0, q.y);
        }
        float3 p = ray.o + ray.d * ((ray.o.y - V_DISC.y) / -ray.d.y);
        float2 q = p.xz - V_DISC.xz;
        float r = length(q);
        if (r < V_DISC_R && (t.contact.z > 0 || t.lights.w >= 0)) {
            float lines = 0.35 + 0.95 * vnoise(float2(r * 1.7, 4.0)) * smoothstep(V_LABEL_R - 1.0, V_LABEL_R + 1.0, r);
            float3 tone = toSRGB(v_tone(u, saturate((V_GROOVE_OUT - r) / (V_GROOVE_OUT - V_GROOVE_IN))));
            // 指尖壓著的那幾道音溝亮起來，光順著溝往轉走的方向拖長。
            float home = length(t.contact.xy), turn = atan2(q.y, q.x) - atan2(t.contact.y, t.contact.x);
            turn -= TAU * floor((turn + PI) / TAU);
            float spin = clamp(t.contact.w * 0.09, -1.4, 1.4), reach = 0.16 + 7.0 / max(home, 9.0);
            float arc = turn * spin > 0 ? reach + abs(spin) : reach;
            float band = exp(-pow((r - home) / 7.5, 2.0)) * exp(-pow(turn / arc, 2.0));
            sum += (tone * 0.62 + 0.10) * lines * band * t.contact.z;
            if (t.lights.w >= 0) {
                float age = t.lights.w, wide = 2.5 + 9 * age, fade = pow(saturate(1 - age / 0.8), 2.0);
                float out_ = (r - t.lights.z - 118 * age) / wide, in_ = (r - t.lights.z + 118 * age) / wide;
                sum += (tone * 0.75 + 0.12) * lines * (exp(-out_ * out_) + exp(-in_ * in_)) * fade;
            }
        }
        sum = 1.0 - exp(-sum * 1.25);
        sum *= edge_mask(at, u.view.xy, 12);
        return float4(sum, max(sum.r, max(sum.g, sum.b)));
    }
    """
}
