import PulseFloatCore
import SceneKit

/// 地形的爆點：張力把大地壓平、線條由遠而近暗下去；爆點時地平線升起一道巨浪往觀看者捲來（約 0.9 秒），
/// 浪走過的地方站起一座全新的山脈，之後慢慢沉回即時的地形。
///
/// 高度與光全部在頂點著色器由 `age` 算出來（`TerrainShaders.drop`），所以一定會落地。
struct TerrainDrop: Equatable {
    /// 低通後的張力；爆點那一幀交棒給 `held`（浪還沒到的地方維持壓平）。
    private(set) var pull: Float = 0
    private(set) var held: Float = 0
    private(set) var age: Float = 0
    private(set) var strength: Float = 0
    private(set) var seed: Float = 0
    /// 張力時細小漣漪的相位（跟著音訊時鐘）。
    private var hum: Float = 0

    mutating func advance(_ beat: BeatField, effects: Float) {
        if beat.dropHit != nil {
            held = max(pull, 0.6)
            pull = 0
        }
        strength = beat.drop.strength * (0.55 + 0.45 * effects)
        age = strength > 0 ? beat.drop.age : 0
        seed = strength > 0 ? beat.drop.seed : 0
        // 大場面演完之前不理會新的張力，結束時才不會跳
        pull = approach(pull, strength > 0 ? 0 : beat.tension, dt: beat.dt, attack: 0.25, release: 0.5, snap: 4e-3)
        if strength == 0 { held = 0 }
        hum = pull > 0 ? Float(beat.angle(5)) : 0
    }

    var isSettled: Bool { strength == 0 && pull == 0 }

    /// 參數列的第五個 texel：(爆點後秒數或漣漪相位, 強度, 壓平, 種子)；平常全部是 0。
    var packed: SIMD4<Float> { SIMD4(strength > 0 ? age : hum, strength, strength > 0 ? held : pull, seed) }
}

