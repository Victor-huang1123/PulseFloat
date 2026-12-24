/// 被手的氣流吹散的小燈：位置照舊由 `lantern_drift` 算，再跟著附近的氣流飄開。
enum LanternTouchShader {
    static let source = """
    // 氣流的格子（`LanternTouch` 的 columns × rows）：xy 位移、z 火光。
    inline float3 lantern_draught(float2 at, constant LanternFrame &f, constant float4 *air) {
        float2 g = clamp(float2(at.x / f.view.z + 0.5, at.y / 0.8) * float2(15, 7), 0.0, float2(14.999, 6.999)), c = floor(g), s = smoothstep(0.0, 1.0, g - c);
        int i = int(c.y) * 16 + int(c.x);
        return mix(mix(air[i].xyz, air[i + 1].xyz, s.x), mix(air[i + 16].xyz, air[i + 17].xyz, s.x), s.y);
    }
    inline LanternLight lantern_blown(uint iid, constant LanternFrame &f, constant float4 *air) {
        LanternLight l = lantern_drift(iid, f);
        float3 blow = lantern_draught(l.place.xy, f, air);
        // 輕的飄得遠、重的跟得慢，散開時才不會像一整片布。
        float loose = 0.55 + 0.9 * hash11(float(iid) * 1.9 + 3.0);
        l.place.xy += blow.xy * loose;
        l.place.w += blow.x * 3.0;
        l.place.z *= 1.0 + 0.22 * blow.z;
        l.look.y += 0.85 * blow.z;
        return l;
    }
    vertex LanternOut lantern_drift_touch_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant LanternFrame &f [[buffer(0)]],
                                                 constant float4 *air [[buffer(2)]]) {
        return lantern_place(lantern_blown(iid, f, air), vid, f);
    }
    vertex LanternOut lantern_drift_mirror_touch_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant LanternFrame &f [[buffer(0)]],
                                                        constant float4 *air [[buffer(2)]]) {
        return lantern_place(lantern_drift_down(lantern_blown(iid, f, air), iid, f), vid, f);
    }
    """
}
