import Foundation
import Metal
import PulseFloatCore
import simd

/// 霓虹光暈：真正的霓虹燈管。飽和的氣體色、略亮的管芯、bloom 灑在幾乎看不見的薄霧上，落下時留下餘暉；
/// 大鼓時一道電弧沿中線放電，經過的管子短暫過壓而脹亮；hi-hat 只在高音端的電極上閃一下。
@MainActor
final class NeonTheme: GPUTheme {
    private struct Uniforms: BitwiseCopyable {
        /// 寬、高（pt）、每 pt 像素數、音訊時鐘
        var view: SIMD4<Float>
        /// 第一支管子的左界、間距、管半徑、中線到管口的距離（pt）
        var tube: SIMD4<Float>
        /// 管數、最長的管長（pt）、餘暉格數、電弧數
        var counts: SIMD4<Float>
        /// 光暈強度、動態強度、畫質 0...2、縮圖（1）
        var look: SIMD4<Float>
        var color0, color1, color2, color3, color4: SIMD4<Float>
        /// 每道電弧：前端位置 0...1、亮度、抖動的時間步、方向 × (種子 + 1)
        var arc0, arc1, arc2, arc3: SIMD4<Float>
    }

    private let context: GPUContext
    private let glow: GlowPass
    private let tubeRing: GPURing
    private let ghostRing: GPURing
    private var emission: (any MTLTexture)?
    private var beat = BeatField()
    private var tubes = NeonTubes()
    private var drop = NeonDrop()
    private var settings = SceneSettings()
    private var palette = VividPalette(.aurora)

    init(context: GPUContext) {
        self.context = context
        glow = GlowPass(context: context)
        tubeRing = GPURing(device: context.device, label: "neon tubes")
        ghostRing = GPURing(device: context.device, label: "neon ghosts")
        // 還沒畫過、不知道尺寸之前先用常見視窗（402×155 pt）的管數前進狀態。
        tubes.resize(41)
    }