extension TerrainShaders {
    /// 爆點的地景。q = 深度 0...1（0 前緣、1 地平線），高度以 `height` 為單位計算。
    static let drop = """
    #ifndef TR_DROP
    #define TR_DROP
    float tr_hash(float2 p) {
        p = fract(p * float2(0.1031, 0.1130));
        p += dot(p, p.yx + 33.33);
        return fract((p.x + p.y) * p.x * 57.31);
    }
    float tr_noise(float2 x) {
        float2 i = floor(x);
        float2 f = x - i;
        f = f * f * (3.0 - 2.0 * f);
        return mix(mix(tr_hash(i), tr_hash(i + float2(1.0, 0.0)), f.x),
                   mix(tr_hash(i + float2(0.0, 1.0)), tr_hash(i + float2(1.0, 1.0)), f.x), f.y);
    }
    // 山脈：折起來的噪聲（稜線），高處的細節比較多，谷地平緩
    float tr_range(float2 p, float seed) {
        p += float2(seed * 71.0, seed * 37.0);
        float sum = 0.0;
        float amp = 0.62;
        float weight = 1.0;
        for (int i = 0; i < 4; i++) {
            float r = 1.0 - abs(2.0 * tr_noise(p) - 1.0);
            r *= r;
            sum += amp * r * weight;
            weight = saturate(r * 1.5);
            amp *= 0.48;
            p = float2(p.x * 1.62 - p.y * 1.24, p.x * 1.24 + p.y * 1.62);
        }
        return sum;
    }
    // 浪頭目前的深度：先在地平線站起來，再越來越快地撲過來；中央領先，每次偏向不同的一側
    float tr_front(float u, float4 S) {
        float c = u - 0.5;
        float lean = S.w < 0.5 ? 0.16 : -0.16;
        return 0.84 - 1.12 * pow(S.x / 0.92, 1.6) + 0.42 * c * c + lean * c + 0.022 * sin(u * 23.0 + S.w * 40.0);
    }
    // 浪頭的高度（以 height 為單位）：近處較低，不會把整個畫面蓋住
    float tr_swell(float u, float q, float4 S) {
        return smoothstep(-0.12, 0.2, S.x) * mix(0.38, 0.62, smoothstep(0.0, 0.6, q))
             * (0.68 + 0.6 * tr_noise(float2(u * 5.0 + S.w * 50.0, S.x * 1.4)));
    }
    struct TerrainScene {
        float height;   // 新的高度（世界單位）
        float crest;    // 浪頭的光 0...1.5
        float dim;      // 線條暗下去的程度 0...1
        float curl;     // 浪頭往前撲的位移 0...1
    };
    // h：平常的高度。S = 參數列的第五個 texel（見 TerrainDrop.packed）
    TerrainScene tr_scene(float h, float u, float q, float4 S, float height, float edge) {
        TerrainScene o;
        o.height = h;
        o.crest = 0.0;
        o.dim = 0.0;
        o.curl = 0.0;
        float side = edge > 0.0 ? smoothstep(0.0, edge * 2.5, u) * smoothstep(1.0, 1.0 - edge * 2.5, u) : 1.0;
        if (S.y <= 0.0) {
            // 張力：大地壓平，剩下隨音樂輕輕起伏的漣漪；線條由地平線往前緣暗下去
            float rings = sin(length(float2((u - 0.5) * 1.6, q)) * 46.0 - S.x);
            o.height = h * (1.0 - 0.86 * S.z) + S.z * height * (0.012 + 0.06 * h / height) * rings * side * smoothstep(1.0, 0.6, q);
            o.dim = S.z * smoothstep(0.98 - 0.95 * S.z, 1.25 - 0.75 * S.z, q);
            return o;
        }
        float t = S.x;
        float x = q - tr_front(u, S);
        float land = 1.0 - smoothstep(1.2, 2.3, t);
        float power = min(S.y, 1.4);
        float rise = smoothstep(-0.12, 0.2, t);
        // 浪的剖面：前面陡、後面長；撲到眼前時略低，不會把整個畫面蓋住
        float w = x < 0.0 ? 0.075 : 0.15;
        float body = exp(-x * x / (w * w));
        float swell = tr_swell(u, q, S);
        float trough = exp(-(x + 0.17) * (x + 0.17) / 0.012);
        // 浪後面的山：跟著即時頻譜高低，前緣留一片低地
        float behind = smoothstep(0.1, 0.4, x) * land;
        float peaks = tr_range(float2((u - 0.5) * 5.6 * (1.0 + 0.8 * q), q * 5.4), S.w);
        peaks = (0.10 + 1.0 * peaks) * (0.66 + 0.6 * saturate(h / height)) * mix(0.32, 1.0, smoothstep(0.02, 0.42, q));
        float flat = S.z * 0.86 * (1.0 - smoothstep(-0.05, 0.1, x)) * land;
        float base = mix(h * (1.0 - flat), peaks * height * min(power, 1.15) + 0.22 * h, behind);
        o.height = base + side * height * power * (swell * body - 0.10 * trough * rise * smoothstep(0.05, 0.25, q));
        o.height = mix(h, o.height, side);
        // 光從浪頂透下來：最高處一道亮邊，往浪腹漸暗；背面很快收掉
        float lip = pow(body, 30.0) * (0.45 + 0.75 * tr_noise(float2(u * 46.0 + S.w * 9.0, t * 7.0)));
        float shine = x < 0.0 ? 0.62 * body * body + 0.6 * lip : 1.22 * exp(-x * 22.0);
        o.crest = side * min(1.0, 0.7 + 3.0 * t) * min(power, 1.05) * shine;
        o.dim = flat * smoothstep(0.1, 0.5, q) * 0.8;
        o.curl = side * rise * body * body;
        return o;
    }
    #endif

    """

