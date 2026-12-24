/// 玻璃上的水：細小水珠的底圖、水滴、痕跡與飛濺的亮點。
enum RainWaterShaders {
    static let text = """
    // 一層抖動格點上的水珠：xy 是珠內座標（−1…1）、z 覆蓋率、w 亂數。
    inline float4 bead_layer(float2 p, float size, float salt, float px) {
        float2 g = p / size, id = floor(g);
        float4 best = float4(0);
        for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
            float2 c = id + float2(x, y);
            float2 j = hash22(c + salt);
            float seed = hash21(c + salt * 1.7 + 5.3);
            float r = 0.10 + 0.42 * seed * seed;
            float2 d = (g - c - 0.5 - (j - 0.5) * 0.9) / r;
            d.x *= 1 + 0.25 * (j.y - 0.5);
            float cover = saturate((1 - length(d)) * r * size / px + 0.5);
            if (cover > best.z) best = float4(d, cover, fract(seed * 17.7 + j.x));
        }
        return best;
    }

    // rg 珠內座標、b 覆蓋率、a 亂數。大小以 pt 計，視窗越大水珠越多。
    fragment float4 rain_mist(FullscreenOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]], constant RainUniforms &u [[buffer(1)]]) {
        float s = max(audio.view.z, 0.5);
        float2 p = in.position.xy / s;
        float unit = clamp(audio.view.y / s / 155.0, 0.6, 1.35);
        float4 b = bead_layer(p, 2.6 * unit, 3.0, 1 / s);
        float4 m = bead_layer(p, 6.0 * unit, 41.0, 1 / s);
        if (m.w < 0.62 && m.z > 0) b = mix(b, m, m.z);
        return float4(saturate(b.xy * 0.5 + 0.5), b.z, b.w);
    }

    struct TrackInstance { float4 ends; float4 shape; };
    vertex QuadOut rain_track_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant RainUniforms &u [[buffer(1)]],
                                     const device TrackInstance *list [[buffer(2)]]) {
        TrackInstance t = list[iid];
        float2 a = t.ends.xy, b = t.ends.zw, axis = b - a;
        float len = max(length(axis), 1e-5), r = t.shape.x * 1.15;
        axis /= len;
        float2 corner = quad_corner(vid);
        float2 p = (a + b) * 0.5 + float2(-axis.y, axis.x) * corner.x * r + axis * corner.y * (len * 0.5 + r);
        QuadOut out;
        out.position = stage_position(p, u.stage.x);
        out.local = p;
        out.a = t.ends;
        out.b = float4(r, t.shape.y, 0, 0);
        return out;
    }
    fragment float4 rain_track(QuadOut in [[stage_in]]) {
        float d = sdSegment(in.local, in.a.xy, in.a.zw) / in.b.x;
        d += (vnoise(in.local * 70.0) - 0.5) * 0.22;
        float w = smoothstep(1.0, 0.72, d) * in.b.y;
        return float4(w, w, w, w);
    }

    struct DropInstance { float4 place; float4 shape; };
    vertex QuadOut rain_drop_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant GPUAudio &audio [[buffer(0)]],
                                    constant RainUniforms &u [[buffer(1)]], const device DropInstance *list [[buffer(2)]]) {
        DropInstance d = list[iid];
        // 縮圖只有 48 px 高：只留幾顆放大的水滴，才認得出來。
        float zoom = audio.view.y < 110 ? (d.place.z > 0.034 && d.shape.x < 0.6 ? 1.9 : 0.0) : 1.0;
        float2 r = d.place.zw * zoom, corner = quad_corner(vid) * 1.45;
        corner.y = corner.y < 0 ? corner.y * (1 + 1.1 * d.shape.y) : corner.y;
        QuadOut out;
        out.position = stage_position(d.place.xy + corner * r, u.stage.x);
        out.local = corner;
        out.a = float4(r, 0, 0);
        out.b = float4(d.shape.xyz, max(r.x, r.y) * audio.view.y);
        return out;
    }
    // rg 滴內座標（邊緣長度 1）、b 半徑，都乘上覆蓋率；a 覆蓋率。
    fragment float4 rain_drop(QuadOut in [[stage_in]]) {
        float2 q = in.local;
        float seed = in.b.x * 6.2832, tail = in.b.y, splat = in.b.z;
        if (q.y < 0) {
            q.y /= 1 + 1.0 * tail;
            q.x /= 1 - 0.42 * tail * smoothstep(0.1, 1.0, -q.y);
        }
        // 靜止的水滴不圓：下半部比較重。
        q.x *= 1 - 0.10 * q.y * (1 - tail);
        float t = atan2(q.y, q.x);
        float still = 1 - 0.7 * tail;
        float edge = 1 + still * (0.075 * sin(t * 2 + seed) + 0.055 * sin(t * 3 + seed * 2.3) + 0.022 * sin(t * 5 + seed * 4.1));
        edge += splat * (0.62 * (vnoise(float2(cos(t), sin(t)) * 3.4 + in.b.x * 90.0) - 0.45) + 0.05 * sin(t * 11 + seed * 5));
        q /= edge;
        float d = length(q), px = max(in.b.w, 0.6);
        float cover = saturate((1 - d) * px + 0.5) * saturate(px * 0.8);
        // 濺開時中間薄、外圈厚。
        cover *= 1 - 0.55 * splat * smoothstep(0.75, 0.2, d);
        return float4(q * cover, max(in.a.x, in.a.y) * cover, cover);
    }

    struct SparkInstance { float4 place; float4 motion; };
    vertex QuadOut rain_spark_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant GPUAudio &audio [[buffer(0)]],
                                     constant RainUniforms &u [[buffer(1)]], const device SparkInstance *list [[buffer(2)]]) {
        SparkInstance s = list[iid];
        float speed = length(s.motion.xy);
        float2 axis = speed > 1e-4 ? s.motion.xy / speed : float2(1, 0);
        float r = max(s.place.z, 1.2 / audio.view.y) * 2.2, longer = 1 + min(speed * 1.2, 0.8);
        float2 corner = quad_corner(vid);
        QuadOut out;
        out.position = stage_position(s.place.xy + axis * corner.x * r * longer + float2(-axis.y, axis.x) * corner.y * r, u.stage.x);
        out.local = corner;
        out.a = float4(mix(palette3(audio.color, s.place.x / u.stage.x), u.warm.rgb, 0.25), s.place.w);
        out.b = s.place;
        return out;
    }
    fragment float4 rain_spark(QuadOut in [[stage_in]], constant GPUAudio &audio [[buffer(0)]]) {
        float d = length(in.local);
        float g = exp(-d * d * 9.0) * 1.6 + exp(-d * d * 3.0) * 0.35 * smoothstep(1.0, 0.6, d);
        float3 c = develop(in.a.rgb * g * in.a.w * 1.6);
        float2 size = audio.view.xy;
        c *= edge_mask(in.position.xy / audio.view.z, size / audio.view.z, 6.0);
        // 玻璃板已經不透明：只蓋掉一點底下的畫面，水花才是亮光而不是色塊。
        return float4(c, 0.35 * max(c.r, max(c.g, c.b)));
    }

    """
}
