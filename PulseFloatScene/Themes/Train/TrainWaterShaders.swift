/// 天空與水面同一次畫完：地平線以下的視線落在水面，取鏡射場景的貼圖與天空的倒影。
enum TrainWaterShaders {
    static let text = """
    fragment float4 train_world_fragment(FullscreenOut in [[stage_in]], constant TrainScene &S [[buffer(0)]], constant GPUAudio &A [[buffer(1)]],
                                         texture2d<float> heaven [[texture(0)]], texture2d<float> mirror [[texture(1)]], texture3d<float> noise [[texture(2)]]) {
        constexpr sampler tile(filter::linear, address::repeat);
        float2 px = in.uv * S.size.xy;
        float3 dir = train_ray(px, S);
        float3 baseRight = float3(cos(trainYaw), 0, -sin(trainYaw)), baseBack = float3(sin(trainYaw), 0, cos(trainYaw));
        float depth = max(0.05, -dot(dir, baseBack));
        float2 q = float2(dot(dir, baseRight), dir.y) / depth;
        float pt = S.eye.w / S.back.w;
        float slide = S.water.y / trainLap;
        float far_ = 0.010 + 0.030 * train_ridge(q.x, 0.16, 3.0, slide) , near_ = 0.002 + 0.026 * train_ridge(q.x, 0.30, 9.0, slide * 2);
        float aa = 1.0 / S.eye.w;
        float3 haze = S.tint[2].rgb * 1.75 * S.sky.y;
        if (q.y > 0) {
            float3 c = train_sky(q, pt, true, S, heaven);
            float4 planet = train_planet(q, pt, S);
            c = c * (1 - planet.a) + planet.rgb;
            c = mix(c, mix(S.tint[1].rgb * S.sky.y, haze, 0.55 - 6 * q.y), 0.80 * smoothstep(far_ + aa, far_ - aa, q.y));
            c = mix(c, mix(S.tint[0].rgb * 1.2 * S.sky.y, haze, 0.62 - 14 * q.y), 0.92 * smoothstep(near_ + aa, near_ - aa, q.y));
            c += haze * 0.55 * exp(-q.y / 0.012);
            return float4(c, 1);
        }
        // 水面
        float3 hit = S.eye.xyz + dir * ((S.water.x - S.eye.y) / min(dir.y, -1e-4));
        float dist = length(hit - S.eye.xyz), x = hit.x + S.water.y;
        // 噪聲貼圖的週期 26 m、10.4 m 都整除里程的一圈。
        float n1 = noise.sample(tile, float3(x / 26.0, hit.z / 9.0, S.water.z)).r - 0.5;
        float n2 = noise.sample(tile, float3(x / 10.4, hit.z / 3.1 + 0.37, S.water.w)).r - 0.5;
        float ripple = (n1 * 0.8 + n2 * 0.6), calm = S.beam.w;
        float amp = mix(1.0, 0.45, calm) / (1 + dist * 0.012);
        // 大鼓：一圈波由機車下方的橋墩往外推。
        float crest = 0;
        for (int i = 0; i < 6; i++) {
            float4 k = A.kicks[i];
            if (k.y <= 0) continue;
            float d = length((hit.xz - float2(8, 2.2)) * float2(1, 1.7)), front = 2.0 + 27.0 * k.x;
            crest += k.y * k.y * exp(-sq((d - front) / (1.0 + 2.2 * k.x))) * exp(-k.x * 1.9) * cos((d - front) * 1.8);
        }
        if (S.drop.y > 0) {
            float d = length((hit.xz - float2(8, 2.2)) * float2(1, 1.7)), front = 3 + 62 * S.drop.x;
            crest += 2.6 * exp(-sq((d - front) / 2.6)) * exp(-S.drop.x * 1.6);
        }
        crest *= min(1.4, S.light.w);
        float slope = ripple * amp + crest * 0.16;
        float2 off = float2(slope * 10, slope * 26 + abs(ripple) * 8) * S.back.w * (0.35 + 0.65 * saturate(-q.y * 14));
        float2 uv = (px + off) * S.size.zw * 0 + (px + off) / S.size.xy;
        float2 rq = float2(q.x + slope * 0.02, -q.y + abs(slope) * 0.05);
        float3 sky = train_sky(rq, pt, false, S, heaven);
        float4 planet = train_planet(rq, pt, S);
        sky = sky * (1 - planet.a) + planet.rgb;
        sky = mix(sky, S.tint[0].rgb * 1.3 * S.sky.y, 0.75 * smoothstep(near_ + 0.004, near_ - 0.004, rq.y));
        float grazing = pow(1 - saturate(-dir.y / length(dir)), 5.0);
        float3 deep = S.tint[0].rgb * 0.55 * S.sky.y;
        float3 c = mix(deep, sky, 0.30 + 0.62 * grazing);
        float4 m = mirror.sample(linearClamp, uv);
        if (S.size.z > 0) {
            float spread = (1.5 + 5 * saturate(-q.y * 9)) / 155.0;
            m = m * 0.4 + 0.3 * (mirror.sample(linearClamp, uv + float2(0, spread)) + mirror.sample(linearClamp, uv - float2(0, spread)));
        }
        c = c * (1 - m.a * 0.90) + m.rgb * 0.74;
        // 波峰接住天光與窗光
        float glint = smoothstep(0.22, 0.42, n2 * 1.3 + n1 * 0.5) * exp(-dist / 90);
        c += S.tint[2].rgb * 0.55 * glint * S.sky.y;
        c += (S.tint[6].rgb * 0.55 + trainWarm * 0.30 * S.light.x) * max(crest, 0.0) * 0.75;
        c = mix(c, haze * 1.05, exp(q.y / 0.010) * 0.8);
        return float4(c, 1);
    }

    struct TrainStreakOut { float4 position [[position]]; float2 uv; float4 light; float3 world; };
    // 每扇車窗在水裡的光柱：由橋墩腳往觀看者伸展，長度就是頻譜。
    vertex TrainStreakOut train_streak_vertex(uint vid [[vertex_id]], uint id [[instance_id]], constant TrainScene &S [[buffer(0)]]) {
        int car = id / 10;
        float x = trainCarFront - 8.5 * (4 - car) - 4.075 + (float(id % 10) - 4.5) * 0.745;
        float2 c = float2(vid & 1, vid >> 1);
        float level = train_level(id, S), here = S.presence[car >> 2][car & 3];
        float4 top = train_project(float3(x, S.water.x, 2.3), S);
        float unit = S.eye.w / top.w, k = S.size.y / 155.0;
        float half_ = max(0.75 * S.back.w, unit * 0.40);
        float length_ = k * (3.0 + 40.0 * pow(level, 1.15));
        float2 px = float2((c.x * 2 - 1) * half_ * (1 + 0.8 * c.y), (c.y * length_ - 1.0 * k));
        TrainStreakOut out;
        out.position = float4(top.xy / top.w + float2(2, -2) * px / S.size.xy, 0, 1);
        out.uv = float2(c.x * 2 - 1, c.y);
        out.light = float4(level, here, length_ / S.back.w, 0);
        out.world = float3(x + S.water.y, px.y / S.back.w, float(id));
        return out;
    }
    fragment float4 train_streak_fragment(TrainStreakOut in [[stage_in]], constant TrainScene &S [[buffer(0)]], texture3d<float> noise [[texture(2)]]) {
        constexpr sampler tile(filter::linear, address::repeat);
        float y = in.world.y, v = in.uv.y;
        float n = noise.sample(tile, float3(in.world.x / 10.4, y / 7.0, S.water.w)).r;
        float wobble = (noise.sample(tile, float3(in.world.x / 26.0, y / 14.0 + 0.3, S.water.z)).r - 0.5) * 2.2 * v;
        float across = exp(-sq((in.uv.x + wobble) * (1.55 - 0.35 * v)));
        // 水波把光柱切成一段段亮片，越靠近觀看者越碎。
        float dash = mix(1.0, smoothstep(0.34, 0.58, n), 0.35 + 0.55 * v);
        float tip = smoothstep(1.0, 0.80, v) * (0.55 + 0.45 * exp(-v * 2.2) + 0.55 * exp(-sq((v - 0.86) / 0.07)));
        float lit = in.light.x * in.light.y;
        float3 c = mix(float3(1.0, 0.36, 0.07), float3(1.0, 0.62, 0.24), in.light.x) * across * dash * tip * lit * 1.75;
        return float4(c, 0);
    }
    """
}
