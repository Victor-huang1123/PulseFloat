/// 路邊：棕櫚樹（用幾何畫進貼圖一次）與橫跨路面的霓虹門架；小鼓點亮它們，濕地面有倒影。
enum OutrunRoadsideShaders {
    static let text = """
    // MARK: 棕櫚樹的貼圖：rgb 是（受光、葉脈方向、邊緣）× 覆蓋率
    constant int outrunLeaves = 46;
    struct OutrunLeafOut { float4 position [[position]]; float3 look; };
    vertex OutrunLeafOut outrun_leaf_vertex(uint id [[vertex_id]], uint instance [[instance_id]]) {
        int frond = int(instance) / (outrunLeaves * 2), rest = int(instance) % (outrunLeaves * 2), side = rest & 1;
        float t = (float(rest / 2) + 0.5) / float(outrunLeaves), h = hash11(float(frond) * 3.7 + 1.0);
        float angle = mix(-0.42, PI + 0.42, (float(frond) + 0.2 + 0.6 * h) / 15.0);
        float2 dir = float2(cos(angle), sin(angle)), crown = float2(0.03, 0.40);
        float len = 0.62 + 0.26 * hash11(float(frond) * 9.1), droop = 0.50 + 0.26 * h - 0.18 * dir.y;
        float2 at = crown + dir * len * t - float2(0, droop * t * t), way = normalize(dir * len - float2(0, 2 * droop * t));
        float sign_ = side ? 1.0 : -1.0, a = sign_ * mix(1.25, 0.45, t);
        float2 leaf = normalize(float2(way.x * cos(a) - way.y * sin(a), way.x * sin(a) + way.y * cos(a)) - float2(0, 0.45));
        float size = 0.25 * pow(sin(PI * saturate(0.12 + 0.86 * t)), 0.7) * (0.8 + 0.4 * hash11(float(instance)));
        float2 across = float2(-leaf.y, leaf.x) * 0.0085;
        float2 p = id == 0 ? at - across : id == 1 ? at + across : at + leaf * size - float2(0, size * 0.18);
        OutrunLeafOut out;
        out.position = float4(p.x / 1.02, p.y / 1.5 + 0.18, 0, 1);
        out.look = float3(0.35 + 0.5 * h, t, id == 2 ? 1.0 : 0.25);
        return out;
    }
    vertex OutrunLeafOut outrun_trunk_vertex(uint id [[vertex_id]]) {
        float t = float(id / 2) / 40.0, side = id & 1 ? 1.0 : -1.0;
        float bend = 0.03 + 0.10 * (1 - t) * (1 - t) - 0.03 * sin(t * PI);
        float y = mix(-1.78, 0.44, t), w = mix(0.052, 0.026, t) + 0.024 * exp(-t * 14.0) + 0.004 * float(int(id / 2) & 1) + 0.02 * smoothstep(0.93, 1.0, t);
        OutrunLeafOut out;
        out.position = float4((bend + side * w) / 1.02, y / 1.5 + 0.18, 0, 1);
        out.look = float3(0.25 + 0.2 * float(int(id / 2) & 1), 0, id & 1 ? 1.0 : 0.0);
        return out;
    }
    fragment float4 outrun_leaf_fragment(OutrunLeafOut in [[stage_in]]) { return float4(in.look, 1); }

    // MARK: 棕櫚樹
    struct OutrunPalmOut { float4 position [[position]]; float2 uv; float4 look [[flat]]; float mirror; };
    inline int outrun_kind(int pair, constant OutrunScene &S) { return (int(S.road.x / 8.0) + pair) % 3; }
    vertex OutrunPalmOut outrun_palm_vertex(uint id [[vertex_id]], uint instance [[instance_id]], constant OutrunScene &S [[buffer(0)]], constant float4 &P [[buffer(1)]]) {
        int pair = 11 - int(instance) / 2, side = int(instance) & 1, kind = outrun_kind(pair, S);
        float2 corner = float2(id & 1 ? 1.0 : -1.0, id & 2 ? 1.0 : 0.0);
        float z = float(pair + 1) * 8.0 - fmod(S.road.x, 8.0), h = hash21(float2(kind, side) + 3.0);
        OutrunPalmOut out;
        out.position = float4(0, 0, -1, 1);
        float size = 5.6 + 1.5 * h, lean = side ? 1.0 : -1.0;
        float3 at = float3(outrunRoadX + lean * (5.3 + 1.1 * h) + corner.x * size * 0.34, corner.y * size * P.x, z + 1.5 * h);
        float3 v = outrun_view(at, S);
        out.uv = float2((h > 0.5 ? corner.x : -corner.x) * 0.5 + 0.5, 1 - corner.y);
        out.mirror = corner.y;
        // 快到鏡頭時淡出，遠的融進薄霧。
        float show = smoothstep(2.6, 5.5, v.z) * smoothstep(74.0, 40.0, v.z) * (1 - 0.85 * S.drop.z);
        out.look = float4(S.lights[pair], show, exp(-v.z / 46.0), h);
        if (kind == 0 || v.z < 0.6 || show <= 0) { return out; }
        out.position = outrun_clip(v, S, outrun_size(S));
        return out;
    }
    fragment float4 outrun_palm_fragment(OutrunPalmOut in [[stage_in]], constant OutrunScene &S [[buffer(0)]], constant float4 &P [[buffer(1)]], texture2d<float> palm [[texture(0)]]) {
        float4 t = palm.sample(mipClamp, in.uv, bias(-0.5));
        float light = in.look.x * (0.35 + 0.65 * S.mood.y) * (1 - 0.65 * S.mood.x);
        float3 base = mix(S.color[2].rgb * 0.24, S.color[0].rgb * 0.16, 0.45 + 0.55 * in.look.z);
        // 平常是逆光的剪影，只有邊緣沾到夕陽；小鼓從樹下往上打燈。
        float3 c = base * t.a + S.color[4].rgb * 0.10 * t.b * in.look.z * (1 - 0.8 * S.mood.x);
        float rise = mix(1.0, 0.35, in.mirror);
        c += (S.color[9].rgb * 3.4 + S.color[6].rgb * 0.4) * light * (0.05 * t.a + 0.55 * t.r + 1.1 * t.b * t.b) * rise;
        float a = in.look.y * outrun_mask(in.position.xy, S) * (P.x > 0 ? 1.0 : 0.42 * exp(-in.mirror * 1.6) * (0.6 + 0.4 * S.road.z));
        return float4(c, t.a) * a;
    }

    // MARK: 霓虹門架：每一段是面向鏡頭的燈管
    struct OutrunTubeOut { float4 position [[position]]; float2 uv; float4 look [[flat]]; float mirror; };
    vertex OutrunTubeOut outrun_tube_vertex(uint id [[vertex_id]], uint instance [[instance_id]], constant OutrunScene &S [[buffer(0)]], constant float4 &P [[buffer(1)]]) {
        const float2 shape[6] = { float2(-4.75, 0), float2(-4.75, 4.2), float2(-3.55, 5.3), float2(3.55, 5.3), float2(4.75, 4.2), float2(4.75, 0) };
        int part = int(instance) % 10, gate = 3 - int(instance) / 10, segment = part % 5;
        bool inner = part >= 5;
        int first = (3 - outrun_kind(0, S)) % 3, pair = first + gate * 3;
        OutrunTubeOut out;
        out.position = float4(0, 0, -1, 1);
        out.uv = 0; out.look = 0; out.mirror = 0;
        if (pair > 11) { return out; }
        float z = float(pair + 1) * 8.0 - fmod(S.road.x, 8.0);
        float2 a = shape[segment], b = shape[segment + 1], scale = inner ? float2(0.945, 0.935) : float2(1);
        float3 p0 = float3(outrunRoadX + a.x * scale.x, a.y * scale.y * P.x, z), p1 = float3(outrunRoadX + b.x * scale.x, b.y * scale.y * P.x, z);
        float3 v0 = outrun_view(p0, S), v1 = outrun_view(p1, S);
        if (min(v0.z, v1.z) < 0.8) { return out; }
        float2 way = normalize(v1.xy / v1.z - v0.xy / v0.z);
        bool end = id & 2, over = id & 1;
        float3 v = end ? v1 : v0;
        float unit = v.z / (S.camera.w * S.screen.z), thick = max(inner ? 0.028 : 0.048, 0.7 * unit) * 3.0;
        v.xy += float2(-way.y, way.x) * (over ? thick : -thick) + way * (end ? thick : -thick) * 0.3;
        out.position = outrun_clip(v, S, outrun_size(S));
        out.uv = float2(0, over ? 3.0 : -3.0);
        float show = smoothstep(3.0, 6.0, v.z) * smoothstep(80.0, 42.0, v.z) * (1 - 0.9 * S.drop.z) * min(1.0, thick / 3.0 / (0.7 * unit) + 0.2);
        out.look = float4(S.lights[pair], show, inner ? 1 : 0, exp(-v.z / 50.0));
        out.mirror = (end ? b.y : a.y) / 5.3;
        return out;
    }
    fragment float4 outrun_tube_fragment(OutrunTubeOut in [[stage_in]], constant OutrunScene &S [[buffer(0)]], constant float4 &P [[buffer(1)]]) {
        float v = abs(in.uv.y), body = smoothstep(1.15, 0.75, v), core = exp(-v * v * 2.2), halo = exp(-v * 1.3) * smoothstep(3.0, 2.0, v);
        float light = in.look.x * (0.35 + 0.65 * S.mood.y) * (1 - 0.65 * S.mood.x);
        float3 tone = in.look.z > 0.5 ? S.color[5].rgb : S.color[9].rgb;
        float3 c = S.color[0].rgb * 0.35 * body + tone * core * (0.34 + 0.25 * S.mood.w) * (1 - 0.8 * S.mood.x) + tone * light * (core * 4.0 + halo * 0.8);
        float a = max(body * 0.9, saturate(light * halo));
        float shade = in.look.y * outrun_mask(in.position.xy, S) * (P.x > 0 ? 1.0 : 0.40 * exp(-in.mirror * 1.2) * (0.6 + 0.4 * S.road.z));
        return float4(c, a) * shade;
    }
    """
}
