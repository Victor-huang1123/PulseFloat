import Foundation
import Metal
import PulseFloatCore
import simd

/// 極簡點陣：一塊實體 LED 面板。燈有螢光粉餘暉、峰值點下墜；
/// 大鼓從低音那一角送出一圈以像素為單位的漣漪，hi-hat 在高音柱上方灑出單點閃光。
@MainActor
final class LedTheme: GPUTheme {
    private struct Uniforms: BitwiseCopyable {
        /// 寬、高（px）、每 pt 像素數、光暈強度
        var view: SIMD4<Float>
        /// 面板左、上（px）、間距（px）、燈的半寬（px）
        var grid: SIMD4<Float>
        /// 欄、列、圓角（px）、未亮的燈的不透明度
        var cells: SIMD4<Float>
        var color0, color1, color2: SIMD4<Float>
    }

    private struct Layout {
        var columns: Int
        var rows: Int
        var pitch: Float
        var origin: SIMD2<Float>
    }

    private let context: GPUContext
    private let glow: GlowPass
    private let ring: GPURing
    private var emission: (any MTLTexture)?
    private var beat = BeatField()
    private var strikes = StrikeSplitter()
    private var matrix = LedMatrix()
    private var settings = SceneSettings()

    init(context: GPUContext) {
        self.context = context
        glow = GlowPass(context: context)
        ring = GPURing(device: context.device, label: "led cells")
        // 還沒畫過、不知道尺寸之前先用常見視窗（402×155 pt）的格數前進狀態。
        matrix.resize(columns: 51, rows: 18)
    }

