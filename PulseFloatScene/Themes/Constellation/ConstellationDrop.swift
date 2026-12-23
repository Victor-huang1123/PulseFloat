import Metal
import PulseFloatCore
import simd

/// 「星圖」的爆點：張力時星星往中央聚成一個慢慢轉動的星團、連線一條條熄掉；爆點時星星衝到新的位置，
/// 排成橫跨整個視窗的星座（天鵝、鯨魚、飛馬、龍輪流），線條沿著輪廓畫出來、雲氣填滿身體，停一下、動一下，再散回原來的星空。
/// 位置都由 `drop.age` 與濾過的張力直接算出；圖形的緩衝區與剪影只在需要時存在。
struct ConstellationDrop {
    private(set) var tension: Float = 0
    private var burst = BeatPulse()
    /// 這次（或下一次）用哪個圖形；爆點演完才換下一個。
    private(set) var index = 0
    private var turn = 0
    private var started = false
    private var used = false
    private var spin: Float = 0

    var isActive: Bool { tension > 0 || burst.strength > 0 }
    var isAtRest: Bool { !isActive }
    /// 圖形正在畫面上（或正在散開）。
    var isBurst: Bool { burst.strength > 0 }
    var age: Float { burst.age }
    var figure: StarFigure { StarFigure.all[index] }

    mutating func update(_ beat: BeatField) {
        // 張力升起（或沒有預兆的爆點）時決定圖形：依次輪流，每首歌從不同的一個開始。沒有演出來的下次再用。
        if !isActive && (beat.tension > 0 || beat.dropHit != nil) {
            if used { turn += 1 } else if !started { turn = beat.kickCount }
            (started, used) = (true, false)
            index = turn % StarFigure.all.count
        }
        if beat.dropHit != nil { used = true }
        burst = beat.drop
        tension = approach(tension, beat.tension, dt: beat.dt, attack: 0.35, release: isBurst ? 0.10 : 0.50, snap: 4e-3)
        spin = Float(beat.angle(0.4))
    }

    /// 星星、字母與準星讓位給大場面的程度。
    var hush: Float {
        guard isActive else { return 0 }
        let scene = isBurst ? simd_smoothstep(0, 0.12, burst.age) * (1 - simd_smoothstep(1.85, 2.35, burst.age)) : 0
        return max(scene, simd_smoothstep(0.05, 0.5, tension))
    }

    /// 平常的連線：張力越高熄得越多，圖形出現時全部熄掉。
    func linkAlpha(_ seed: Float) -> Float {
        guard isActive else { return 1 }
        let threshold = 0.08 + 0.62 * seed
        let scene = isBurst ? simd_smoothstep(0, 0.10, burst.age) * (1 - simd_smoothstep(1.9, 2.35, burst.age)) : 0
        return (1 - simd_smoothstep(threshold, threshold + 0.18, tension)) * (1 - scene)
    }

    /// 張力：往中央聚成一個慢慢轉動的圓形星團。座標以視窗高度為 1。
    func gathered(_ place: SIMD2<Float>, center: SIMD2<Float>) -> SIMD2<Float> {
        guard tension > 0 else { return place }
        let q = place - center, round = SIMD2(q.x / max(0.1, center.x), q.y / 0.5), far = simd_length(round)
        // 越靠中心越密，外圈轉得慢。
        let turn = spin + 2.4 * tension * tension / (0.5 + far), c = cos(turn), s = sin(turn)
        let packed = round * (0.27 * (0.55 + 0.45 * far)), swirled = SIMD2(packed.x * c - packed.y * s, packed.x * s + packed.y * c)
        return center + q + (swirled - q) * simd_smoothstep(0, 1.02, tension)
    }

    /// 星星在圖形裡的程度：0.35 秒衝到位、略微衝過頭，1.45 秒後先後散開。
    func seated(_ seed: Float, before: Float = 0) -> Float {
        guard isBurst else { return 0 }
        let t = min(1, max(0, (burst.age - before - 0.07 * seed) / 0.36)) - 1
        let arrive = 1 + 2.1 * t * t * t + 1.1 * t * t
        let leave = min(1, max(0, (burst.age - 1.46 - 0.12 * seed) / 0.72))
        return arrive * (1 - leave * leave * leave * (leave * (leave * 6 - 15) + 10))
    }

    /// 主星依序閃亮（由左到右掃過去）的包絡。
    func flare(_ node: StarFigure.Node) -> Float {
        let x = (burst.age - 0.34 - 0.22 * node.place.x / StarFigure.size.x) / 0.10
        return burst.strength * node.magnitude * (x < 0 ? exp(-x * x * 3) : exp(-x * 0.55))
    }

    /// 圖形整體的亮度。
    var glow: Float {
        guard isBurst else { return 0 }
        return (0.55 + 0.45 * burst.strength) * (1 - simd_smoothstep(1.42, 2.02, burst.age))
    }