    var isAtRest: Bool { beat.isAtRest && tubes.isSettled && !drop.isActive }
    var ownsDrop: Bool { true }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        palette = VividPalette(settings.palette)
    }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        drop.update(beat)
        tubes.update(frame: frame, beat: beat, amount: settings.effects.amount)
    }

    func encode(_ pass: GPUPass) {
        let size = pass.size
        let usable = size.x * 0.9
        let count = max(1, min(120, Int(usable / min(12, max(3.4, size.y * 0.056)))))
        tubes.resize(count)
        let pitch = usable / Float(count)
        let radius = pitch * 0.24, mouth = max(radius * 1.5, size.y * 0.024)
        let reach = max(1, size.y * 0.43 - mouth - radius * 2)
        guard let tubeBuffer = tubeRing.upload(tubes.tubes), let ghostBuffer = ghostRing.upload(tubes.ghosts) else { return }

        func arc(_ index: Int) -> SIMD4<Float> {
            guard index < tubes.arcs.count, !pass.isThumbnail else { return .zero }
            let arc = tubes.arcs[index]
            return SIMD4(arc.head, arc.power, arc.age * 30, arc.direction * (arc.seed + 1))
        }
        let amount = settings.effects.amount
        let detail: Float = settings.quality == .low ? 0 : (settings.quality == .medium ? 1 : 2)
        let uniforms = Uniforms(
            view: SIMD4(size.x, size.y, pass.scale, Float(beat.time)),
            tube: SIMD4((size.x - usable) / 2, pitch, radius, mouth),
            counts: SIMD4(Float(count), reach, Float(NeonTubes.ghostRows), Float(pass.isThumbnail ? 0 : tubes.arcs.count)),
            look: SIMD4(0.6 + 0.4 * amount, amount, detail, pass.isThumbnail ? 1 : 0),
            color0: palette.stops.0, color1: palette.stops.1, color2: palette.stops.2, color3: palette.stops.3, color4: palette.stops.4,
            arc0: arc(0), arc1: arc(1), arc2: arc(2), arc3: arc(3))

        // 張力與爆點用另一組 shader；平常的那一組完全不受影響。
        let scene = drop.isActive ? drop.uniforms(beat, size: size, amount: amount) : nil
        guard let halo = lightMap(pass, uniforms: uniforms, scene: scene, tubes: tubeBuffer, ghosts: ghostBuffer) else { return }
        let pipeline = context.renderPipeline(Self.source, fragment: scene == nil ? "neon_sign" : "neon_sign_drop", format: pass.target.pixelFormat)
        pass.fullscreen(pipeline, label: "neon sign") { encoder in
            encoder.setUniforms(uniforms, index: 0, vertex: false)
            encoder.setFragmentBuffer(tubeBuffer, offset: 0, index: 1)
            encoder.setFragmentBuffer(ghostBuffer, offset: 0, index: 2)
            if let scene { encoder.setUniforms(scene, index: 3, vertex: false) }
            encoder.setFragmentTexture(halo, index: 0)
        }
    }

    private func lightMap(_ pass: GPUPass, uniforms: Uniforms, scene: NeonDrop.Uniforms?, tubes: any MTLBuffer, ghosts: any MTLBuffer) -> (any MTLTexture)? {
        let divisor = settings.quality == .low ? 3 : 2
        let width = max(1, pass.width / divisor), height = max(1, pass.height / divisor)
        if emission?.width != width || emission?.height != height {
            emission = context.texture(width: width, height: height, format: .rgba16Float, label: "neon emission")
        }
        guard let emission else { return nil }
        let pipeline = context.renderPipeline(Self.source, fragment: scene == nil ? "neon_emission" : "neon_emission_drop", format: .rgba16Float)
        pass.fullscreen(pipeline, to: emission, label: "neon emission") { encoder in
            encoder.setUniforms(uniforms, index: 0, vertex: false)
            encoder.setFragmentBuffer(tubes, offset: 0, index: 1)
            encoder.setFragmentBuffer(ghosts, offset: 0, index: 2)
            if let scene { encoder.setUniforms(scene, index: 3, vertex: false) }
        }
        let levels = settings.quality == .low ? 3 : (settings.quality == .medium ? 5 : 6)
        return glow.blur(emission, commandBuffer: pass.commandBuffer, levels: levels, spread: 0.7)
    }

    static let source = GPUShader(VividPalette.msl + NeonDrop.msl + """
    struct NeonUniforms {
        float4 view;    // 寬、高 pt、每 pt 像素數、音訊時鐘
        float4 tube;    // 左界、間距、管半徑、中線到管口
        float4 counts;  // 管數、最長管長、餘暉格數、電弧數
        float4 look;    // 光暈強度、動態強度、畫質 0…2、縮圖
        float4 color[5];
        float4 arc[4];  // 前端 0…1、亮度、時間步、方向 × (種子 + 1)
    };

    struct NeonSample {
        float3 color;     // 氣體色
        float distance;   // 到亮著的管子表面（pt，內部為負）
        float across;     // 離管芯 0…1（1 是管壁與管外）
        float along;      // 管口 0 → 管尾 1
        float charge;     // 過壓
        float surge;      // 往上衝
        float ghost;      // 餘暉
        float height;     // 頻段高度 0…1
        float glass;      // 到玻璃管外壁（pt，內部為負）
        float inside;     // 在亮著的管群輪廓以內 0…1（左右內插，沒有階梯）
    };

    // 玻璃管的長度：兩端略短，整排像一具豎琴。
    inline float neon_envelope(float index, constant NeonUniforms &u) {
        return 0.8 + 0.2 * sqrt(sin(PI * (index + 0.5) / u.counts.x));
    }

    // 樣板參數 D：張力與爆點期間燈管縮短（shrink）；平常編譯成沒有這些計算的版本。
    template <bool D>
    inline NeonSample neon_sample(float2 p, constant NeonUniforms &u, const device float4 *tubes, const device float *ghosts, float shrink) {
        NeonSample s;
        float index = clamp(floor((p.x - u.tube.x) / u.tube.y), 0.0, u.counts.x - 1);
        float4 tube = tubes[uint(index)];
        float dx = abs(p.x - (u.tube.x + (index + 0.5) * u.tube.y)), dy = abs(p.y - u.view.y * 0.5);
        // 過壓時氣體脹滿整支玻璃管，也多衝出去一點。
        float radius = u.tube.z * (1 + 0.2 * min(1.0, tube.y)), foot = u.tube.w + u.tube.z;
        float whole = u.counts.y * neon_envelope(index, u);
        if (D) { whole = max(whole * shrink, 0.5); }
        float len = whole * min(1.0, tube.x * (1 + 0.09 * tube.y));
        s.color = vivid(u.color, u.counts.x > 1 ? index / (u.counts.x - 1) : 0);
        s.distance = length(float2(dx, dy - clamp(dy, foot, foot + len))) - radius;
        // 兩端跟著圓頭收：管芯在管口、管尾都是圓的。
        s.across = saturate(s.distance / radius + 1);
        s.along = len > 0.5 ? saturate((dy - foot) / len) : 0;
        s.charge = tube.y;
        s.surge = tube.z;
        s.height = tube.x;
        s.glass = length(float2(dx, dy - clamp(dy, foot, foot + whole))) - u.tube.z - 0.7;
        float slot = (p.x - u.tube.x) / u.tube.y - 0.5, near = floor(slot);
        float a = tubes[uint(clamp(near, 0.0, u.counts.x - 1))].x, b = tubes[uint(clamp(near + 1, 0.0, u.counts.x - 1))].x;
        s.inside = 1 - smoothstep(-0.35, 0.05, (dy - foot) / whole - mix(a, b, smoothstep(0.0, 1.0, slot - near)));
        float rows = u.counts.z, row = (dy - foot) / whole * rows - 0.5;
        float lower = clamp(floor(row), 0.0, rows - 1), upper = min(lower + 1, rows - 1);
        uint base = uint(index * rows);
        float g = mix(ghosts[base + uint(lower)], ghosts[base + uint(upper)], saturate(row - lower));
        g *= 1 - smoothstep(rows - 1.5, rows, row);
        s.ghost = g * step(-0.5, row) * exp(-1.9 * dx * dx / (u.tube.z * u.tube.z));
        return s;
    }

    // 折線狀的亂數：節點之間直線相連，閃電才有稜角。
    inline float neon_kink(float x, float seed) {
        float i = floor(x);
        return mix(hash21(float2(i, seed)), hash21(float2(i + 1, seed)), x - i) * 2 - 1;
    }
    inline float neon_path(float x, float step_, float seed) {
        float s = seed * 91 + step_ * 7.3;
        return neon_kink(x / 19, s) * 3.4 + neon_kink(x / 7.3, s + 3) * 2.4 + neon_kink(x / 2.7, s + 5) * 1.1;
    }

    // 沿中線的電弧：x 光絲、y 較寬的電漿光。
    // 尺寸跟著上下兩排管口的距離縮放，大視窗與矮視窗的比例都一樣；以下長度以常見視窗（155 pt 高）為準。
    inline float2 neon_arc(float2 p, constant NeonUniforms &u) {
        float2 light = 0;
        float k = clamp(u.tube.w / 3.7, 0.45, 2.4);
        float left = u.tube.x / k, width = u.tube.y * u.counts.x / k, x = p.x / k, y = (p.y - u.view.y * 0.5) / k;
        if (abs(y) > 26 || x < left - 12 || x > left + width + 12) return light;
        float ends = smoothstep(left - 12, left + 10, x) * (1 - smoothstep(left + width - 10, left + width + 12, x));
        for (int i = 0; i < int(u.counts.w + 0.5); i++) {
            float4 a = u.arc[i];
            if (a.y < 0.01) continue;
            float along = a.w > 0 ? (x - left) / width : 1 - (x - left) / width;
            float behind = (a.x - along) * width;                 // 離前端多遠（後方為正）
            float body = smoothstep(-1.0, 5.0, behind) * exp(-max(behind, 0.0) / 95) * ends;
            float head = exp(-length(float2(behind, y * 1.2)) / 6) * ends;
            if (body + head < 0.004) continue;
            float seed = abs(a.w), now = floor(a.z), t = smoothstep(0.55, 1.0, a.z - now);
            // 越弱的電弧越貼著中線、越細。
            float reach = (0.55 + 0.45 * exp(-max(behind, 0.0) / 60)) * mix(0.45, 1.0, saturate(a.y * 1.4));
            float centre = mix(neon_path(x, now, seed), neon_path(x, now + 1, seed), t) * reach;
            float ahead = mix(neon_path(x + 0.6, now, seed), neon_path(x + 0.6, now + 1, seed), t) * reach;
            float slope = (ahead - centre) / 0.6;
            float d = abs(y - centre) / sqrt(1 + slope * slope);
            float power = a.y * body, strand = 0;
            if (u.look.z > 0.5) {
                // 第二股細絲：在主絲附近分開又會合。
                float side = mix(neon_path(x, now + 40, seed), neon_path(x, now + 41, seed), t) * 1.7 * reach;
                float d2 = abs(y - side) / sqrt(2.0);
                strand = 0.45 * exp(-d2 * d2 / 0.2);
            }
            light.x += power * (exp(-d * d / 0.42) + strand) + a.y * head * head * 0.9;
            light.y += power * exp(-d / 1.7) + a.y * head * 0.6;
        }
        return light;
    }

    // 高畫質才有的細節：電弧掃過時，從中線竄進上下兩個管口的小火花——管子就是這樣被點亮的。
    inline float neon_strike(float2 p, float charge, constant NeonUniforms &u) {
        float dy = p.y - u.view.y * 0.5, index = clamp(floor((p.x - u.tube.x) / u.tube.y), 0.0, u.counts.x - 1);
        if (charge < 0.25 || abs(dy) > u.tube.w + u.tube.z) return 0;
        float kink = neon_kink(dy / u.tube.w * 2.6 + 9, index * 1.7 + floor(u.view.w * 24)) * u.tube.z * 0.9;
        float d = p.x - (u.tube.x + (index + 0.5) * u.tube.y) - kink * (1 - abs(dy) / (u.tube.w + u.tube.z));
        return saturate(charge * 1.5 - 0.35) * exp(-d * d / 0.3);
    }

    // 中線的電極軌：平常只有一點點電。
    inline float neon_rail(float2 p, constant NeonUniforms &u) {
        float left = u.tube.x, right = u.view.x - left, y = abs(p.y - u.view.y * 0.5);
        float ends = smoothstep(left - 4, left + 34, p.x) * (1 - smoothstep(right - 34, right + 4, p.x));
        return ends * exp(-y * y / 0.55);
    }

    // 這個位置的頻譜（鄰近兩支管子內插），以及正在經過的電弧前端。
    inline float neon_spectrum(float2 p, constant NeonUniforms &u, const device float4 *tubes) {
        float slot = clamp((p.x - u.tube.x) / u.tube.y - 0.5, 0.0, u.counts.x - 1), low = floor(slot);
        return mix(tubes[uint(low)].x, tubes[uint(min(low + 1, u.counts.x - 1))].x, smoothstep(0.0, 1.0, slot - low));
    }
    inline float neon_pulse(float2 p, constant NeonUniforms &u) {
        float x = (p.x - u.tube.x) / (u.tube.y * u.counts.x), sum = 0;
        for (int i = 0; i < int(u.counts.w + 0.5); i++) {
            float behind = u.arc[i].x - (u.arc[i].w > 0 ? x : 1 - x);
            sum += u.arc[i].y * exp(-behind * behind / (behind < 0 ? 0.0006 : 0.008));
        }
        return min(sum, 1.0);
    }

    template <bool D>
    inline float4 neon_light(float2 p, constant NeonUniforms &u, const device float4 *tubes, const device float *ghosts, constant NeonDrop *d) {
        float2 rest = 1;
        if (D) { rest = neon_rest(p.x / u.view.x, *d); }
        NeonSample s = neon_sample<D>(p, u, tubes, ghosts, rest.x);
        float body = saturate(0.5 - s.distance * u.view.z * 0.5);
        float power = 0.62 + 0.5 * s.surge * u.look.y + 1.5 * s.charge;
        float3 light = s.color * (body * power + s.ghost * 0.34 * (1 - body));
        float2 arc = neon_arc(p, u);
        float3 rail = vivid(u.color, (p.x - u.tube.x) / (u.tube.y * u.counts.x));
        if (D) {
            // 光弦張開時電弧離開中線，改沿著每一條弦跑。
            float2 open = neon_open(p.x / u.view.x, *d);
            arc *= 1 - open.x * (1 - open.y);
            light *= rest.y;
            NeonStrand strands = neon_strands(p, u.view.xy, u.view.z * 0.5, neon_spectrum(p, u, tubes), neon_pulse(p, u), u.color, *d);
            light += strands.light;
        }
        light += rail * (arc.x * 3.4 + arc.y * 0.5 + neon_rail(p, u) * 0.4);
        return float4(vivid_pure(light, 1.4), 1);
    }
    fragment float4 neon_emission(FullscreenOut in [[stage_in]], constant NeonUniforms &u [[buffer(0)]],
                                  const device float4 *tubes [[buffer(1)]], const device float *ghosts [[buffer(2)]]) {
        return neon_light<false>(in.uv * u.view.xy, u, tubes, ghosts, nullptr);
    }
    fragment float4 neon_emission_drop(FullscreenOut in [[stage_in]], constant NeonUniforms &u [[buffer(0)]], const device float4 *tubes [[buffer(1)]],
                                       const device float *ghosts [[buffer(2)]], constant NeonDrop &d [[buffer(3)]]) {
        return neon_light<true>(in.uv * u.view.xy, u, tubes, ghosts, &d);
    }

    template <bool D>
    inline float4 neon_picture(FullscreenOut in, constant NeonUniforms &u, const device float4 *tubes, const device float *ghosts,
                               texture2d<float> glow, constant NeonDrop *d) {
        float2 p = in.uv * u.view.xy, rest = 1;
        if (D) { rest = neon_rest(p.x / u.view.x, *d); }
        NeonSample s = neon_sample<D>(p, u, tubes, ghosts, rest.x);
        if (D) { s.inside *= rest.y; }

        // 光暈灑在薄霧上：霧只調變光的濃淡，沒有光的地方完全透明。
        float mist = u.look.z < 0.5 ? 1.0 : 0.72 + 0.62 * fbm(p * 0.017 + float2(u.view.w * 0.05, u.view.w * -0.03), int(u.look.z) + 1);
        float3 halo = glow.sample(linearZero, in.uv).rgb * u.look.x * mix(mist, 1.0, u.look.w);
        // 管群裡面的光疊得最多：壓低一些，管子之間才留得住暗處，不會糊成一塊。
        float4 out = vivid_light(halo, mix(0.66, 0.15, s.inside));
        float haloA = out.a;
        out.a *= 0.92;
        float4 air = out;
        // 緊貼管壁的一圈亮光：管子在深色桌布上才帶電，在淺色桌布上才像在發光而不是一條色塊。
        float aura = (0.42 + 0.4 * min(1.0, s.charge)) * exp(-max(0.0, s.distance) / 1.5) * saturate(s.height * 6);
        out = float4(vivid_pure(s.color, 1.3) * aura, aura) + out * (1 - aura);

        // 沒點亮的玻璃管：只有兩道極淡的邊線，附近有光時會跟著反光。
        float wall = saturate(1 - abs(s.glass + 0.35) * 1.6) * (1 - u.look.w);
        float facing = p.x > u.tube.x + (floor((p.x - u.tube.x) / u.tube.y) + 0.5) * u.tube.y ? 1 : -1;
        float ends = smoothstep(0.0, 5.0, min(p.x - u.tube.x, u.view.x - u.tube.x - p.x) / u.tube.y + 0.6);
        float lit = haloA;
        if (u.look.z > 1.5) {
            // 高畫質：玻璃只映出自己那一側鄰管的光，旁邊越亮、那道邊越亮。
            float3 near = glow.sample(linearZero, in.uv + float2(facing * u.tube.y * 0.8 / u.view.x, 0)).rgb;
            lit = saturate(max(near.r, max(near.g, near.b)) * 1.1);
        }
        float glassA = wall * (0.13 + 0.35 * lit) * ends;
        out = float4(mix(float3(facing > 0 ? 0.42 : 0.68), s.color, saturate(lit * 2)) * glassA, glassA) + out * (1 - glassA);

        // 餘暉：留在原地、慢慢熄滅的氣體。
        float g = s.ghost * 0.62;
        out = float4(vivid_pure(s.color, 1.0 + 0.6 * (1 - s.ghost)) * g, g) + out * (1 - g);

        // 管身：實心、飽和的氣體，中央只略亮，另有一道很細的燈絲；剛衝上來或過壓時整支發熱。
        // 中性色沒有色相可用，改用較暗的管壁撐出圓柱。
        float px = u.view.z;
        float body = saturate(0.5 - s.distance * px), core = s.across * s.across;
        float heat = saturate(s.charge + 0.7 * s.surge) * (1 - 0.35 * s.along);
        float3 shell = vivid_pure(s.color, 1.1) * mix(0.72, 1.0, vivid_hue(s.color));
        float3 tube = mix(s.color, shell, smoothstep(0.4, 1.0, s.across));
        tube = vivid_hot(tube, (0.08 * exp(-core * 3) + 0.32 * exp(-core * 13) + 0.6 * heat * heat * exp(-core * 7)) * saturate(0.4 + s.height * 6));
        out = float4(tube, 1) * body + out * (1 - body);

        // 燈管轉暗時只留下空氣裡的光。
        if (D) { out = mix(air, out, rest.y); }

        float3 rail = vivid_pure(vivid(u.color, (p.x - u.tube.x) / (u.tube.y * u.counts.x)), 1.4);
        float line = neon_rail(p, u) * 0.75;
        out = float4(rail * line, line) + out * (1 - line);
        // 電弧：外面一層飽和的電漿；光絲剛放電時最熱，拖在後面的冷卻回氣體色，在淺色桌布上仍是一條有色的線。
        float2 arc = neon_arc(p, u);
        if (D) {
            float2 open = neon_open(p.x / u.view.x, *d);
            arc *= 1 - open.x * (1 - open.y);
        }
        if (D) { s.charge *= rest.y * rest.y; }
        float strike = u.look.z > 1.5 && u.look.w < 0.5 ? neon_strike(p, s.charge, u) : 0;
        float plasma = saturate(arc.y * 1.35), spark = saturate(arc.x * 1.3 + strike);
        out = float4(rail * plasma, plasma) + out * (1 - plasma);
        out = float4(mix(rail, float3(1), 0.75 * spark * spark) * spark, spark) + out * (1 - spark);
        if (D) {
            NeonStrand strands = neon_strands(p, u.view.xy, u.view.z, neon_spectrum(p, u, tubes), neon_pulse(p, u), u.color, *d);
            out = strands.color + out * (1 - strands.color.a);
        }
        return dither(min(out, 1.0) * edge_mask(p, u.view.xy, 10), in.position.xy);
    }
    fragment float4 neon_sign(FullscreenOut in [[stage_in]], constant NeonUniforms &u [[buffer(0)]],
                              const device float4 *tubes [[buffer(1)]], const device float *ghosts [[buffer(2)]],
                              texture2d<float> glow [[texture(0)]]) {
        return neon_picture<false>(in, u, tubes, ghosts, glow, nullptr);
    }
    fragment float4 neon_sign_drop(FullscreenOut in [[stage_in]], constant NeonUniforms &u [[buffer(0)]], const device float4 *tubes [[buffer(1)]],
                                   const device float *ghosts [[buffer(2)]], constant NeonDrop &d [[buffer(3)]], texture2d<float> glow [[texture(0)]]) {
        return neon_picture<true>(in, u, tubes, ghosts, glow, &d);
    }
    """)
}
