import Foundation
import Metal
import PulseFloatCore
import simd

/// 極簡點陣：一塊實體 LED 面板。燈有螢光粉餘暉、峰值點下墜；
/// 大鼓從低音那一角送出一圈以像素為單位的漣漪，掃過整塊面板；hi-hat 在高音柱上方灑出單點閃光。
@MainActor
final class LedTheme: GPUTheme {
    private struct Uniforms: BitwiseCopyable {
        /// 寬、高（px）、每 pt 像素數、光暈強度
        var view: SIMD4<Float>
        /// 面板左、上（px）、間距（px）、燈的半寬（px）
        var grid: SIMD4<Float>
        /// 欄、列、圓角（px）、未亮的燈的不透明度
        var cells: SIMD4<Float>
        /// 畫質 0...2、是否正在演出（張力或爆點），其餘保留
        var look: SIMD4<Float>
        /// 頻譜佔用的那一塊：左、下、欄、列（格）；只在演出時使用
        var stage: SIMD4<Float>
        var color0, color1, color2, color3, color4: SIMD4<Float>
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
    private var matrix = LedMatrix()
    private var show = LedShow()
    private let showRing: GPURing
    private var settings = SceneSettings()
    private var palette = VividPalette(.aurora)

    init(context: GPUContext) {
        self.context = context
        glow = GlowPass(context: context)
        ring = GPURing(device: context.device, label: "led cells")
        showRing = GPURing(device: context.device, label: "led show")
        // 還沒畫過、不知道尺寸之前先用常見視窗（402×155 pt）的格數前進狀態。
        matrix.resize(columns: 50, rows: 18)
    }

    var isAtRest: Bool { beat.isAtRest && matrix.isSettled && !show.isActive }
    var ownsDrop: Bool { true }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        palette = VividPalette(settings.palette)
    }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        let window = show.advance(beat: beat, columns: matrix.columns, rows: matrix.rows)
        matrix.update(frame: frame, beat: beat, amount: settings.effects.amount, window: window)
        show.paint(beat: beat, matrix: matrix, amount: settings.effects.amount)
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
        // 演出中才有第二層；視窗剛改變大小、格數還沒對上的那一幀先不畫。
        let stage = show.isActive && show.cells.count == matrix.cells.count ? showRing.upload(show.cells) : nil
        let window = show.window
        let gap = max(1, (layout.pitch * 0.17).rounded())
        let half = (layout.pitch - gap) / 2
        let uniforms = Uniforms(
            view: SIMD4(Float(pass.width), Float(pass.height), pass.scale, 0.55 + 0.35 * settings.effects.amount),
            grid: SIMD4(layout.origin.x, layout.origin.y, layout.pitch, half),
            cells: SIMD4(Float(layout.columns), Float(layout.rows), half * 0.42, pass.isThumbnail ? 0.13 : 0.16),
            look: SIMD4(settings.quality == .low ? 0 : (settings.quality == .medium ? 1 : 2), stage == nil ? 0 : 1, 0, 0),
            stage: SIMD4(Float(window.left), Float(window.bottom), Float(window.columns), Float(window.rows)),
            color0: palette.stops.0, color1: palette.stops.1, color2: palette.stops.2, color3: palette.stops.3, color4: palette.stops.4)

