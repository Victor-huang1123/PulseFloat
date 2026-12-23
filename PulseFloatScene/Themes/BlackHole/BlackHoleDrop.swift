import PulseFloatCore
import SceneKit

/// 黑洞的爆點：張力把吸積盤往內拉、變暗轉紅；爆點時盤面由內往外重新點燃、整個系統側傾，
/// 兩道相對論性噴流沿著視窗的對角線射出去，重力波掃過細環。
///
/// 全部由 `BeatField.drop` 的 `age` 算出來，唯一的狀態是低通過的張力與爆點那一刻的值，所以一定會落地。
struct BlackHoleDropState: Equatable {
    /// 低通後的張力 0...1；爆點那一幀交棒給 `held`。
    private(set) var pull: Float = 0
    /// 爆點那一刻的張力（盤面從這個樣子彈開）。
    private(set) var held: Float = 0
    /// 爆點後的秒數與強度（已乘上動態強度）；沒有時都是 0。
    private(set) var age: Float = 0
    private(set) var strength: Float = 0
    private var seed: Float = 0

    mutating func advance(_ beat: BeatField, effects: Float) {
        if beat.dropHit != nil {
            // 張力很低的爆點也要先有暗下來的盤面可以點燃
            held = max(pull, 0.45)
            pull = 0
        }
        strength = beat.drop.strength * (0.45 + 0.55 * effects)
        // 大場面演完之前不理會新的張力，結束時才不會跳
        pull = approach(pull, strength > 0 ? 0 : beat.tension, dt: beat.dt, attack: 0.22, release: 0.5, snap: 4e-3)
        // 爆點那一幀噴流就已經離開兩極
        age = strength > 0 ? beat.drop.age + 0.03 : 0
        seed = strength > 0 ? beat.drop.seed : 0
        if strength == 0 { held = 0 }
    }

    var isSettled: Bool { strength == 0 && pull == 0 }

    /// 盤面與軌道收緊的程度：張力時 0...1，爆點後像彈簧一樣衝過頭（負值）再回到 0。
    var squeeze: Float {
        guard strength > 0 else { return pull }
        return pull + held * expf(-6.5 * age) * cosf(13 * age) * landing
    }

    /// 盤面變暗轉紅的程度（爆點後只剩點火波前還沒走到的地方）。
    var dim: Float { strength > 0 ? max(pull, held) : pull }

    /// 噴流往哪一條對角線：+1 右上到左下、−1 左上到右下；每次爆點輪流，連同角度的小變化。
    var direction: Float { seed < 0.5 ? 1 : -1 }
    var lean: Float { direction * (0.94 + 0.12 * seed) }

    /// 系統側傾（弧度）：與噴流相反的方向，盤面與噴流在畫面上交叉成 X。
    var roll: Float {
        guard strength > 0 else { return 0 }
        let rise = 1 - expf(-9 * age) * cosf(7 * age)
        return -direction * 0.2 * min(1.2, strength) * rise * landing
    }

    /// 收尾：1.2 到 2.35 秒平滑回到 0。
    private var landing: Float {
        let t = min(1, max(0, (age - 1.2) / 1.15))
        return 1 - t * t * (3 - 2 * t)
    }

    /// `u_dyn2` 第 3 欄。
    var packed: SIMD4<Float> { SIMD4(age, strength, squeeze, dim) }
}

