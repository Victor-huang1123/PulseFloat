import PulseFloatCore
import SceneKit

/// 粒子球的爆點：超新星。張力把整顆球與塵埃環往內收、核心轉亮；爆點時所有粒子炸成一個橫貫視窗的橢球殼，
/// 聚在殼上的細絲，0.8 秒左右幾乎停住，再沿著旋臂被拉回球面。
///
/// 位置完全由 `age` 算出來（粒子在頂點著色器、氣體殼層在 `ParticleSphereShell`，兩者用同一個細絲函式），所以一定會落地。
struct ParticleSphereNova: Equatable {
    /// 低通後的張力；爆點那一幀交棒給 `held`。
    private(set) var pull: Float = 0
    private(set) var held: Float = 0
    private(set) var age: Float = 0
    private(set) var strength: Float = 0
    private(set) var seed: Float = 0

    mutating func advance(_ beat: BeatField, effects: Float) {
        if beat.dropHit != nil {
            held = max(pull, 0.3)
            pull = 0
        }
        strength = beat.drop.strength * (0.5 + 0.5 * effects)
        // 大場面演完之前不理會新的張力，結束時才不會跳
        pull = approach(pull, strength > 0 ? 0 : beat.tension, dt: beat.dt, attack: 0.22, release: 0.5, snap: 4e-3)
        // 爆點那一幀殼層就已經離開核心
        age = strength > 0 ? beat.drop.age + 0.03 : 0
        seed = strength > 0 ? beat.drop.seed : 0
        if strength == 0 { held = 0 }
    }

    var isSettled: Bool { strength == 0 && pull == 0 }

    /// 球收緊的程度：張力時慢慢上升，爆點後很快鬆開。
    var squeeze: Float { max(pull, held * expf(-7 * age)) * (age > 1.5 ? max(0, 1 - (age - 1.5) * 2) : 1) }

    var packed: SIMD4<Float> { SIMD4(age, strength, squeeze, seed) }
}

extension ParticleSphereShader {
    /// 細絲：兩個低頻的波動場的零值線在球面上交織成網。回傳 (梯度, 值)；|值|/|梯度| 是到最近一條細絲的角距離。
    static let nova = """
    #ifndef PS_NOVA
    #define PS_NOVA
    inline float4 ps_filament(float3 d, float seed) {
        float s = seed * 6.2831853;
        float3 e = d + 0.12 * sin(d.yzx * 7.0 + float3(s, 2.0 * s, 1.0 - s)) + 0.05 * sin(d.zxy * 17.0 - s);
        float3 k0 = float3(6.3, 3.4, -4.6);
        float3 k1 = float3(-3.5, 8.1, 3.3);
        float3 k2 = float3(4.7, -5.6, 7.4);
        float a = dot(e, k0) + s;
        float b = dot(e, k1) - 2.0 * s;
        float c = dot(e, k2) + 3.0 * s;
        float3 g = k0 * cos(a) + k1 * cos(b) + k2 * cos(c);
        return float4(g - d * dot(g, d), sin(a) + sin(b) + sin(c));
    }
    // 殼層目前的大小 0...1：衝出去、約 0.8 秒時幾乎停住。
    inline float ps_reach(float t) { return (1.0 - exp(-max(t, 0.0) * 5.2)) * (0.94 + 0.06 * smoothstep(0.5, 2.0, t)); }
    // 殼層的三個半軸（視空間）：填滿視窗，不管長寬比
    inline float3 ps_axes(float dist, float4x4 proj, float strength) {
        float2 view = dist / float2(proj[0][0], proj[1][1]);
        return float3(view.x * 0.86, view.y * 0.79, view.y * 0.85) * min(1.05, 0.72 + 0.28 * strength);
    }
    // 殼層整片慢慢轉動：停住的時候仍然活著
    inline float ps_twirl(float t) { return 0.24 * t; }
    // 薄殼在平面上的投影：視線路徑在邊緣最長，所以是一圈發亮的輪廓、中央幾乎透明、外面一點餘暈。
    inline float ps_limb(float rho, float width) {
        float inside = clamp(width / sqrt(max(1.0 - rho * rho, 0.0) + width * 0.07) - width * 0.8, 0.0, 1.35);
        float body = 1.0 - smoothstep(0.985, 1.01, rho);
        return body * inside + (1.0 - body) * 0.7 * exp(-max(rho - 1.0, 0.0) * 24.0);
    }
    #endif

    """

