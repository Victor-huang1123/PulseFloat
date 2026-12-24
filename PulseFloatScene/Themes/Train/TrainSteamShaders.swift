/// 蒸汽：朝向鏡頭的圓團，厚度由 3D 噪聲侵蝕，上方接天光、下方接窗光與爐火。
enum TrainSteamShaders {
    static let text = """
    // 64³ 循環噪聲：R 中等、G 細碎。
    inline float train_noise3(float3 p, float period) {
        float3 i = floor(p), f = fract(p);
        f = f * f * (3 - 2 * f);
        float sum = 0;
        for (int k = 0; k < 8; k++) {
            float3 o = float3(k & 1, (k >> 1) & 1, k >> 2), c = i + o;
            c -= period * floor(c / period);
            float3 w = mix(1 - f, f, o);
            sum += hash31f(c + 0.5) * w.x * w.y * w.z;
        }
        return sum;
    }
    kernel void train_noise_kernel(texture3d<float, access::write> out [[texture(0)]], uint3 id [[thread_position_in_grid]]) {
        float3 p = (float3(id) + 0.5) / 64.0;
        float a = train_noise3(p * 4, 4) * 0.5 + train_noise3(p * 8 + 0.3, 8) * 0.27 + train_noise3(p * 16 + 0.7, 16) * 0.15 + train_noise3(p * 32, 32) * 0.08;
        float b = train_noise3(p * 12, 12) * 0.6 + train_noise3(p * 24, 24) * 0.4;
        out.write(float4(saturate((a - 0.5) * 1.5 + 0.5), b, 0, 1), id);
    }

    struct TrainPuff { float4 place; float4 look; };   // place：中心、半徑。look：濃度、亂數、經過秒數、爐火的暖光
    struct TrainPuffOut { float4 position [[position]]; float2 uv; float4 look [[flat]]; float4 light [[flat]]; };
    vertex TrainPuffOut train_puff_vertex(uint vid [[vertex_id]], uint id [[instance_id]], constant TrainScene &S [[buffer(0)]], const device TrainPuff *P [[buffer(3)]]) {
        TrainPuff p = P[id];
        float2 c = float2(vid & 1, vid >> 1) * 2 - 1;
        float spin = p.look.y * TAU, cs = cos(spin), sn = sin(spin);
        float3 at = p.place.xyz + (S.right.xyz * c.x + S.up.xyz * c.y) * p.place.w * 1.25;
        TrainPuffOut out;
        out.position = train_project(at, S);
        out.uv = c * 1.25;
        out.look = p.look;
        out.look.x *= smoothstep(4.0, 14.0, out.position.w);
        // 下方的暖光：窗光與爐火離得越近越強。
        float drop_ = max(0.0, p.place.y - 2.0), pool = train_pool(p.place.x, S);
        float front = exp(-sq((p.place.x - S.lamp.x - 1.5) / 3.0) - sq((p.place.y - S.lamp.y) / 2.0)) * S.light.y;
        out.light = float4(pool * exp(-drop_ * 0.30) + max(p.look.w, 0.0) * S.light.z * 1.4, front, cs, sn);
        return out;
    }
    fragment float4 train_puff_fragment(TrainPuffOut in [[stage_in]], constant TrainScene &S [[buffer(0)]], texture3d<float> noise [[texture(2)]]) {
        constexpr sampler tile(filter::linear, address::repeat);
        float2 uv = in.uv, turned = float2(uv.x * in.light.z - uv.y * in.light.w, uv.x * in.light.w + uv.y * in.light.z);
        float r2 = dot(uv, uv), seed = in.look.y, age = in.look.z;
        float z = sqrt(max(0.0, 1 - min(1.0, r2)));
        float3 p = float3(turned * 0.21, z * 0.13 + age * 0.05) + float3(seed * 7.13, seed * 3.7, seed * 5.9);
        float n = noise.sample(tile, p).r;
        float fine = S.size.z > 0 ? noise.sample(tile, p * 2.3 + 0.4).g - 0.5 : 0;
        float body = 1 - sqrt(r2) + (n - 0.5) * (1.05 + 0.5 * age) + fine * 0.22;
        float d = smoothstep(0.10, 0.62, body);
        float a = d * in.look.x;
        if (a < 0.004) discard_fragment();
        // 自己的影子：往光源方向再取一次密度。
        float2 toLight = float2(-0.36, 0.55);
        float2 lt = float2(toLight.x * in.light.z - toLight.y * in.light.w, toLight.x * in.light.w + toLight.y * in.light.z);
        float n2 = noise.sample(tile, p + float3(lt * 0.21, 0.03)).r;
        float blocked = 1 - length(uv + toLight) + (n2 - 0.5) * 1.05;
        float lit = exp(-1.9 * saturate(blocked)) * 1.10 + 0.25 * (n - n2);
        float3 N = normalize(float3(uv + (n - 0.5) * 0.7, z + 0.25));
        float night = (0.30 + 0.70 * S.sky.y) * (1 + 1.1 * S.sky.x);
        float3 cool = (S.tint[2].rgb * 1.5 + 0.34) * saturate(lit) * 1.15 + S.tint[1].rgb * 1.8 + S.tint[3].rgb * 0.06;
        float under = saturate(0.55 - 0.75 * N.y);
        float3 c = cool * night + trainWarm * in.light.x * under * 0.95 + float3(1.0, 0.80, 0.55) * in.light.y * 0.7 * saturate(0.6 - uv.x * 0.6);
        c += (S.tint[2].rgb * 0.8 + 0.10) * smoothstep(0.55, 0.12, body) * saturate(N.y * 0.6 + 0.5) * night;
        c += (S.tint[6].rgb * 0.22 + 0.95) * max(-in.look.w, 0.0) * (0.45 + 0.55 * d);
        return float4(c * a, a);
    }

    // 橋墩腳邊的薄霧：貼著水面的一長條。
    struct TrainMistOut { float4 position [[position]]; float3 at; };
    vertex TrainMistOut train_mist_vertex(uint vid [[vertex_id]], uint id [[instance_id]], constant TrainScene &S [[buffer(0)]]) {
        float2 c = float2(vid & 1, vid >> 1);
        float z = id == 0 ? -4.0 : 3.0;
        float3 p = float3(-95 + 160 * c.x, S.water.x - 0.5 + 2.9 * c.y, z);
        TrainMistOut out;
        out.position = train_project(p, S);
        out.at = float3(p.x + S.water.y, c.y, float(id));
        return out;
    }
    fragment float4 train_mist_fragment(TrainMistOut in [[stage_in]], constant TrainScene &S [[buffer(0)]], texture3d<float> noise [[texture(2)]]) {
        constexpr sampler tile(filter::linear, address::repeat);
        float n = noise.sample(tile, float3(in.at.x / 26.0, in.at.y * 0.22 + in.at.z * 0.4, S.water.z)).r;
        float n2 = noise.sample(tile, float3(in.at.x / 10.4, in.at.y * 0.4 + 0.2, S.water.w)).r;
        float d = smoothstep(0.30, 0.85, n * 0.7 + n2 * 0.3 + 0.16) * smoothstep(0.0, 0.22, in.at.y) * smoothstep(1.0, 0.25, in.at.y);
        float a = d * (in.at.z == 0 ? 0.55 : 0.42), x = in.at.x - S.water.y;
        float3 c = S.tint[2].rgb * 1.7 * S.sky.y * (1 + 0.8 * S.sky.x) + trainWarm * train_pool(x, S) * 0.22;
        return float4(c * a, a);
    }
    """
}