extension BlackHoleShaders {
    /// 噴流的平面網格：x 沿著軸（−1...1，正的是朝向觀看者的一側）、y 橫向。沿軸分段，黑洞兩側才能有不同深度。
    @MainActor
    static func jetMesh() -> SCNGeometry {
        let columns = 12
        var vertices: [SCNVector3] = [], indices: [UInt32] = []
        var i = 0
        while i <= columns {
            let x = CGFloat(i) / CGFloat(columns) * 2 - 1
            vertices.append(SCNVector3(x, -1, 0))
            vertices.append(SCNVector3(x, 1, 0))
            if i < columns {
                let a = UInt32(i * 2)
                indices.append(contentsOf: [a, a + 1, a + 2, a + 2, a + 1, a + 3])
            }
            i += 1
        }
        let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: vertices)],
                                   elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
        geometry.boundingBox = (SCNVector3(-2.4, -2.4, -2.4), SCNVector3(2.4, 2.4, 2.4))
        return geometry
    }

    /// 噴流：螢幕對齊的帶狀平面，沿視窗的對角線、朝向觀看者的一側較近較亮。平常所有頂點收成一點，不畫任何像素；
    /// 圖層一直留著，第一次爆點才不會因為編譯而停頓。u_dyn1[3].w = 對角線的方向（±1）與角度的小變化。
    static let jetGeometry = common + arguments + """
    #pragma varyings
    float4 v_jet;
    #pragma body
    float2 q = _geometry.position.xy;
    float4 drop = u_dyn2[3];
    float4x4 mv = scn_node.modelViewTransform;
    float3 hole = (mv * float4(0.0, 0.0, 0.0, 1.0)).xyz;
    float2 halfView = -hole.z / float2(scn_frame.projectionTransform[0][0], scn_frame.projectionTransform[1][1]);
    float lean = u_dyn1[3].w;
    float ang = clamp(atan2(halfView.y, halfView.x) * 0.9, 0.2, 0.9) * abs(lean);
    float2 axis = float2(cos(ang) * sign(lean), sin(ang));
    float2 across = float2(-axis.y, axis.x);
    // 只需要到視窗的角落；寬度在小視窗與大視窗同比例
    float reach = drop.y > 0.0 ? length(halfView) * 1.12 : 0.0;
    float2 local = float2(q.x * reach, q.y * reach * 0.3);
    float3 v = hole + float3(axis * local.x + across * local.y, 0.3 * local.x);
    float4 clip = scn_frame.projectionTransform * float4(v, 1.0);
    _geometry.position = scn_node.inverseModelViewTransform * float4(v, 1.0);
    out.v_jet = float4(local / max(reach, 1e-3) * 2.0, clip.xy / max(clip.w, 1e-3));
    """

    /// 座標以「半條對角線 = 2」為單位。芯、三股螺旋磁力線、沿著磁力線跑的光結、被照亮的外鞘、最前面的弓形震波。
    static let jetFragment = common + arguments + """
    #pragma body
    float x = in.v_jet.x;
    float y = in.v_jet.y;
    float2 ndc = abs(in.v_jet.zw);
    float t = u_dyn2[3].x;
    float power = u_dyn2[3].y;
    bool near = x > 0.0;
    float ax = abs(x);
    float base = 0.33;
    float head = base + 2.0 * (1.0 - exp(-t * 6.5));
    float tail = base - 0.55 + 2.6 * smoothstep(0.75, 2.3, t);
    float along = max(ax - base, 0.0);
    float w = 0.024 + 0.088 * pow(along, 0.8) + 0.05 * smoothstep(0.9, 1.6, along);
    float u = y / w;
    if (abs(u) > 4.5 || ax > head + 0.12 || power <= 0.0) { discard_fragment(); }
    float env = smoothstep(base * 0.93, base + 0.1, ax) * smoothstep(tail, tail + 0.6, ax);
    float body = env * (1.0 - smoothstep(head - 0.1, head, ax));
    float flow = near ? 0.0 : 37.0;
    // 紊流往外流：沿軸拉長的細絲
    float n = bh_fbm(float2(ax * 4.0 - t * 8.0 + flow, u * 2.6 + 9.0), 256, 4, 3.0);
    float spine = exp(-u * u * 34.0) * (0.55 + 1.3 * n) + 0.3 * exp(-u * u * 5.0) * n;
    float rim = (abs(u) - 0.92) / 0.2;
    float wisp = smoothstep(0.42, 0.8, n);
    float sheath = exp(-rim * rim) * (0.1 + 1.2 * wisp) + 0.8 * exp(-u * u * 1.1) * wisp;
    float helix = 0.0;
    float knots = 0.0;
    float pitch = 11.0 * pow(along + 0.02, 0.72);
    float slope = 7.9 * pow(along + 0.05, -0.28) * w;
    for (int i = 0; i < 3; i++) {
        float ph = pitch - t * 7.0 + float(i) * 2.0943951;
        float ys = 0.86 * sin(ph);
        float c = 0.5 + 0.5 * cos(ph);
        // 除以斜率：螺旋橫切過軸的地方線也一樣細
        float g = 0.86 * slope * cos(ph);
        float d = (u - ys) / sqrt(1.0 + g * g);
        helix += (exp(-d * d * 190.0) + 0.16 * exp(-d * d * 16.0)) * (0.1 + 0.9 * c * c);
        // 光結沿著這一股往外跑
        float s = (ax - t * 1.25) / 0.52 + float(i) * 0.3333;
        float id = floor(s);
        float f = (s - id - 0.5) * 0.52;
        float lum = bh_hash(int2(int(id) + 64, i + (near ? 3 : 0)));
        float dy = (u - ys) * w;
        float r2 = f * f * 0.55 + dy * dy;
        knots += (0.3 + lum) * (0.3 + 0.7 * c) * (exp(-r2 / (0.00012 + 0.0004 * lum)) + 0.3 * exp(-r2 / 0.0028));
    }
    // 弓形震波：噴流的頭
    float bow = (ax - head + 0.05 + 2.6 * y * y) / 0.035;
    float shock = exp(-bow * bow) * exp(-u * u * 0.22) * exp(-t * 3.2) * step(base, ax);
    float halo = exp(-abs(u) * 1.25) * 0.13;
    float punch = min(u_dyn1[3].y, 1.3);
    // 越遠越稀薄，到視窗角落之前就散開
    float thin = 1.0 - 0.75 * smoothstep(0.7, 1.55, along);
    float side = near ? 1.0 : 0.72;
    float fade = side * min(power, 1.5) * smoothstep(1.0, 0.86, ndc.x) * smoothstep(1.0, 0.78, ndc.y);
    float cool = smoothstep(0.1, 1.5, along);
    float3 warm = mix(u_hot.rgb, float3(1.0), 0.55 * u_hot.w);
    float3 rgb = warm * (spine * (1.35 + 0.5 * punch) * thin) * body;
    rgb += mix(u_hot.rgb, u_mid.rgb, 0.35 + 0.5 * cool) * helix * 1.35 * thin * body;
    rgb += mix(u_mid.rgb, u_cool.rgb, 0.3 + 0.6 * cool) * (sheath * (0.7 + 0.4 * punch) + halo) * body;
    rgb += warm * (knots * (1.5 + 0.9 * punch) * thin * body + shock * 1.3 * env);
    rgb = (1.0 - exp(-rgb * 1.5)) * fade;
    BH_OUTPUT(rgb, 0.0);
    """
}