    /// 圖形的動作：翅膀拍一下、鯨魚擺尾、龍蜿蜒。與 MSL 的 `figure_pose` 相同。
    func posed(_ p: SIMD2<Float>) -> SIMD2<Float> {
        let t = max(0, burst.age - 0.45), beat = 0.5 - 0.5 * cos(t * 5.6)
        switch index {
        case 0: return p + SIMD2(0, 10 * beat * pow(max(0, 54 - p.y) / 52, 1.6))
        case 1: return p + SIMD2(0, 5 * sin(p.x * 0.02 - t * 3.4) * simd_smoothstep(70, 250, p.x))
        case 2:
            let wing = pow(max(0, 56 - p.y) / 54, 1.6) * (1 - simd_smoothstep(150, 185, p.x))
            return p + SIMD2((p.x > 130 ? -5 : 5) * beat * max(0, p.y - 70) / 30, 9 * beat * wing)
        default: return p + SIMD2(0, 4 * sin(p.x * 0.036 + t * 4.2) * (1 - 0.7 * simd_smoothstep(185, 215, p.x)))
        }
    }

    func uniforms(size: SIMD2<Float>, amount: Float) -> FigureUniforms {
        let scale = Self.scale(size)
        return FigureUniforms(place: SIMD4(size.x / 2, size.y / 2, scale.x, scale.y),
                              time: SIMD4(burst.age, glow * (0.82 + 0.18 * amount), tension, Float(index)),
                              look: SIMD4(burst.strength, hush, burst.seed, 0))
    }

    /// 圖形佔視窗寬 93%、高 88%；左右可以比上下多拉長一點。
    static func scale(_ size: SIMD2<Float>) -> SIMD2<Float> {
        let wide = size.x * 0.93 / StarFigure.size.x, tall = size.y * 0.87 / StarFigure.size.y
        return SIMD2(min(wide, tall * 1.14), min(tall, wide * 1.14))
    }
}

/// 與 MSL 的 `FigureUniforms` 相同；平常全是 0。
struct FigureUniforms: BitwiseCopyable {
    /// 圖形中心（pt）、每格幾 pt（x、y）。
    var place = SIMD4<Float>(repeating: 0)
    /// 爆點後秒數、圖形亮度、張力、圖形編號。
    var time = SIMD4<Float>(repeating: 0)
    /// 爆點強度、平常的星圖讓位的程度、種子、保留。
    var look = SIMD4<Float>(repeating: 0)
}

/// 一個圖形的 GPU 資源：線段與剪影。張力升起或爆點時建立，演完釋放。
@MainActor
final class FigureArt {
    let index: Int
    let lines: any MTLBuffer
    let lineCount: Int
    let mask: any MTLTexture

    init?(context: GPUContext, index: Int) {
        let figure = StarFigure.all[index], width = Int(StarFigure.size.x), height = Int(StarFigure.size.y)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = context.uploadStorageMode
        let made = figure.lines.withUnsafeBytes { raw in
            raw.baseAddress.flatMap { context.device.makeBuffer(bytes: $0, length: raw.count, options: .storageModeShared) }
        }
        guard let made, let mask = context.device.makeTexture(descriptor: descriptor) else { return nil }
        figure.silhouette().withUnsafeBytes { raw in
            if let base = raw.baseAddress { mask.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: base, bytesPerRow: width) }
        }
        made.label = "constellation figure"
        mask.label = "constellation silhouette"
        self.index = index
        self.mask = mask
        lines = made
        lineCount = figure.lines.count
    }
}