        let light = lightMap(pass, uniforms: uniforms, cells: cells, show: stage ?? cells)
        let pipeline = context.renderPipeline(Self.source, fragment: "led_panel", format: pass.target.pixelFormat)
        pass.fullscreen(pipeline, label: "led panel") { encoder in
            encoder.setUniforms(uniforms, index: 0, vertex: false)
            encoder.setFragmentBuffer(cells, offset: 0, index: 1)
            encoder.setFragmentBuffer(stage ?? cells, offset: 0, index: 2)
            encoder.setFragmentTexture(light, index: 0)
        }
    }

    /// 亮著的燈的光暈；還沒有貼圖時回傳 nil（shader 端由 `is_null_texture` 略過）。
    private func lightMap(_ pass: GPUPass, uniforms: Uniforms, cells: any MTLBuffer, show: any MTLBuffer) -> (any MTLTexture)? {
        let divisor = settings.quality == .low ? 4 : 2
        let width = max(1, pass.width / divisor), height = max(1, pass.height / divisor)
        if emission?.width != width || emission?.height != height {
            emission = context.texture(width: width, height: height, format: .rgba16Float, label: "led emission")
        }
        guard let emission else { return nil }
        let pipeline = context.renderPipeline(Self.source, fragment: "led_emission", format: .rgba16Float)
        pass.fullscreen(pipeline, to: emission, label: "led emission") { encoder in
            encoder.setUniforms(uniforms, index: 0, vertex: false)
            encoder.setFragmentBuffer(cells, offset: 0, index: 1)
            encoder.setFragmentBuffer(show, offset: 0, index: 2)
        }
        let levels = settings.quality == .low ? 2 : (settings.quality == .medium ? 4 : 5)
        return glow.blur(emission, commandBuffer: pass.commandBuffer, levels: levels, spread: 0.55)
    }

    static let source = GPUShader(VividPalette.msl + """
    struct LedUniforms {
        float4 view;   // 寬、高 px、每 pt 像素數、光暈強度
        float4 grid;   // 左、上 px、間距 px、燈的半寬 px
        float4 cells;  // 欄、列、圓角 px、未亮的燈的不透明度
        float4 look;   // 畫質 0…2、是否正在演出
        float4 stage;  // 頻譜佔用的那一塊：左、下、欄、列
        float4 color[5];
    };

    // 像素落在哪一顆燈。
    struct LedCell { float2 center; float4 state; float4 show; float row; float edge; bool inside; };
    inline LedCell led_cell(float2 p, constant LedUniforms &u, const device float4 *cells, const device float4 *show) {
        LedCell out;
        float2 g = (p - u.grid.xy) / u.grid.z;
        float2 cell = floor(g);
        out.inside = all(cell >= 0) && all(cell < u.cells.xy);
        cell = clamp(cell, float2(0), u.cells.xy - 1);
        out.center = u.grid.xy + (cell + 0.5) * u.grid.z;
        out.row = u.cells.y - 1 - cell.y;
        out.state = cells[uint(out.row * u.cells.x + cell.x + 0.5)];
        out.show = u.look.y > 0 ? show[uint(out.row * u.cells.x + cell.x + 0.5)] : float4(0);
        // 面板四周的燈越外圈越淡，融進桌布，不會看到矩形的邊。
        float2 away = min(cell, u.cells.xy - 1 - cell);
        out.edge = smoothstep(-1.2, 3.5, away.x) * smoothstep(-1.6, 1.8, out.row == 0 ? 9.0 : away.y);
        return out;
    }

    // 全彩的那幾段：配色兩端往外各延伸一段鄰近的色相；中性配色繞著灰軸轉，不會冒出顏色。
    inline float3 led_spectrum(constant LedUniforms &u, float x) {
        float3 c = vivid(u.color, x);
        float turn = 1.25 * (max(x - 1.0, 0.0) + min(x, 0.0));
        if (turn == 0) return c;
        float3 axis = float3(0.57735);
        float high = max(c.r, max(c.g, c.b));
        c = max(c * cos(turn) + cross(axis, c) * sin(turn) + axis * dot(axis, c) * (1 - cos(turn)), 0.02);
        c *= max(high, 0.8) / max(c.r, max(c.g, c.b));
        // 綠與青本來就亮，壓一點，淺色桌布上才站得住。
        return c * min(1.0, 0.68 / max(luma(c), 1e-3));
    }

    // 一顆燈現在的樣子。
    struct LedLamp { float3 color; float level; float heat; float crest; float extra; };
    inline LedLamp led_lamp(LedCell c, constant LedUniforms &u) {
        LedLamp out;
        float row = c.row, height = u.cells.y;
        float along = saturate((c.center.x - u.grid.x) / (u.grid.z * u.cells.x));
        if (u.look.y > 0) {
            // 縮成小看板時，配色的漸層與貼地的微光也跟著縮。
            row = max(c.row - u.stage.y, 0.0); height = u.stage.w;
            along = saturate((c.center.x - u.grid.x - u.stage.x * u.grid.z) / (u.grid.z * u.stage.z));
        }
        float3 base = vivid(u.color, height > 1 ? row / (height - 1) : 0);
        float bar = c.state.x, wave = c.state.y * c.edge;
        // 底部永遠留一點電：靜音時是一道貼著地平線的微光，中間高、兩側低。
        float hill = sin(PI * along);
        float standby = 0.62 * c.edge * exp(-row / (0.35 + 1.9 * hill * hill)), steady = max(bar, standby);
        // 柱身與餘暉往更深更純的顏色走，柱頂最亮；漣漪掃過時才有往上亮的空間。
        float bright = min(smoothstep(0.0, 0.8, steady), mix(0.2, 1.0, standby > bar ? 1.0 : c.state.w));
        float3 body = mix(vivid_pure(base, 1.6) * mix(0.72, 0.86, vivid_hue(base)), base, bright);
        // 漣漪帶著低音端的顏色走：熄著的燈亮成乾淨的配色、尾巴越退越深；亮著的燈只在波前那一兩格被推到最熱。
        float3 accent = vivid(u.color, 0.08);
        out.crest = smoothstep(0.5, 0.95, wave);
        float glowing = wave * (0.5 + 0.5 * wave);
        float3 woken = vivid_hot(vivid_pure(accent, mix(2.2, 1.2, out.crest)), 0.4 * out.crest);
        float3 lifted = mix(accent, float3(1), 0.55 * out.crest);
        out.color = mix(woken, mix(body, lifted, 0.35 * wave + 0.6 * out.crest), smoothstep(0.1, 0.5, steady));
        out.level = max(steady, glowing);
        out.heat = c.state.z;
        out.color = vivid_hot(out.color, out.heat);
        out.extra = 0;
        if (u.look.y > 0) {
            // 演出層：w 是平常的頻譜在這一格留下多少，x、y、z 是演出的顏色位置、亮度、發熱。
            float keep = c.show.w * (c.row < u.stage.y ? 0.0 : 1.0), light = c.show.y * sqrt(c.edge);
            float3 tint = led_spectrum(u, c.show.x);
            tint = vivid_hot(vivid_pure(tint, mix(2.0, 1.15, saturate(light))), c.show.z);
            out.level *= keep; out.heat *= keep; out.crest *= keep;
            out.color = mix(out.color, tint, light / max(light + out.level * 0.6, 1e-3));
            out.level = max(out.level, light);
            out.heat = max(out.heat, c.show.z);
            out.extra = light * light * 0.9;
        }
        return out;
    }

    fragment float4 led_emission(FullscreenOut in [[stage_in]], constant LedUniforms &u [[buffer(0)]], const device float4 *cells [[buffer(1)]], const device float4 *show [[buffer(2)]]) {
        float2 p = in.uv * u.view.xy;
        LedCell c = led_cell(p, u, cells, show);
        if (!c.inside) return 0;
        LedLamp lamp = led_lamp(c, u);
        float d = sdBox(p - c.center, float2(u.grid.w), u.cells.z);
        float power = lamp.level * lamp.level * (c.state.x > c.state.y ? mix(0.4, 1.15, c.state.w) : 0.8) + 2.2 * lamp.heat + 1.4 * lamp.crest;
        if (u.look.y > 0) power = max(power * c.show.w, 0.0) + lamp.extra;
        return float4(vivid_pure(lamp.color, 1.4) * power * saturate(0.5 - d * 0.5), power);
    }

    fragment float4 led_panel(FullscreenOut in [[stage_in]], constant LedUniforms &u [[buffer(0)]], const device float4 *cells [[buffer(1)]], const device float4 *show [[buffer(2)]],
                              texture2d<float> glow [[texture(0)]]) {
        float2 p = in.position.xy;
        LedCell c = led_cell(p, u, cells, show);
        bool lit = !is_null_texture(glow);
        float4 out = 0;
        if (c.inside) {
            LedLamp lamp = led_lamp(c, u);
            // 波前掃過的燈脹滿整格，整圈連成一道清楚的像素弧線。
            float half_ = u.grid.w + 0.32 * (u.grid.z * 0.5 - u.grid.w) * 2 * max(lamp.crest, lamp.heat * 0.6);
            float2 q = (p - c.center) / half_;
            float cover = saturate(0.5 - sdBox(p - c.center, float2(half_), u.cells.z));
            // 未亮的燈罩：上緣亮、下緣暗，深色與淺色桌布都看得出是一顆一顆的實體。
            float a = u.cells.w * c.edge;
            float4 lens = float4(float3(0.56 - 0.2 * q.y) * a, a);
            if (lit && u.look.x > 0.5) {
                // 燈罩接住鄰居的光：在燈的中心取樣，所以光暈也是一格一格的。
                float4 caught = vivid_light(glow.sample(linearZero, c.center / u.view.xy).rgb * u.view.w, 0.6);
                lens = float4(caught.rgb * 0.8, caught.a * 0.8) + lens * (1 - caught.a * 0.8);
                if (u.look.x > 1.5) {
                    // 高畫質：燈罩是一顆小圓頂，朝著亮處的那一側才有反光。
                    float2 out_ = q / max(length(q), 1e-3);
                    float4 side = vivid_light(glow.sample(linearZero, (c.center + out_ * u.grid.z) / u.view.xy).rgb * u.view.w, 1.3);
                    float rim = smoothstep(0.55, 0.95, max(abs(q.x), abs(q.y))) * side.a * 0.7;
                    lens = float4(side.rgb / max(side.a, 1e-3) * rim, rim) + lens * (1 - rim);
                }
            }
            // 亮著的燈：整顆都是顏色，中央的晶粒只略亮，邊緣略深。
            float r2 = dot(q, q);
            float3 body = vivid_hot(lamp.color * (1.0 - 0.1 * r2), (0.3 + 0.5 * lamp.heat) * exp(-2.6 * r2));
            float la = saturate(lamp.level * 1.08);
            out = (float4(body * la, la) + lens * (1 - saturate(la * 1.6))) * cover;
        }
        if (lit) {
            float4 halo = vivid_light(glow.sample(linearZero, in.uv).rgb * u.view.w, 0.42);
            halo *= edge_mask(p / u.view.z, u.view.xy / u.view.z, 9) * (1 - out.a * 0.75);
            halo.a *= 0.9;
            out = halo + out * (1 - halo.a);
        }
        return dither(min(out, 1.0), p);
    }
    """)
}