    var isAtRest: Bool { beat.isAtRest && matrix.isSettled }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        strikes.update(values: frame.values, beat: beat)
        matrix.update(frame: frame, beat: beat, strikes: strikes, amount: settings.effects.amount)
    }

    /// 間距取整數像素，每顆燈的邊緣才會一樣銳利。
    private static func layout(_ pass: GPUPass) -> Layout {
        let width = Float(pass.width), height = Float(pass.height)
        let wantedRows: Float = pass.isThumbnail ? 8 : 18
        let largest = 11 * pass.scale
        let pitch = max(2, min(largest, height * 0.88 / wantedRows)).rounded()
        let rows = max(1, min(64, Int(height * 0.9 / pitch))), columns = max(1, min(192, Int(width * 0.95 / pitch)))
        let origin = SIMD2(((width - Float(columns) * pitch) / 2).rounded(), ((height - Float(rows) * pitch) / 2).rounded())
        return Layout(columns: columns, rows: rows, pitch: pitch, origin: origin)
    }

    func encode(_ pass: GPUPass) {
        let layout = Self.layout(pass)
        matrix.resize(columns: layout.columns, rows: layout.rows)
        guard let cells = ring.upload(matrix.cells) else { return }
        let palette = luminous(settings.palette, saturation: 0.5, boost: 0.4, light: 0.5)
        let gap = max(1, (layout.pitch * 0.17).rounded())
        let half = (layout.pitch - gap) / 2
        let uniforms = Uniforms(
            view: SIMD4(Float(pass.width), Float(pass.height), pass.scale, 0.55 + 0.35 * settings.effects.amount),
            grid: SIMD4(layout.origin.x, layout.origin.y, layout.pitch, half),
            cells: SIMD4(Float(layout.columns), Float(layout.rows), half * 0.42, pass.isThumbnail ? 0.13 : 0.16),
            color0: SIMD4(palette.0, 1), color1: SIMD4(palette.1, 1), color2: SIMD4(palette.2, 1))

        let light = lightMap(pass, uniforms: uniforms, cells: cells)
        let pipeline = context.renderPipeline(Self.source, fragment: "led_panel", format: pass.target.pixelFormat)
        pass.fullscreen(pipeline, label: "led panel") { encoder in
            encoder.setUniforms(uniforms, index: 0, vertex: false)
            encoder.setFragmentBuffer(cells, offset: 0, index: 1)
            encoder.setFragmentTexture(light, index: 0)
        }
    }

    /// 亮著的燈的光暈；還沒有貼圖時回傳 nil（shader 端由 `is_null_texture` 略過）。
    private func lightMap(_ pass: GPUPass, uniforms: Uniforms, cells: any MTLBuffer) -> (any MTLTexture)? {
        let width = max(1, pass.width / 2), height = max(1, pass.height / 2)
        if emission?.width != width || emission?.height != height {
            emission = context.texture(width: width, height: height, format: .rgba16Float, label: "led emission")
        }
        guard let emission else { return nil }
        let pipeline = context.renderPipeline(Self.source, fragment: "led_emission", format: .rgba16Float)
        pass.fullscreen(pipeline, to: emission, label: "led emission") { encoder in
            encoder.setUniforms(uniforms, index: 0, vertex: false)
            encoder.setFragmentBuffer(cells, offset: 0, index: 1)
        }
        let levels = settings.quality == .low ? 3 : (settings.quality == .medium ? 4 : 5)
        return glow.blur(emission, commandBuffer: pass.commandBuffer, levels: levels, spread: 0.55)
    }

    private static let source = edgeMaskSource + """
    struct LedUniforms {
        float4 view;   // 寬、高 px、每 pt 像素數、光暈強度
        float4 grid;   // 左、上 px、間距 px、燈的半寬 px
        float4 cells;  // 欄、列、圓角 px、未亮的燈的不透明度
        float4 color[3];
    };

    // 像素落在哪一顆燈；面板外 row < 0。
    struct LedCell { float2 center; float4 state; float row; float edge; bool inside; };
    inline LedCell led_cell(float2 p, constant LedUniforms &u, const device float4 *cells) {
        LedCell out;
        float2 g = (p - u.grid.xy) / u.grid.z;
        float2 cell = floor(g);
        out.inside = all(cell >= 0) && all(cell < u.cells.xy);
        cell = clamp(cell, float2(0), u.cells.xy - 1);
        out.center = u.grid.xy + (cell + 0.5) * u.grid.z;
        out.row = u.cells.y - 1 - cell.y;
        out.state = cells[uint(out.row * u.cells.x + cell.x + 0.5)];
        // 面板四周的燈越外圈越淡，融進桌布，不會看到矩形的邊。
        float2 away = min(cell, u.cells.xy - 1 - cell);
        out.edge = smoothstep(-1.2, 3.5, away.x) * smoothstep(-1.6, 1.8, out.row == 0 ? 9.0 : away.y);
        return out;
    }

    // 這顆燈發出的顏色（xyz）與亮度（w）。
    inline float4 led_light(LedCell c, constant LedUniforms &u) {
        float t = u.cells.y > 1 ? c.row / (u.cells.y - 1) : 0;
        float3 color = palette3(u.color, t);
        float bar = c.state.x, wash = c.state.y * (0.3 + 0.62 * c.state.y) * c.edge;
        // 底列永遠留一點電：靜音時是一條安靜的基準線。
        float standby = c.row < 0.5 ? 0.34 * c.edge : 0.0;
        float level = max(max(bar, wash), standby);
        // 漣漪帶著低音端的顏色走。
        color = mix(color, palette3(u.color, 0.22), smoothstep(0.0, 0.25, wash - bar));
        // 柱身與餘暉往更飽和的深色走（次方比乘法不容易發灰），柱頂最亮。
        float bright = bar > wash ? min(smoothstep(0.0, 0.8, level), mix(0.25, 1.0, c.state.w)) : 0.75;
        float3 deep = mix(pow(color, 1.6) * 0.95, color, bright);
        return float4(mix(deep, float3(1), c.state.z * 0.35), level);
    }

    fragment float4 led_emission(FullscreenOut in [[stage_in]], constant LedUniforms &u [[buffer(0)]], const device float4 *cells [[buffer(1)]]) {
        float2 p = in.uv * u.view.xy;
        LedCell c = led_cell(p, u, cells);
        if (!c.inside) return 0;
        float4 light = led_light(c, u);
        float d = sdBox(p - c.center, float2(u.grid.w), u.cells.z);
        float power = light.w * light.w * (1 + 2.4 * c.state.z) * (c.state.x > 0 ? mix(0.4, 1.15, c.state.w) : 1.0);
        return float4(light.rgb * power * saturate(0.5 - d * 0.5), power);
    }

    fragment float4 led_panel(FullscreenOut in [[stage_in]], constant LedUniforms &u [[buffer(0)]], const device float4 *cells [[buffer(1)]],
                              texture2d<float> glow [[texture(0)]]) {
        float2 p = in.position.xy;
        LedCell c = led_cell(p, u, cells);
        bool lit = !is_null_texture(glow);
        float4 out = 0;
        if (c.inside) {
            float2 q = (p - c.center) / u.grid.w;
            float cover = saturate(0.5 - sdBox(p - c.center, float2(u.grid.w), u.cells.z));
            // 未亮的燈罩：上緣亮、下緣暗，深色與淺色桌布都看得出是一顆一顆的實體。
            float shade = 0.56 - 0.2 * q.y;
            float a = u.cells.w * c.edge;
            float4 lens = float4(float3(shade) * a, a);
            // 燈罩接住鄰居的光：在燈的中心取樣，所以光暈也是一格一格的。
            float3 caught = lit ? glow.sample(linearZero, c.center / u.view.xy).rgb * u.view.w : float3(0);
            caught = 1 - exp(-caught * 0.85);
            float ca = max(caught.r, max(caught.g, caught.b)) * 0.8;
            lens = float4(caught * 0.8, ca) + lens * (1 - ca);
            // 亮著的燈：中心是晶粒，往邊緣略暗，左上有一點反光。
            float4 light = led_light(c, u);
            float r2 = dot(q, q);
            float3 body = light.rgb * (1.02 - 0.14 * r2);
            // 變白只發生在晶粒中央，邊緣保留顏色，淺色桌布上才不會變成一個洞。
            body = mix(body, float3(1), saturate(0.14 + 0.95 * c.state.z) * light.w * exp(-2.4 * r2));
            float la = saturate(light.w * 1.08);
            float4 lamp = float4(softClip(body) * la, la);
            out = (lamp + lens * (1 - la)) * cover;
        }
        if (lit) {
            float3 halo = glow.sample(linearZero, in.uv).rgb * u.view.w * 0.42;
            halo = 1 - exp(-halo);
            halo *= edge_mask(p / u.view.z, u.view.xy / u.view.z, 9) * (1 - out.a * 0.75);
            float ha = max(halo.r, max(halo.g, halo.b)) * 0.9;
            out = float4(halo, ha) + out * (1 - ha);
        }
        return dither(out, p);
    }
    """
}