/// 接在 `ConstellationShaders` 後面的 MSL：同一份 library，第一次爆點不必等編譯。
enum FigureShaders {
    static let source = """

    struct FigureLine { float4 ends, look; };

    // 與 Swift 的 `ConstellationDrop.posed` 相同。
    inline float2 figure_pose(constant StarUniforms &u, float2 p) {
        float t = max(u.figure.time.x - 0.45, 0.0), beat = 0.5 - 0.5 * cos(t * 5.6);
        int kind = int(u.figure.time.w + 0.5);
        if (kind == 0) return p + float2(0, 10 * beat * pow(max(54 - p.y, 0.0) / 52, 1.6));
        if (kind == 1) return p + float2(0, 5 * sin(p.x * 0.02 - t * 3.4) * smoothstep(70.0, 250.0, p.x));
        if (kind == 2) {
            float wing = pow(max(56 - p.y, 0.0) / 54, 1.6) * (1 - smoothstep(150.0, 185.0, p.x));
            return p + float2((p.x > 130 ? -5 : 5) * beat * max(p.y - 70, 0.0) / 30, 9 * beat * wing);
        }
        return p + float2(0, 4 * sin(p.x * 0.036 + t * 4.2) * (1 - 0.7 * smoothstep(185.0, 215.0, p.x)));
    }

    // 身體裡的雲氣：剪影裡的星雲，往內側的邊緣亮起來；由左到右跟著頻譜明暗。
    fragment float4 figure_gas(FullscreenOut in [[stage_in]], constant StarUniforms &u [[buffer(0)]], texture2d<float> mask [[texture(0)]]) {
        float2 size = u.spine.zw, p = in.uv * size;
        float4 w = warp(u, p);
        float2 g = (p - w.xy - u.figure.place.xy) / u.figure.place.zw + float2(130, 52);
        float2 rest = g;
        // 位移平滑而且小，迭代兩次就是反函數。
        for (int k = 0; k < 2; k++) g = rest - (figure_pose(u, g) - g);
        float t = u.figure.time.x, m = mask.sample(linearZero, g / float2(260, 104)).r;
        float fade = u.figure.time.y * smoothstep(0.26, 0.75, t);
        if (m < 0.01 || fade <= 0) return 0;
        float along = g.x / 260, h = g.y / 104;
        float2 at = g * float2(0.028, 0.034) + float2(u.figure.look.z * 20 + t * 0.10, 0);
        float n = clouds(at + 0.8 * gnoise(at * 1.3 + 5.0), 4), wisp = 1 - abs(2 * clouds(at * 2.3 + 40.0, 3) - 0.94);
        float inside = smoothstep(0.35, 0.95, m), rim = m * (1 - m) * 4;
        float lit = loudness(u, along);
        float gas = inside * (0.16 + 0.55 * smoothstep(0.25, 0.85, n) * (0.35 + 0.65 * wisp * wisp)) * (0.85 + 0.55 * lit) + 0.20 * rim * inside;
        float3 hue = palette3(u.audio.color, saturate(along * 0.9 + 0.22 * (n - 0.4) + 0.10 * h));
        return pigment(u, hue, (1 - exp(-gas * 1.15)) * fade);
    }

    struct FigureOut {
        float4 position [[position]];
        float2 at;                    // x 沿線距離、y 離線距離（pt）
        float3 look [[flat]];         // 長度（pt）、粗細、配色位置
        float2 reach;                 // 這一筆裡的進度、波峰
    };
    inline float2 figure_place(constant StarUniforms &u, float2 g) {
        float2 p = u.figure.place.xy + (figure_pose(u, g) - float2(130, 52)) * u.figure.place.zw;
        return p + warp(u, p).xy;
    }
    vertex FigureOut figure_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device FigureLine *lines [[buffer(1)]],
                                   constant StarUniforms &u [[buffer(0)]]) {
        const device FigureLine &l = lines[iid];
        float2 a = figure_place(u, l.ends.xy), b = figure_place(u, l.ends.zw), d = b - a;
        float span = max(length(d), 0.01), wide = (l.look.z > 0.5 ? 5.0 : 1.6) * u.field.x, side = float(vid & 1) * 2 - 1, end = float(vid >> 1);
        float2 dir = d / span;
        float x = mix(-0.12, span + 0.12, end);
        FigureOut out;
        out.position = float4((a + dir * x + float2(-dir.y, dir.x) * side * wide) / u.spine.zw * float2(2, -2) + float2(-1, 1), 0, 1);
        out.at = float2(x, side * wide);
        out.look = float3(span, l.look.z, l.ends.x / 260);
        out.reach = float2(mix(l.look.x, l.look.y, end), 0);
        return out;
    }
    // 線條由兩端往中間（封閉的輪廓是繞一圈會合）畫出來，前端是一點白熱的光。
    fragment float4 figure_fragment(FigureOut in [[stage_in]], constant StarUniforms &u [[buffer(0)]]) {
        float unit = u.field.x, t = u.figure.time.x, main = in.look.y;
        float way = 1 - abs(in.reach.x * 2 - 1), front = (t - mix(0.42, 0.24, main)) / 0.36 * 1.12;
        front = front * front * (3 - 2 * min(front, 1.0));
        float drawn = smoothstep(0.0, 0.03, front - way);
        if (t < 0.2 || drawn <= 0) discard_fragment();
        float d = abs(in.at.y) / unit;
        float tip = main * exp(-max(front - way, 0.0) * 26) * (1 - smoothstep(0.75, 1.0, t));
        // 散開時線條斷成一段段再消失。
        float gone = smoothstep(1.40, 2.0, t), crumble = smoothstep(gone - 0.25, gone + 0.05, 0.05 + 0.9 * hash11(floor(in.reach.x * 60) + 7.0));
        float line = main > 0.5 ? bell(d / 0.48) * 0.78 + 0.10 * bell(d / 2.2) : 0.50 * bell(d / 0.42);
        float light = (line * (1 + 0.8 * u.audio.beat.x * main) + tip * 1.4 * bell(d / 1.1)) * drawn * u.figure.time.y * (gone > 0 ? crumble : 1);
        float3 hue = mix(palette3(u.ink, in.look.z), palette3(u.audio.color, in.look.z), 0.65);
        float4 c = pigment(u, mix(hue, float3(1), 0.14 + 0.20 * in.look.z + 0.6 * saturate(tip)), light);
        return float4(c.rgb * (1 + 1.4 * tip), c.a);
    }
    """
}
