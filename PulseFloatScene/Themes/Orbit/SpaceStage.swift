import Metal
import PulseFloatCore
import simd

/// 「軌道」與「星圖」的顏色。同一組像素在深色桌布上是光、在淺色桌布上是顏料，所以色相都整理成飽和、最亮通道接近 1 的版本，
/// 疊上去時 alpha 跟著最亮通道走；中性配色沒有色相可用，由 `neutral` 告訴 shader 多蓋一點桌布。
struct SpaceInk {
    /// 雲氣、光暈、光束（配色低／中／高）。
    let tint: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)
    /// 星體、細線（更純，在紙上是墨水）。
    let line: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)
    /// 小字：亮度落在深色與淺色桌布的中間，兩邊的對比都有 3:1 以上。
    let text: SIMD3<Float>
    /// 行星夜面：很深但仍有色相，淺色桌布上才不會是一塊黑。
    let deep: SIMD3<Float>
    /// 單色、石墨、實驗室米白為 1，其他為 0。
    let neutral: Float

    init(_ id: PaletteID) {
        let gray = id == .mono || id == .graphite || id == .lab
        var colors = Palette(id).simd
        // 很淡的低端幾乎沒有自己的色相，加濃前先借一點中間色（否則抹茶會變成螢光黃綠）。
        let faint = 1 - min(1, (colors.0.max() - colors.0.min()) / 0.4)
        if !gray { colors.0 = simd_mix(colors.0, colors.1, SIMD3(repeating: 0.5 * faint)) }
        func rich(_ color: SIMD3<Float>, _ saturation: Float, _ light: Float) -> SIMD3<Float> {
            brightened(gray ? color : saturated(color, floor: saturation), floor: light)
        }
        tint = (rich(colors.0, 0.42, 0.62), rich(colors.1, 0.60, 0.62), rich(colors.2, 0.66, 0.62))
        line = (rich(colors.0, 0.84, 0.5), rich(colors.1, 0.86, 0.5), rich(colors.2, 0.86, 0.5))
        neutral = gray ? 1 : 0
        text = Self.balanced(line.1, luminance: 0.23)
        let night = simd_mix(line.1, line.2, SIMD3(repeating: 0.5))
        deep = night / max(night.max(), 0.01) * (gray ? 0.17 : 0.27)
    }

    /// 保留色相，把相對亮度調到指定值。
    private static func balanced(_ color: SIMD3<Float>, luminance: Float) -> SIMD3<Float> {
        func linear(_ c: Float) -> Float { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        func encoded(_ c: Float) -> Float { c <= 0.003_130_8 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055 }
        let light = SIMD3(linear(color.x), linear(color.y), linear(color.z))
        let now = simd_dot(light, SIMD3(0.2126, 0.7152, 0.0722))
        // 太暗的往白色加，太亮的等比例壓暗。
        let made = now > luminance ? light * (luminance / now) : light + (SIMD3(repeating: 1) - light) * ((luminance - now) / max(1 - now, 0.01))
        return SIMD3(encoded(made.x), encoded(made.y), encoded(made.z))
    }
}

/// 「軌道」與「星圖」的 shader 共用的小工具；兩份原始碼都把它接在最前面。
enum SpaceShaders {
    static let common = """
    inline float bell(float x) { return exp(-x * x); }
    inline float4 over(float4 dst, float4 src) { return src + dst * (1 - saturate(src.a)); }

    // 顏料：alpha 等於最亮通道，深色桌布上是光、淺色桌布上是透明水彩。gray 為 1 的中性配色沒有色相，壓暗一點並多蓋一點桌布。
    inline float4 pigment(float3 hue, float amount, float gray) {
        float m = saturate(amount);
        return float4(hue * m * (1 - 0.14 * gray), saturate(m * (1 + 0.42 * gray)));
    }

    """
}

/// 「軌道」與「星圖」共用的電影感輸出：場景先畫進 HDR 貼圖（premultiplied、亮度可以超過 1），
/// 取亮部做 bloom，再一次完成光暈、文字層、高光壓縮、視窗邊緣淡出與抖色。
/// 貼圖只在尺寸或畫質改變時重建。只在主執行緒使用。
@MainActor
final class SpaceStage {
    /// 與 MSL 的 `SpaceGrade` 相同。
    struct Grade: BitwiseCopyable {
        /// 光暈強度、光暈自帶的 alpha 比例、左右邊緣淡出（pt）、上下邊緣淡出（pt）。
        var light: SIMD4<Float>
        /// 寬、高（pt）、文字層透明度、開始過曝成白色的亮度。
        var frame: SIMD4<Float>
    }

    private let context: GPUContext
    private let glow: GlowPass
    private var bright: (any MTLTexture)?
    /// 場景貼圖（rgba16Float、premultiplied）；`prepare` 成功後才有。
    private(set) var scene: (any MTLTexture)?
    /// 場景貼圖每 pt 的像素數（低畫質時比輸出小）。
    private(set) var scale: Float = 2

    init(context: GPUContext) {
        self.context = context
        glow = GlowPass(context: context)
    }