    /// 浪花：從浪頭甩出來的水珠，拋物線往觀看者落下。position = (橫向位置 0...1, 出發時間, 亂數)、texcoord = 角落。
    /// 平常所有頂點收成一點，不畫任何像素。
    static let sprayGeometry = drop + """
    #pragma arguments
    float4 u_stage;
    float4 u_dims;
    float4 u_edge;
    #pragma varyings
    float4 v_spray;
    #pragma body
    float3 seed = _geometry.position.xyz;
    float2 corner = _geometry.texcoords[0] * 2.0 - 1.0;
    float age = u_stage.x - seed.y;
    float life = 0.38 + 0.3 * seed.z;
    float alive = u_stage.y > 0.0 && age > 0.0 && age < life ? 1.0 : 0.0;
    float4 launch = float4(seed.y, u_stage.yzw);
    float q = tr_front(seed.x, launch);
    if (q > 0.86 || q < 0.0) { alive = 0.0; }
    float spin = fract(seed.z * 17.3);
    float up = 0.8 + 1.5 * spin * spin;
    float3 start = float3((seed.x - 0.5) * u_dims.x * (1.0 + u_edge.z * q),
                          tr_swell(seed.x, q, launch) * min(u_stage.y, 1.4) * u_dims.z, u_dims.w - q * u_dims.y);
    float3 speed = float3((fract(seed.z * 41.7) - 0.5) * 0.7, up, 1.5 + 0.9 * fract(seed.z * 29.1)) * u_dims.z;
    float3 p = start + speed * age;
    p.y -= 1.9 * u_dims.z * age * age;
    float3 now = speed - float3(0.0, 3.8 * u_dims.z * age, 0.0);
    float4 view = scn_node.modelViewTransform * float4(p, 1.0);
    float2 way = (scn_node.modelViewTransform * float4(now, 0.0)).xy;
    way = length(way) > 1.0e-4 ? normalize(way) : float2(0.0, 1.0);
    float pixel = -view.z * scn_frame.inverseResolution.y * 2.0 / scn_frame.projectionTransform[1][1];
    float size = max((0.007 + 0.017 * seed.z * seed.z) * u_dims.z / 1.05, 0.9 * pixel) * alive;
    view.xy += way * corner.y * size * 2.6 + float2(-way.y, way.x) * corner.x * size;
    _geometry.position = scn_node.inverseModelViewTransform * view;
    float4 clip = scn_frame.projectionTransform * view;
    float2 ndc = abs(clip.xy / max(clip.w, 1e-3));
    float fade = alive * (1.0 - age / life) * smoothstep(1.0, 0.88, ndc.x) * smoothstep(1.0, 0.84, ndc.y);
    out.v_spray = float4(corner, fade * min(u_stage.y, 1.0), seed.z);
    """

    static let sprayFragment = """
    #pragma arguments
    float4 u_beatCol;
    #pragma varyings
    float4 v_spray;
    #pragma transparent
    #pragma body
    float r2 = dot(in.v_spray.xy, in.v_spray.xy);
    float a = saturate(1.0 - r2) * in.v_spray.z;
    a = sqrt(a) * a;
    float3 c = mix(u_beatCol.rgb, float3(1.0), 0.5 * exp(-r2 * 3.0));
    _output.color = float4(c * a, a);
    """
}

/// 浪花的節點（一次繪製、固定的幾何）。
@MainActor
final class TerrainSpray {
    let node = SCNNode()
    private let material = SCNMaterial()

    init() {
        material.lightingModel = .constant
        material.blendMode = .alpha
        material.transparencyMode = .singleLayer
        material.transparency = 0.999
        material.writesToDepthBuffer = false
        material.isDoubleSided = true
        material.shaderModifiers = [.geometry: TerrainShaders.sprayGeometry, .fragment: TerrainShaders.sprayFragment]
        node.geometry = Self.mesh(count: 900)
        node.geometry?.firstMaterial = material
        node.castsShadow = false
        node.renderingOrder = 5
    }

    func set(_ key: String, _ v: SIMD4<Float>) {
        material.setValue(NSValue(scnVector4: SCNVector4(CGFloat(v.x), CGFloat(v.y), CGFloat(v.z), CGFloat(v.w))), forKey: key)
    }

    private static func mesh(count: Int) -> SCNGeometry {
        var seeds: [SCNVector3] = [], corners: [CGPoint] = [], indices: [UInt32] = []
        var i = 0
        while i < count {
            // 三個互質的無理數倍：分佈均勻、決定性
            func part(_ k: Double) -> CGFloat { CGFloat((Double(i) * k + 0.37).truncatingRemainder(dividingBy: 1)) }
            let seed = SCNVector3(0.05 + 0.9 * part(0.618_033_988_7), 0.02 + 0.74 * part(0.754_877_666_2), part(0.569_840_290_9))
            let base = UInt32(i * 4)
            for corner in [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)] {
                seeds.append(seed)
                corners.append(corner)
            }
            indices.append(contentsOf: [base, base + 1, base + 2, base, base + 2, base + 3])
            i += 1
        }
        let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: seeds), SCNGeometrySource(textureCoordinates: corners)],
                                   elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
        geometry.boundingBox = (SCNVector3(-5, -2, -5), SCNVector3(5, 3, 5))
        return geometry
    }
}
