/// 機械錶芯的 MSL（自動接在 `GPUShaders.common` 後面）：資料結構與頂點、陰影、高度圖、光點。
/// 金屬的著色在 `WatchMetalShaders`，景深在 `WatchLens`，接成同一份來源。
enum WatchShaders {
    static let source = GPUShader(geometry + WatchMetalShaders.studio + WatchMetalShaders.surfaces + WatchLens.source)

    private static let geometry = """
    constant int MAT_BRIDGE = 0, MAT_PLATE = 1, MAT_GILT = 2, MAT_STEEL = 3, MAT_BLUED = 4, MAT_RUBY = 5, MAT_GOLD = 6, MAT_SPRING = 7, MAT_COMB = 8, MAT_DRUM = 9;

    struct WatchVertex { packed_float3 p, n; float code, t; };
    // 一般零件：place = 位置 xyz 與繞 z 的角度，pose = (傾斜 x, 傾斜 y, 縮放, 亂數)。
    // 彈簧：pose = (內端多轉的角度, 高度, 半厚, 亂數)，extra = (內半徑, 外半徑, 圈數, 疏密)。
    // 音梳：extra = (彎角, 長度, 寬度, 厚度)，pose.w = 頻段音量。
    struct WatchInstance { float4 place, pose, extra; };

    struct WatchScene {
        float4 right, up, back;      // 鏡頭的三個軸；w：x 與 y 的投影比例、鏡頭距離
        float4 eye;                  // 鏡頭位置；w：畫面中心的 y
        float4 lightRight, lightUp, lightDir; // 陰影貼圖的正交投影；w 是各軸半徑的倒數
        float4 look;                 // x 爆開程度、y 燈光收攏程度、z 陰影取樣數、w 環境遮蔽
        float4 fine;                 // x 各向異性取樣數、y 細節（每單位像素數）、z 開啟紋理細節、w 爆點的亮度
        float4 glintX, glintS;       // 四道沿輪系奔跑的反光：位置與強度
        float4 tint[3];              // 主光、補光、強調色（線性）
        float4 balance;              // 擺輪中心 xy、頻譜燈光、紅寶石閃光
    };

    struct WatchOut {
        float4 position [[position]];
        float3 world, normal, local;
        float3 center [[flat]];
        float t;
        float2 pose [[flat]];        // 亂數（或頻段音量）、縮放
        int code [[flat]];
    };

    inline float2 turn(float2 p, float a) { float c = cos(a), s = sin(a); return float2(p.x * c - p.y * s, p.x * s + p.y * c); }

    struct WatchPoint { float3 p, n, local; };

    inline WatchPoint watch_place(WatchVertex v, WatchInstance inst) {
        WatchPoint o;
        float3 p = float3(v.p), n = float3(v.n);
        int mat = int(v.code + 0.5) / 4;
        if (mat == MAT_SPRING) {
            float t = p.x, open = pow(t, inst.extra.w);
            float r = mix(inst.extra.x, inst.extra.y, open) + 0.05 * inst.pose.x * sin(PI * t) * (inst.extra.y < 2 ? 1.0 : 0.0) + p.y * inst.pose.z;
            float a = inst.extra.z * TAU * t + inst.pose.x * (1 - t) + inst.place.w;
            float2 d = float2(cos(a), sin(a));
            o.p = float3(d * r, p.z * inst.pose.y) + inst.place.xyz;
            o.n = n.x != 0 ? float3(d * n.x, 0) : float3(0, 0, 1);
            o.local = float3(d * r, 0);
            return o;
        }
        if (mat == MAT_COMB) {
            // 懸臂樑：越靠近齒尖轉角越大；靜止時朝觀看者伸出，彎起來就在畫面上長高。
            float s = p.y, bend = inst.extra.x, y = 0, z = 0;
            for (int k = 0; k < 6; k++) {
                float u = s * (float(k) + 0.5) / 6, a = bend * (2 * u - u * u);
                y += sin(a); z += cos(a);
            }
            float a = bend * (2 * s - s * s), along = s * inst.extra.y / 6;
            float3 tangent = float3(0, sin(a), cos(a)), face = float3(0, -cos(a), sin(a));
            float width = inst.extra.z * (1 - 0.18 * s);
            o.p = inst.place.xyz + float3(p.x * width, y * along, z * along) + face * (p.z * inst.extra.w);
            o.n = float3(1, 0, 0) * n.x + tangent * n.y + face * n.z;
            o.local = float3(p.x, s, 0);
            return o;
        }
        o.local = p;
        p *= inst.pose.z;
        p.xy = turn(p.xy, inst.place.w); n.xy = turn(n.xy, inst.place.w);
        o.p = p + inst.place.xyz;
        o.n = n;
        return o;
    }

    inline float4 watch_project(float3 p, constant WatchScene &u) {
        float D = u.back.w, x = dot(p, u.right.xyz), y = dot(p, u.up.xyz) - u.eye.w, z = dot(p, u.back.xyz);
        const float near = 12, far = 96;
        float w = D - z;
        return float4(x * u.right.w * D, y * u.up.w * D, (w - near) * far / (far - near), w);
    }

    vertex WatchOut watch_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device WatchVertex *vertices [[buffer(0)]],
                                 constant WatchScene &u [[buffer(1)]], const device WatchInstance *parts [[buffer(2)]]) {
        WatchVertex v = vertices[vid];
        WatchInstance inst = parts[iid];
        WatchPoint o = watch_place(v, inst);
        WatchOut out;
        out.position = watch_project(o.p, u);
        out.world = o.p; out.normal = o.n; out.local = o.local;
        out.center = inst.place.xyz;
        out.t = v.t;
        out.pose = float2(inst.pose.w, inst.pose.z);
        out.code = int(v.code + 0.5);
        return out;
    }

    struct WatchDepthOut { float4 position [[position]]; };
    vertex WatchDepthOut watch_shadow_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device WatchVertex *vertices [[buffer(0)]],
                                             constant WatchScene &u [[buffer(1)]], const device WatchInstance *parts [[buffer(2)]]) {
        float3 p = watch_place(vertices[vid], parts[iid]).p;
        WatchDepthOut out;
        out.position = float4(dot(p, u.lightRight.xyz) * u.lightRight.w, dot(p, u.lightUp.xyz) * u.lightUp.w, 0.5 - 0.5 * dot(p, u.lightDir.xyz) * u.lightDir.w, 1);
        return out;
    }

    // 由正上方看的高度圖：mip 給出「附近平均有多高」，是整只機芯的環境遮蔽，也是桌布上那片柔影的形狀。
    constant float2 HEIGHT_HALF = float2(13.5, 5.6);
    struct WatchHeightOut { float4 position [[position]]; float height; };
    vertex WatchHeightOut watch_height_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device WatchVertex *vertices [[buffer(0)]],
                                              const device WatchInstance *parts [[buffer(2)]]) {
        float3 p = watch_place(vertices[vid], parts[iid]).p;
        WatchHeightOut out;
        out.position = float4(p.xy / HEIGHT_HALF, 0.5 - p.z * 0.02, 1);
        out.height = p.z + 1;
        return out;
    }
    fragment float2 watch_height_fragment(WatchHeightOut in [[stage_in]]) { return float2(in.height, 1); }

    struct WatchPixel { float4 color [[color(0)]]; float4 glow [[color(1)]]; };

    // 桌布上的影子：深色桌布幾乎看不見，淺色桌布上讓機芯浮起來。
    fragment WatchPixel watch_ground_fragment(FullscreenOut in [[stage_in]], constant WatchScene &u [[buffer(1)]], constant float4 &view [[buffer(4)]],
                                              texture2d<float> heights [[texture(1)]]) {
        float2 ndc = float2(in.uv.x * 2 - 1, 1 - in.uv.y * 2);
        float2 p = float2(ndc.x / u.right.w, ndc.y / u.up.w + u.eye.w);
        float2 at = p + float2(-0.10, 0.34);
        float2 uv = float2(at.x / HEIGHT_HALF.x, -at.y / HEIGHT_HALF.y) * 0.5 + 0.5;
        float near = heights.sample(mipClamp, uv, level(2.6)).g, wide = heights.sample(mipClamp, uv, level(4.4)).g;
        float a = (0.26 * near + 0.24 * wide) * (1 - saturate(u.look.x * 1.6));
        float2 pt = in.position.xy / view.z;
        WatchPixel out;
        out.color = float4(0.004, 0.005, 0.008, 1) * a * edge_mask(pt, view.xy / view.z, 9);
        out.glow = 0;
        return out;
    }

    // MARK: 光點與軸線：兩端點拉成面向鏡頭的細長亮線
    struct WatchStreak { float4 a, b, color; };   // a.w 半寬（單位）、b.w 兩端淡出、color.w 遮蓋力
    struct WatchStreakOut { float4 position [[position]]; float2 uv; float4 color [[flat]]; float fade [[flat]]; };
    vertex WatchStreakOut watch_streak_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device WatchStreak *streaks [[buffer(0)]],
                                              constant WatchScene &u [[buffer(1)]], constant float4 &view [[buffer(4)]]) {
        WatchStreak s = streaks[iid];
        float4 a = watch_project(s.a.xyz, u), b = watch_project(s.b.xyz, u);
        float2 pa = a.xy / a.w * view.xy, pb = b.xy / b.w * view.xy, d = pb - pa;
        float l = length(d);
        d = l > 0.01 ? d / l : float2(0, 1);
        float along = (vid & 1) ? 1.0 : -1.0, side = (vid & 2) ? 1.0 : -1.0;
        float width = max(s.a.w * u.right.w * view.x * u.back.w / a.w, 0.8);
        float4 base = along > 0 ? b : a;
        float2 offset = (d * along + float2(-d.y, d.x) * side) * width;
        WatchStreakOut out;
        out.position = float4(base.xy + offset / view.xy * base.w, base.z, base.w);
        out.uv = float2(along * (l * 0.5 + width) / width, side);
        out.color = s.color;
        out.fade = s.b.w > 0 ? 1.0 : (l * 0.5) / width;
        return out;
    }
    fragment WatchPixel watch_streak_fragment(WatchStreakOut in [[stage_in]], constant float4 &view [[buffer(4)]]) {
        float over = max(0.0, abs(in.uv.x) - in.fade), d = saturate(1 - length(float2(in.fade > 1 ? over : 0.0, in.uv.y)));
        float core = d * d * (3 - 2 * d);
        float m = edge_mask(in.position.xy / view.z, view.xy / view.z, 7);
        float3 c = in.color.rgb * core * m;
        WatchPixel out;
        out.color = float4(min(c, 1.0), saturate(max(c.r, max(c.g, c.b))) * in.color.a);
        out.glow = float4(c * 0.9, 0);
        return out;
    }

    """
}
