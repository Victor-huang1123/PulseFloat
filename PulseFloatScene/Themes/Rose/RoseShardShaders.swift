/// 飛在空中的玻璃碎片，以及光裡的塵埃與閃光。
enum RoseShardShaders {
    static let text = """
    struct RosePiece {
        float4 place;    // 中心 xy、半徑、編號
        float4 path;     // 停在空中的位置 xy（投影後）、深度、亂數
    };
    struct ShardOut {
        float4 position [[position]];
        float2 rest;                    // 在窗上原來的位置
        float3 normal [[flat]];
        float2 slant [[flat]];          // 視線穿過一單位厚度時的橫移
        float4 info [[flat]];           // 編號、飛行量、亂數、縮放
    };

    static float3x3 turn_about(float3 k, float a) {
        float c = cos(a), s = sin(a), t = 1 - c;
        return float3x3(float3(c + k.x * k.x * t, k.y * k.x * t + k.z * s, k.z * k.x * t - k.y * s),
                        float3(k.x * k.y * t - k.z * s, c + k.y * k.y * t, k.z * k.y * t + k.x * s),
                        float3(k.x * k.z * t + k.y * s, k.y * k.z * t - k.x * s, c + k.z * k.z * t));
    }

    vertex ShardOut rose_shard_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant RoseFrame &f [[buffer(0)]],
                                      device const float4 *lights [[buffer(1)]], device const RosePiece *pieces [[buffer(3)]]) {
        RosePiece piece = pieces[iid];
        float4 l = lights[int(piece.place.w)];
        ShardOut out;
        out.position = float4(-2, -2, 0, 1);
        out.rest = 0; out.normal = float3(0, 0, 1); out.slant = 0; out.info = 0;
        if (l.z <= 0) return out;
        float2 corner = float2(vid & 1, vid >> 1) * 2 - 1;
        float3 h = hash31(piece.path.w * 311 + 5);
        float3x3 pose = turn_about(normalize(float3(h.xy - 0.5, (h.z - 0.5) * 0.7)), l.w);
        float2 local = corner * (piece.place.z + 0.012);
        float power = mix(0.80, 1.10, saturate((f.more.x - 0.5) / 1.1));
        float z = piece.path.z * l.z * power;
        const float eye = 1.7;
        float zoom = 1 / (1 - z / eye);
        float2 goal = mix(piece.place.xy, piece.path.xy, l.z * power);
        float3 p = float3(goal / zoom, z) + pose * float3(local, 0);
        float w = 1 - p.z / eye;
        float2 screen = p.xy * f.view.z / f.view.xy * 2;
        out.position = float4(screen.x, -screen.y, 0.5 * w, w);
        out.rest = piece.place.xy + local;
        out.normal = pose * float3(0, 0, 1);
        float3 toEye = normalize(float3(-p.xy, eye - p.z)) * pose;
        out.slant = toEye.xy / max(0.22, abs(toEye.z)) * (toEye.z < 0 ? -1.0 : 1.0);
        out.info = float4(piece.place.w, l.z, piece.path.w, zoom);
        return out;
    }

    // 這一點在不在自己這片玻璃裡：x 覆蓋率、y 離邊緣的距離。
    inline float2 shard_cover(float2 rest, float id, float soft, constant RoseFrame &f, texture2d<float> shape) {
        float2 uv = uv_at(rest, f);
        if (abs(shape.sample(nearZero, uv).x - 1 - id) > 0.5) return 0;
        float4 s = shape.sample(linearClamp, uv);
        return float2(saturate(0.5 + (s.y - LEAD * 0.75) / soft) * (1 - s.z), s.y);
    }

    fragment float4 rose_shard(ShardOut in [[stage_in]], constant RoseFrame &f [[buffer(0)]], device const float4 *lights [[buffer(1)]],
                               device const float4 *tones [[buffer(2)]], texture2d<float> shape [[texture(0)]], texture2d<float> surface [[texture(1)]]) {
        float id = in.info.x, flying = in.info.y;
        float soft = max(length(fwidth(in.rest)) * 0.8, 1e-4);
        float2 thick = in.slant * 0.0075 * saturate(flying * 4);
        float2 front = shard_cover(in.rest, id, soft, f, shape);
        float slab = front.x;
        int layers = f.more.y > 1.5 ? 7 : (f.more.y > 0.5 ? 4 : 2);
        for (int i = 1; i <= layers; i++) slab = max(slab, shard_cover(in.rest - thick * float(i) / layers, id, soft, f, shape).x);
        if (slab < 0.004) discard_fragment();
        float4 m = surface.sample(linearClamp, uv_at(in.rest, f));
        float2 at = world_at(in.position.xy, f);
        float3 tone = tones[int(id)].rgb;
        float3 n = in.normal * sign(in.normal.z + 1e-4);
        n = normalize(n + float3((m.xy - 0.5) * 0.35, 0));
        // 背光：離窗的中心越近越亮；轉過去的玻璃光程變長，顏色更濃。
        float2 away = at - ROSE;
        float behind = 0.55 + 1.35 * exp(-dot(away, away) / 0.16) + 0.5 * f.state.y;
        float path = 1 / max(0.35, abs(n.z));
        float3 deep = pow(max(tone, 0.004), mix(1.0, 1.35, saturate(path - 1) * flying));
        float3 inside = through(deep, mix(lights[int(id)].x, behind, saturate(flying * 6)), max(front.y, LEAD), m.w, 1.0);
        // 太陽掃過平面時整片亮起來，接著是一道窄高光。
        float3 h = normalize(float3(-away * 1.4, 1.0) + float3(-0.25, -0.55, 0.9));
        float facing = saturate(dot(n, h));
        inside += (tone * 0.4 + f.light.rgb * 0.8) * pow(facing, 60.0) * 1.3 * flying + tone * pow(facing, 7.0) * 0.8 * flying;
        // 斜斜滑過表面的反光，跟著翻轉移動。
        float band = sin(dot(in.rest, float2(31, 22)) + n.x * 9 + n.y * 7 + in.info.z * 6);
        inside += (tone * 0.5 + f.light.rgb * 0.16) * pow(saturate(band), 6.0) * flying;
        // 切口：厚度的側面把光導出來；朝著窗中心的那一側亮、背光的那一側暗。
        // 直接對貼圖取中央差分：螢幕導數以 2×2 像素為單位，細邊會變成虛線。
        float2 across = dfdx(in.rest), down = dfdy(in.rest);
        float2 slope = float2(shape.sample(linearClamp, uv_at(in.rest + across, f)).y - shape.sample(linearClamp, uv_at(in.rest - across, f)).y,
                              shape.sample(linearClamp, uv_at(in.rest + down, f)).y - shape.sample(linearClamp, uv_at(in.rest - down, f)).y);
        float toward = dot(slope, away) / max(length(slope) * length(away), 1e-6);
        float side = saturate(slab - front.x), rim = front.x * (1 - smoothstep(0.0, 0.0040, front.y - LEAD * 0.75));
        float3 cut = (tone * 2.0 + f.light.rgb * 0.40 * saturate(toward)) * (0.30 + 0.85 * smoothstep(-0.7, 0.9, toward)) * (0.45 + 0.5 * behind);
        float3 color = mix(inside, cut, saturate(side * 0.9 + rim * 0.75 * saturate(flying * 5)));
        float edge = edge_mask(in.position.xy / f.view.w, f.view.xy / f.view.w, 12);
        float cover = slab * mix(1.0, edge, saturate(flying * 3));
        return float4(develop(color), mix(0.90, 0.80, saturate(flying * 6) * (1 - side))) * cover;
    }

    struct SparkOut { float4 position [[position]]; float2 at; float3 color [[flat]]; float2 kind [[flat]]; };

    static SparkOut place_spark(float2 p, float size, uint vid, constant RoseFrame &f) {
        SparkOut out;
        float2 corner = float2(vid & 1, vid >> 1) * 2 - 1;
        float2 screen = (p * f.view.z + corner * size) / f.view.xy * 2;
        out.position = float4(screen.x, -screen.y, 0, 1);
        out.at = corner;
        out.color = 0;
        out.kind = 0;
        return out;
    }

    // 光裡的塵埃：只在光柱照到的地方看得見，hi-hat 讓其中幾顆閃一下。
    vertex SparkOut rose_dust_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant RoseFrame &f [[buffer(0)]],
                                     constant GPUAudio &audio [[buffer(1)]], texture2d<float> shafts [[texture(0)]]) {
        float3 h = hash31(float(iid) * 1.37 + 2), g = hash31(float(iid) * 2.11 + 77);
        float2 p = float2((h.x - 0.5) * 2.36, (h.y - 0.5) * 0.92);
        p += f.state.x * 0.05 * float2(f.drift.x * (g.x - 0.5) + f.drift.y * (g.y - 0.5), f.drift.z * (g.z - 0.5) + f.drift.w * (h.z - 0.5)) * 2;
        float3 lit = shafts.sample(linearClamp, uv_at(p, f), level(0)).rgb;
        float glitter = 0;
        for (int i = 0; i < 6; i++) {
            float4 s = audio.snaps[i];
            if (s.y > 0 && hash21(float2(float(iid), s.w * 977)) > 0.80) glitter += s.y * exp(-s.x / 0.11);
        }
        float size = f.view.w * (0.75 + 1.0 * h.z * h.z + 1.1 * min(1.0, glitter));
        SparkOut out = place_spark(p, size * 1.45, vid, f);
        float edge = edge_mask(p * f.view.z / f.view.w + 0.5 * f.view.xy / f.view.w, f.view.xy / f.view.w, 18);
        out.color = (lit * 2.4 + f.light.rgb * 0.05) * (0.35 + 2.6 * glitter * f.more.x) * f.state.x * edge;
        return out;
    }

    // 小鼓的閃光：玻璃刻面上的四芒星。
    vertex SparkOut rose_star_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant RoseFrame &f [[buffer(0)]],
                                     constant float4 *stars [[buffer(1)]]) {
        float4 s = stars[iid];
        SparkOut out = place_spark(s.xy, s.z > 0 ? 0.105 * f.view.z * (0.55 + 0.45 * s.z) : 0, vid, f);
        out.color = f.light.rgb * s.z;
        out.kind = float2(1, s.w);
        return out;
    }

    fragment float4 rose_spark(SparkOut in [[stage_in]]) {
        float r = length(in.at), shape;
        if (in.kind.x > 0) {
            float c = cos(in.kind.y), s = sin(in.kind.y);
            float2 q = abs(float2(in.at.x * c - in.at.y * s, in.at.x * s + in.at.y * c));
            float ray = exp(-q.y * 46) * exp(-q.x * 5.2) + exp(-q.x * 46) * exp(-q.y * 5.2);
            shape = (ray * 1.3 + 1.4 * exp(-r * r * 90) + 0.12 * exp(-r * r * 14)) * smoothstep(1.0, 0.6, r);
        } else {
            shape = exp(-r * r * 5) * smoothstep(1.0, 0.7, r);
        }
        float3 c = develop(in.color * shape);
        return float4(c, max(c.r, max(c.g, c.b)));
    }
    """
}