    /// 氣體殼層：視空間的矩形，涵蓋整個視窗；平常所有頂點收成一點，不畫任何像素（圖層留著，第一次爆點才不會因為編譯而停頓）。
    static let shellGeometry = nova + """
    #pragma arguments
    float4 u_nova;
    float4x4 u_glow;
    float4 u_core;
    #pragma varyings
    float4 v_pos;
    float2 v_edge;
    #pragma body
    float4 center = scn_node.modelViewTransform * float4(0.0, 0.0, 0.0, 1.0);
    float2 view = -center.z / float2(scn_frame.projectionTransform[0][0], scn_frame.projectionTransform[1][1]);
    float2 corner = _geometry.position.xy;
    float3 axes = ps_axes(-center.z, scn_frame.projectionTransform, u_nova.y);
    float open = u_nova.y > 0.0 ? 1.0 : 0.0;
    out.v_edge = corner;
    out.v_pos = float4(corner * view / axes.xy, corner * view / max(view.y, 1e-3));
    _geometry.position = scn_node.inverseModelViewTransform * float4(center.xyz + float3(corner * view, 0.0) * open, 1.0);
    """

    static let shellFragment = nova + """
    #pragma arguments
    float4 u_nova;
    float4x4 u_glow;
    float4 u_core;
    #pragma varyings
    float4 v_pos;
    float2 v_edge;
    #pragma body
    float t = u_nova.x;
    float seed = u_nova.w;
    float power = min(u_nova.y, 1.5);
    float punch = u_core.x;
    if (power <= 0.0) { discard_fragment(); }
    float2 q = in.v_pos.xy / max(ps_reach(t), 0.02);
    float turn = ps_twirl(t);
    q = float2(q.x * cos(turn) + q.y * sin(turn), q.y * cos(turn) - q.x * sin(turn));
    float2 p = in.v_pos.zw;
    float ang = atan2(q.y, q.x);
    // 殼層邊緣的皺褶（不穩定性長出來的指狀突起）
    float wrinkle = 0.03 * sin(ang * 4.0 + seed * 9.0) + 0.02 * sin(ang * 9.0 - seed * 17.0) + 0.008 * sin(ang * 23.0 + seed * 31.0);
    float rho = length(q) * (1.0 + wrinkle * smoothstep(0.1, 0.5, t));
    float gas = smoothstep(0.0, 0.08, t) * (1.0 - smoothstep(0.95, 1.95, t));
    float z2 = max(1.0 - rho * rho, 0.0);
    float body = 1.0 - smoothstep(0.985, 1.01, rho);
    float limb = ps_limb(rho, 0.15);
    float strands = 0.0;
    float veil = 0.0;
    if (rho < 1.0) {
        for (int i = 0; i < 2; i++) {
            float3 d = float3(q, sqrt(z2) * (i == 0 ? 1.0 : -1.0));
            d = normalize(d);
            float4 f = ps_filament(d, seed);
            float dist = abs(f.w) / max(length(f.xyz), 1.6);
            float patch = 0.35 + 0.65 * smoothstep(-0.6, 0.7, sin(dot(d, float3(5.0, 7.0, 3.0)) + seed * 20.0) + 0.5 * sin(dot(d, float3(-9.0, 4.0, 8.0))));
            float weight = (i == 0 ? 1.0 : 0.45) * patch;
            strands += weight * exp(-dist * dist * 5200.0);
            veil += weight * exp(-dist * dist * 260.0);
        }
    }
    float grow = smoothstep(0.08, 0.4, t);
    float beat = 1.0 + 0.5 * punch;
    float tone = clamp(0.5 + 0.42 * in.v_pos.y, 0.0, 1.0);
    float3 g = tone < 0.5 ? mix(u_glow[0].xyz, u_glow[1].xyz, tone * 2.0) : mix(u_glow[1].xyz, u_glow[2].xyz, tone * 2.0 - 1.0);
    float3 hot = u_glow[3].xyz;
    // 從核心射出去的光芒：兩層角度方向的細紋，長短不一；剛炸開時最亮，之後留下淡淡的纖維
    float2 fan = float2(ang * 17.0 + 2.5 * sin(ang * 5.0 + seed * 11.0) + seed * 40.0, ang * 43.0 + 3.0 * sin(ang * 8.0 - seed * 7.0));
    float2 fib = 0.5 + 0.5 * sin(fan);
    float len = 0.62 + 0.38 * sin(ang * 13.0 + seed * 23.0) * sin(ang * 7.0 - seed * 5.0);
    float ray = (fib.x * fib.x * 0.6 + fib.y * fib.y * fib.y * 0.7) * body * smoothstep(0.03, 0.25, rho) * smoothstep(len + 0.35, len - 0.25, rho);
    ray *= 0.6 + 1.0 * exp(-t * 3.0);
    float3 other = mix(u_glow[2].xyz, u_glow[0].xyz, tone);
    float swap = 0.5 + 0.5 * sin(q.x * 3.7 + 2.0 * sin(q.y * 4.0 + seed * 8.0));
    float3 rgb = mix(mix(g, other, 0.6 * swap), hot, 0.1) * strands * 0.75 * grow * beat;
    rgb += mix(g, other, 0.7 * swap) * (veil * 0.3 * grow + ray * 0.75) * beat;
    // 核心照亮殼層內部的氣體
    rgb += g * 0.5 * exp(-rho * 3.6) * body * grow * beat;
    rgb += mix(g, hot, 0.22 * limb + 0.5 * exp(-t * 4.0)) * limb * (1.25 + 0.7 * exp(-t * 5.0)) * beat;
    rgb *= gas;
    // 核心：前幾幀的強光與橫向光芒，之後留下一顆跟著大鼓閃的脈衝星
    float r = length(p);
    float flash = exp(-t * 11.0);
    float star = (1.0 - smoothstep(1.4, 2.2, t));
    float spikes = pow(abs(cos(ang * 3.0 + seed * 6.0)), 40.0) * exp(-r * 3.2) * 0.55;
    float streak = exp(-abs(p.y) * (30.0 + 40.0 * (1.0 - flash))) * exp(-abs(p.x) * 1.3);
    rgb += mix(hot, float3(1.0), 0.5) * (exp(-r * r * 9.0) * 1.7 + spikes + streak * 1.1) * flash;
    rgb += mix(g, hot, 0.55) * star * (1.0 - flash) * (1.5 + 1.0 * punch) * (exp(-r * 9.0) + 0.6 * streak);
    float2 ndc = abs(in.v_edge);
    rgb = (1.0 - exp(-rgb * 1.6)) * min(power, 1.0) * smoothstep(1.0, 0.86, ndc.x) * smoothstep(1.0, 0.84, ndc.y);
    _output.color = float4(rgb, clamp(max(rgb.r, max(rgb.g, rgb.b)), 0.0, 1.0));
    """
}

