/// 手指碰到水面時多畫的東西；只有 `koi_surface_touch` 用得到。
enum KoiTouchShaders {
    static let source = """
    // MARK: 手指
    struct KoiTouch {
        float4 finger;       // xy、照亮水底的程度、漣漪數
        float4 flash;        // 按下的那一點 xy、亮度
        float4 sway;         // 拖動視窗時水往哪裡湧 xy
        float4 food;         // 飼料的範圍：圓心 xy、半徑、粒數
        float4 rings[\(KoiTouch.ringCount)];   // 漣漪 xy、經過秒數、強度
        float4 pellets[\(KoiVisitors.pelletCount)];  // 飼料 xy、離水高度、不透明度
        float4 leaves[\(KoiStage.pads.count)];   // 浮葉的中心 xy、被推開的距離 xy
    };

    // 指尖的漣漪：一圈主波，裡面跟著一圈細的。
    inline void koi_hand_rings(float2 p, constant KoiTouch &h, constant KoiFrame &f, float live, thread float2 &slope, thread float3 &light) {
        int count = int(h.finger.w);
        for (int i = 0; i < count; i++) {
            float4 o = h.rings[i];
            float2 d = p - o.xy;
            float r = length(d), big = saturate(o.w);
            float t = o.z / mix(0.42, 1.05, big);
            float radius = 2.5 + (44 + 40 * big) * o.z * (1.0 + 0.5 * exp(-o.z * 7));
            if (t >= 1 || r > radius + 14) continue;
            float width = 1.15 + 0.5 * big + o.z * 2.4;
            float x = (r - radius) / width, y = (r - radius * 0.55) / (width * 0.8);
            float fade = (1 - t) * (1 - t) * o.w * live, ring = exp(-x * x), inner = 0.5 * exp(-y * y);
            float2 n = d / max(r, 0.5);
            slope -= n * (x * ring + y * inner) * fade * 0.8;
            light += f.glint.rgb * (ring + inner * 0.6) * (0.60 + 0.40 * dot(n, float2(-0.55, -0.83))) * fade * 1.5;
        }
        // 整池往一邊湧：長長的波面，中間高、兩邊低。
        float push = length(h.sway.xy);
        if (push > 0) {
            float2 along = h.sway.xy / push;
            float bow = dot(p, along) * 0.052 + 0.5 * sin(dot(p, float2(-along.y, along.x)) * 0.035) - push * 3.0;
            slope += along * push * (0.14 + 0.42 * sin(bow) + 0.16 * sin(bow * 2.3 + 1.0));
        }
    }

    // 透過指尖下的水面，池底亮起來。
    inline float koi_hand_lamp(float2 p, constant KoiTouch &h) {
        float2 a = p - h.finger.xy, b = p - h.flash.xy;
        return h.finger.z * 0.62 * exp(-dot(a, a) / 1000.0) + h.flash.z * 0.85 * exp(-dot(b, b) / 1500.0);
    }

    // 浮葉被推開：葉面整片移動，外圍很快淡掉。
    inline float2 koi_hand_leaves(float2 p, constant KoiTouch &h) {
        float2 sum = float2(0);
        float total = 0.35;
        for (int i = 0; i < \(KoiStage.pads.count); i++) {
            float4 leaf = h.leaves[i];
            float2 d = p - leaf.xy - leaf.zw;
            float near = exp(-dot(d, d) / 260.0);
            sum += leaf.zw * near;
            total += near;
        }
        return sum / max(total, 1.0);
    }

    // 飼料：琥珀色的小丸子，落下時離影子遠、看起來大。
    inline float4 koi_hand_food(float2 p, constant KoiTouch &h, constant KoiFrame &f, float4 out) {
        if (h.food.w <= 0 || distance(p, h.food.xy) > h.food.z) return out;
        int count = int(h.food.w);
        float aa = 0.8 / f.world.z;
        for (int i = 0; i < count; i++) {
            float4 o = h.pellets[i];
            float size = 1.9 * (1 + o.z * 0.030);
            float shade = 1 - smoothstep(size * 0.5, size * 1.6 + o.z * 0.05, distance(p, o.xy + float2(1.2, 1.8)));
            out.rgb *= 1 - 0.50 * shade * o.w;
            float2 d = p - o.xy + float2(0, o.z);
            float cover = (1 - smoothstep(size - aa, size + aa, length(d))) * o.w;
            float lit = saturate(0.62 - dot(d / size, float2(0.42, 0.55)));
            float3 color = mix(f.gold.rgb, float3(0.95, 0.52, 0.20), 0.55) * (0.38 + 0.95 * lit) + pow(lit, 8.0) * 0.35;
            out = mix(out, float4(color, 1), cover);
        }
        return out;
    }

    """
}