    /// 準備好這一幀的場景貼圖；resolution 是相對輸出的解析度倍率。
    func prepare(_ pass: GPUPass, resolution: Float) -> (any MTLTexture)? {
        let width = max(1, Int((Float(pass.width) * resolution).rounded())), height = max(1, Int((Float(pass.height) * resolution).rounded()))
        scale = pass.scale * Float(width) / Float(max(1, pass.width))
        if scene?.width != width || scene?.height != height {
            scene = context.texture(width: width, height: height, format: .rgba16Float, label: "space scene")
            bright = context.texture(width: max(1, width / 2), height: max(1, height / 2), format: .rgba16Float, label: "space bright")
        }
        return scene
    }

    /// 把場景加上光暈與文字，輸出到 `pass.target`。threshold 以上的亮度才會發光。
    func finish(_ pass: GPUPass, grade: Grade, levels: Int, spread: Float, threshold: Float, labels: (any MTLTexture)?) {
        guard let scene, let bright else { return }
        pass.fullscreen(context.renderPipeline(Self.source, fragment: "space_bright", format: .rgba16Float), to: bright, label: "space bright") {
            $0.setFragmentTexture(scene, index: 0)
            $0.setUniforms(SIMD4<Float>(threshold, 0, 0, 0), index: 0, vertex: false)
        }
        let halo = glow.blur(bright, commandBuffer: pass.commandBuffer, levels: levels, spread: spread) ?? bright
        var grade = grade
        if labels == nil { grade.frame.z = 0 }
        pass.fullscreen(context.renderPipeline(Self.source, fragment: "space_grade"), label: "space grade") {
            $0.setFragmentTexture(scene, index: 0)
            $0.setFragmentTexture(halo, index: 1)
            $0.setFragmentTexture(labels ?? scene, index: 2)
            $0.setUniforms(grade, index: 0, vertex: false)
        }
    }

    private static let source = GPUShader("""
    struct SpaceGrade { float4 light, frame; };

    fragment float4 space_bright(FullscreenOut in [[stage_in]], texture2d<float> scene [[texture(0)]], constant float4 &p [[buffer(0)]]) {
        float3 c = max(scene.sample(linearClamp, in.uv).rgb, 0.0);
        float m = max(c.r, max(c.g, c.b));
        return float4(min(c, 6.0) * smoothstep(p.x, p.x + 0.6, m), 0);
    }

    // 高光壓縮：0.9 以上平滑逼近 1。
    inline float knee(float m) { return m <= 0.9 ? m : 1.0 - 0.1 * exp(-(m - 0.9) / 0.1); }

    fragment float4 space_grade(FullscreenOut in [[stage_in]], texture2d<float> scene [[texture(0)]], texture2d<float> halo [[texture(1)]],
                                texture2d<float> labels [[texture(2)]], constant SpaceGrade &g [[buffer(0)]]) {
        float2 size = g.frame.xy, p = in.uv * size;
        float4 c = max(scene.sample(linearClamp, in.uv), 0.0);
        float3 h = 1.0 - exp(-halo.sample(linearClamp, in.uv).rgb * g.light.x);
        // 已經很亮的地方少加一點光暈，亮部才留得住顏色。
        float3 rgb = c.rgb + h * (1.0 - 0.45 * saturate(max(c.r, max(c.g, c.b))));
        float a = 1.0 - (1.0 - saturate(c.a)) * (1.0 - saturate(max(h.r, max(h.g, h.b)) * g.light.y));
        // 光暈疊在半透明的東西上時最亮通道可能超過 alpha，在淺色桌布上會洗成白色；alpha 補到一樣高就仍是有色的光。
        float m = max(rgb.r, max(rgb.g, rgb.b));
        a = max(a, min(1.0, m));
        // 顏色與發光處的 alpha 一起壓縮，超過 white 才慢慢過曝成白色；
        // 否則亮度剛到頂的地方最深、裡面又變淡，在淺色桌布上會描出一圈輪廓。
        float top = knee(m);
        rgb = mix(rgb * (top / max(m, 1e-4)), float3(top), saturate((m - g.frame.w) * 0.28));
        a = mix(a, max(knee(a), top), smoothstep(a - 0.1, a, m));
        if (g.frame.z > 0) {
            float4 t = labels.sample(linearZero, in.uv) * g.frame.z;
            rgb = t.rgb + rgb * (1 - t.a);
            a = t.a + a * (1 - t.a);
        }
        // 視窗四邊與 14 pt 圓角內側柔和淡出，看不出視窗的矩形。
        float2 e = min(p, size - p);
        float corner = -sdBox(p - size * 0.5, size * 0.5, min(14.0, min(size.x, size.y) * 0.5));
        float mask = smoothstep(0.0, g.light.z, e.x) * smoothstep(0.0, g.light.w, e.y) * smoothstep(0.0, g.light.w, corner);
        float4 o = float4(rgb, a) * mask;
        float n = (hash21(in.position.xy) + hash21(in.position.xy + 71.7) - 1.0) / 255.0;
        return max(o + n * step(0.002, max(o.a, max(o.r, max(o.g, o.b)))), 0.0);
    }
    """)
}