/// 氣體殼層的節點：只有一個四邊形，畫在粒子後面。
@MainActor
final class ParticleSphereShell {
    let node = SCNNode()
    private let material = SCNMaterial()

    init() {
        let plane = SCNPlane(width: 2, height: 2)
        material.lightingModel = .constant
        material.blendMode = .alpha
        material.transparencyMode = .singleLayer
        material.transparency = 0.999
        material.writesToDepthBuffer = false
        material.readsFromDepthBuffer = false
        material.isDoubleSided = true
        material.shaderModifiers = [.geometry: ParticleSphereShader.shellGeometry, .fragment: ParticleSphereShader.shellFragment]
        plane.firstMaterial = material
        plane.boundingBox = (SCNVector3(-5, -5, -5), SCNVector3(5, 5, 5))
        node.geometry = plane
        node.castsShadow = false
        node.renderingOrder = 9
    }

    func setColors(_ glow: SCNMatrix4) { material.setValue(NSValue(scnMatrix4: glow), forKey: "u_glow") }

    func update(_ nova: ParticleSphereNova, punch: Float) {
        let n = nova.packed
        material.setValue(NSValue(scnVector4: SCNVector4(CGFloat(n.x), CGFloat(n.y), CGFloat(n.z), CGFloat(n.w))), forKey: "u_nova")
        material.setValue(NSValue(scnVector4: SCNVector4(CGFloat(min(1.3, punch)), 0, 0, 0)), forKey: "u_core")
    }
}
