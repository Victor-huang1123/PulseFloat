/// 唱機的固定尺寸（MSL 與 Swift 共用同一份數字）、鏡頭與攝影棚環境光。單位大約等於 402×155 pt 視窗的 1 pt。
/// 座標：x 向右、y 向上（木座上緣為 0）、z 朝觀看者。
enum VinylGeometry {
    static let discX: Float = -83, discY: Float = 9.6, discRadius: Float = 84, labelRadius: Float = 31
    /// 音溝的外緣與內緣半徑。
    static let grooveOuter: Float = 80.5, grooveInner: Float = 39
    static let pivotX: Float = 25, pivotY: Float = 22, pivotZ: Float = -50
    static let armLength: Float = 119
    static let meterX: Float = 100, meterSpacing: Float = 33.5
    static let tubeSpacing: Float = 30, tubeZ: Float = -22
    /// 整座唱機需要的畫面大小（pt）；視窗比例不同時等比縮放置中。
    static let frameWidth: Float = 402, frameHeight: Float = 155

    static let source = """
    constant float3 V_DISC = float3(\(discX), \(discY), 0);
    constant float V_DISC_R = \(discRadius), V_LABEL_R = \(labelRadius), V_PLATTER_R = 88.0;
    constant float V_GROOVE_OUT = \(grooveOuter), V_GROOVE_IN = \(grooveInner);
    constant float3 V_PIVOT = float3(\(pivotX), \(pivotY), \(pivotZ));
    constant float V_METER_X = \(meterX), V_METER_DX = \(meterSpacing);
    constant float2 V_METER_HALF = float2(29.5, 21.5);
    constant float V_TUBE_X = \(meterX), V_TUBE_DX = \(tubeSpacing), V_TUBE_Z = \(tubeZ);
    constant float V_TUBE_LOW = 8.0, V_TUBE_TOP = 56.0, V_TUBE_R = 12.5;
    // 俯角 40 度的長鏡頭。
    constant float3 V_FORWARD = float3(0, -0.64279, -0.76604), V_UP = float3(0, 0.76604, -0.64279);
    constant float V_DISTANCE = 1100.0;
    // VU 表的面板正對鏡頭，表面上的字才不會變形。
    constant float3 V_FACE = float3(0, 0.64279, 0.76604);
    constant float3 V_METER_C = float3(V_METER_X, 25.5, 67.5);
    // 主燈在左後上方，陰影往右前方落。
    constant float3 V_KEY_POS = float3(-420, 560, -330);

    struct VRay { float3 o, d; };

    // p 是 pt；view 是寬、高（pt）、每 pt 像素數、每 pt 的世界單位。
    inline VRay v_ray(float2 p, float4 view) {
        float2 s = (p - view.xy * 0.5) * view.w * float2(1, -1) - float2(0, 8.5);
        VRay ray;
        ray.o = -V_FORWARD * V_DISTANCE;
        ray.d = normalize(V_FORWARD * V_DISTANCE + float3(s.x, 0, 0) + V_UP * s.y);
        return ray;
    }

    // 攝影棚：左後上方一片大柔光箱、右前方一條細長的補光。
    inline float3 v_env(float3 d) {
        float3 c = mix(float3(0.03, 0.027, 0.025), float3(0.17, 0.165, 0.165), smoothstep(-0.25, 1.0, d.y));
        const float3 k = normalize(float3(-0.50, 0.72, -0.48)), kx = normalize(cross(float3(0, 1, 0), k)), ky = cross(k, kx);
        float a = dot(d, k);
        if (a > 0.05) {
            float2 q = float2(dot(d, kx), dot(d, ky)) / a;
            c += float3(2.5, 2.3, 2.05) * smoothstep(0.62, 0.34, abs(q.x)) * smoothstep(0.44, 0.22, abs(q.y));
        }
        // 正面很淡的大反光板，讓朝向鏡頭的金屬面有漸層。
        c += float3(0.30, 0.29, 0.275) * smoothstep(0.72, 1.0, dot(d, normalize(float3(-0.42, 0.72, 0.55))));
        float s = dot(d, normalize(float3(0.86, 0.30, 0.42)));
        c += float3(0.55, 0.62, 0.72) * smoothstep(0.955, 0.985, s);
        return c;
    }
    // 燈管 k（0 或 1）中段的位置。
    inline float3 v_tube(int k) { return float3(V_TUBE_X + (k == 0 ? -V_TUBE_DX : V_TUBE_DX), 31.0, V_TUBE_Z); }
    // 光線到垂直軸（燈管、軸心）的最近點：x 橫向距離（帶正負號）、y 高度。
    inline float2 v_axis(VRay ray, float2 at) {
        float2 o = ray.o.xz - at, d = ray.d.xz;
        float t = -dot(o, d) / max(dot(d, d), 1e-6);
        float2 q = o + d * t;
        return float2(q.x, ray.o.y + ray.d.y * t);
    }
    // 玻璃管在高度 y 的半徑（上端是圓頂，下端收進管座）。
    inline float v_glass(float y) {
        float top = saturate((y - (V_TUBE_TOP - 11.0)) / 11.0), low = saturate((V_TUBE_LOW + 5.0 - y) / 5.0);
        return V_TUBE_R * sqrt(max(0.0, 1.0 - top * top)) * (1.0 - 0.28 * low * low);
    }
    """
}
