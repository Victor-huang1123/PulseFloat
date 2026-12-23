/// 光：光束的體積、燈頭、地板光斑與火焰，全部加法畫進 HDR 的光貼圖。
enum ConcertLightShaders {
    static let source = """
    struct ConcertBeam { float4 from, direction, color, extra; };
    struct BeamOut {
        float4 position [[position]];
        float2 across [[center_no_perspective]];   // 離軸的距離與那裡的半徑（pt），兩者在畫面上都是線性的
        float3 along [[center_no_perspective]];    // 沿著軸 0…1、起點與終點的鏡頭距離
        float3 from [[flat]], ray [[flat]], color [[flat]];
        float3 shape [[flat]];                     // 起點半徑（公尺）、擴散、是否為雷射
    };
    vertex BeamOut concert_beam_vertex(uint id [[vertex_id]], uint i [[instance_id]], constant ConcertView &v [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]],
                                       device const ConcertBeam *beams [[buffer(2)]]) {
        ConcertBeam b = beams[i];
        BeamOut out;
        out.position = float4(2, 2, 0, 1);
        if (max(b.color.r, max(b.color.g, b.color.b)) < 0.004) return out;
        float3 tip = b.from.xyz + b.direction.xyz * b.direction.w;
        float3 a = stage_project(v, b.from.xyz), e = stage_project(v, tip);
        float2 axis = e.xy - a.xy;
        float span = max(length(axis), 0.5);
        axis = length(axis) < 0.01 ? float2(0, 1) : axis / length(axis);
        float thin = 0.62 / v.frame.w;
        float ra = max(b.from.w * v.cam.z / a.z, thin), re = max((b.from.w + b.color.w * b.direction.w) * v.cam.z / e.z, thin);
        float side = id & 1 ? 1 : -1, end = id >> 1;
        float reach = 1 + 1.2 * thin / mix(ra, re, end);
        float2 at = a.xy + axis * span * end + float2(-axis.y, axis.x) * side * mix(ra, re, end) * reach;
        out.position = stage_clip(v, audio, at);
        out.across = float2(side * mix(ra, re, end) * reach, mix(ra, re, end));
        out.along = float3(end, a.z, e.z);
        out.from = b.from.xyz;
        out.ray = b.direction.xyz * b.direction.w;
        // 往鏡頭照的光束看起來更亮：視線穿過的路徑較長，煙霧也偏向前方散射。
        float3 view = normalize(float3(0, EYE, v.cam.w) - b.from.xyz);
        float facing = dot(view, b.direction.xyz);
        out.color = b.color.rgb * (0.7 + 0.9 * pow(saturate(facing), 3.0)) / max(sqrt(max(0.0, 1 - facing * facing)), 0.4);
        out.shape = float3(b.from.w, b.color.w, b.extra.z);
        return out;
    }
    fragment float4 concert_beam_fragment(BeamOut in [[stage_in]], constant ConcertView &v [[buffer(0)]], texture2d<float> noise [[texture(0)]]) {
        float u = abs(in.across.x) / in.across.y;
        // 畫面上的位置換回光束上真正的距離。
        float t = in.along.x * in.along.y / mix(in.along.z, in.along.y, in.along.x);
        float3 p = in.from + in.ray * t;
        float far = length(in.ray) * t;
        float soft = max(fwidth(u), 0.02);
        float chord = pow(saturate(1 - u * u), 0.75) * (1 - smoothstep(1 - soft, 1 + soft, u) * 0.5);
        float radius = in.shape.x + in.shape.y * far;
        float2 at = float2(p.x, p.y + p.z * 0.35);
        float haze = noise.sample(linearRepeat, at * 0.052).r;
        if (v.mood.w > 0) haze = mix(haze, noise.sample(linearRepeat, at * 0.052 + v.air.xy).r, v.mood.w);
        if (v.mood.x > 0.5) haze = haze * 0.62 + 0.38 * mix(noise.sample(linearRepeat, at * 0.13).g, noise.sample(linearRepeat, at * 0.13 + v.air.zw).g, v.mood.w);
        float3 c;
        if (in.shape.z > 0.5) {
            // 雷射：不擴散的細線，煙霧濃的地方特別亮。
            c = in.color * chord * (0.25 + 2.2 * haze * haze) * exp(-far / 22) * (1 - smoothstep(0.55, 1.0, in.along.x));
        } else {
            float power = in.shape.x / radius * exp(-far / 15) + 1.6 * exp(-far / 0.45);
            c = in.color * chord * power * (0.34 + 1.3 * smoothstep(0.12, 0.95, haze));
            c *= 1 - smoothstep(0.72, 1.0, in.along.x) * step(17.0, length(in.ray));
        }
        return float4(c, 0);
    }

    struct LampOut {
        float4 position [[position]];
        float2 at;
        float3 color [[flat]];
        float2 kind [[flat]];   // 1 是地板光斑；鏡頭正對觀眾的程度
    };
    // 前一半是燈頭的鏡片與眩光，後一半是地板上的光斑。
    vertex LampOut concert_lamp_vertex(uint id [[vertex_id]], uint i [[instance_id]], constant ConcertView &v [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]],
                                       device const ConcertBeam *beams [[buffer(2)]], constant int &count [[buffer(3)]]) {
        bool pool = int(i) >= count;
        ConcertBeam b = beams[pool ? int(i) - count : int(i)];
        float2 corner = float2(id & 1 ? 1 : -1, id & 2 ? 1 : -1);
        LampOut out;
        out.position = float4(2, 2, 0, 1);
        out.at = corner;
        out.color = b.color.rgb;
        out.kind = float2(pool, 0);
        if (max(b.color.r, max(b.color.g, b.color.b)) * (pool ? b.extra.x : b.extra.y) < 0.004) return out;
        if (pool) {
            float3 hit = b.from.xyz + b.direction.xyz * b.direction.w;
            float3 s = stage_project(v, hit);
            float r = (b.from.w + b.color.w * b.direction.w) * v.cam.z / s.z * 2.6;
            out.position = stage_clip(v, audio, s.xy + corner * float2(r / max(0.35, -b.direction.y), r * 0.26));
            return out;
        }
        float3 view = normalize(float3(0, EYE, v.cam.w) - b.from.xyz);
        float facing = pow(saturate(dot(view, b.direction.xyz)), 5.0);
        float3 s = stage_project(v, b.from.xyz);
        float r = max(b.extra.z > 0.5 ? 5.0 : 6.5 + 13 * facing, 2.2 / v.frame.w);
        out.kind.y = facing;
        out.position = stage_clip(v, audio, s.xy + corner * float2(r * (1 + 1.1 * facing), r));
        out.at = corner * float2(1 + 1.1 * facing, 1) * r;
        return out;
    }
    fragment float4 concert_lamp_fragment(LampOut in [[stage_in]], constant ConcertView &v [[buffer(0)]]) {
        if (in.kind.x > 0.5) {
            float d = length(in.at);
            return float4(in.color * 0.9 * pow(saturate(1 - d * d), 1.6), 0);
        }
        float d = length(in.at), f = in.kind.y;
        float core = 1 - smoothstep(0.75, 1.25 + 0.4 / v.frame.w, d / (1 + 0.5 * f));
        float halo = exp(-d * d / (3.2 + 26 * f)) * (0.35 + 0.8 * f);
        // 橫向的鏡頭眩光，只在燈頭轉向觀眾時出現。
        float streak = exp(-abs(in.at.y) * 2.4) * exp(-abs(in.at.x) / (2 + 7 * f)) * f * 1.4;
        float rim = 1 - smoothstep(0.7, 1.0, d / ((6.5 + 13 * f)));
        return float4((in.color + 0.16 * luma(in.color)) * (core * (2.2 + 2.0 * saturate(1 - d * d)) + (halo + streak) * rim), 0);
    }
    """
}
