import Foundation
import Metal
import PulseFloatCore
import simd

/// 霓虹光暈：真正的霓虹燈管。白熱的管芯、飽和的氣體色、bloom 灑在幾乎看不見的薄霧上，落下時留下餘暉；
/// 強拍時一道電弧沿中線放電，經過的管子短暫過壓。
@MainActor
final class NeonTheme: GPUTheme {
    private struct Uniforms: BitwiseCopyable {
        /// 寬、高（pt）、每 pt 像素數、音訊時鐘
        var view: SIMD4<Float>
        /// 第一支管子的左界、間距、管半徑、中線到管口的距離（pt）
        var tube: SIMD4<Float>
        /// 管數、最長的管長（pt）、餘暉格數、電弧數
        var counts: SIMD4<Float>
        /// 光暈強度、動態強度、低頻、縮圖（1）
        var look: SIMD4<Float>
        var color0, color1, color2: SIMD4<Float>
        /// 每道電弧：前端位置 0...1、亮度、抖動的時間步、方向 × (種子 + 1)
        var arc0, arc1, arc2: SIMD4<Float>
    }

    private let context: GPUContext
    private let glow: GlowPass
    private let tubeRing: GPURing
    private let ghostRing: GPURing
    private var emission: (any MTLTexture)?
    private var beat = BeatField()
    private var strikes = StrikeSplitter()
    private var tubes = NeonTubes()
    private var settings = SceneSettings()

    init(context: GPUContext) {
        self.context = context
        glow = GlowPass(context: context)
        tubeRing = GPURing(device: context.device, label: "neon tubes")
        ghostRing = GPURing(device: context.device, label: "neon ghosts")
        // 還沒畫過、不知道尺寸之前先用常見視窗（402×155 pt）的管數前進狀態。
        tubes.resize(42)
    }

    var isAtRest: Bool { beat.isAtRest && tubes.isSettled }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        strikes.update(values: frame.values, beat: beat)
        tubes.update(frame: frame, beat: beat, strikes: strikes, amount: settings.effects.amount)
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

        let palette = luminous(settings.palette, saturation: 0.46, boost: 0.7, light: 0.62)
        func arc(_ index: Int) -> SIMD4<Float> {
            guard index < tubes.arcs.count, !pass.isThumbnail else { return .zero }
            let arc = tubes.arcs[index]
            return SIMD4(arc.head, arc.power, arc.age * 30, arc.direction * (arc.seed + 1))
        }
        let amount = settings.effects.amount
        let uniforms = Uniforms(
            view: SIMD4(size.x, size.y, pass.scale, Float(beat.time)),
            tube: SIMD4((size.x - usable) / 2, pitch, radius, mouth),
            counts: SIMD4(Float(count), reach, Float(NeonTubes.ghostRows), Float(pass.isThumbnail ? 0 : tubes.arcs.count)),
            look: SIMD4(0.6 + 0.4 * amount, amount, beat.bass, pass.isThumbnail ? 1 : 0),
            color0: SIMD4(palette.0, 1), color1: SIMD4(palette.1, 1), color2: SIMD4(palette.2, 1),
            arc0: arc(0), arc1: arc(1), arc2: arc(2))

        guard let halo = lightMap(pass, uniforms: uniforms, tubes: tubeBuffer, ghosts: ghostBuffer) else { return }
        let pipeline = context.renderPipeline(Self.source, fragment: "neon_sign", format: pass.target.pixelFormat)
        pass.fullscreen(pipeline, label: "neon sign") { encoder in
            encoder.setUniforms(uniforms, index: 0, vertex: false)
            encoder.setFragmentBuffer(tubeBuffer, offset: 0, index: 1)
            encoder.setFragmentBuffer(ghostBuffer, offset: 0, index: 2)
            encoder.setFragmentTexture(halo, index: 0)
        }
    }

    private func lightMap(_ pass: GPUPass, uniforms: Uniforms, tubes: any MTLBuffer, ghosts: any MTLBuffer) -> (any MTLTexture)? {
        let width = max(1, pass.width / 2), height = max(1, pass.height / 2)
        if emission?.width != width || emission?.height != height {
            emission = context.texture(width: width, height: height, format: .rgba16Float, label: "neon emission")
        }
        guard let emission else { return nil }
        let pipeline = context.renderPipeline(Self.source, fragment: "neon_emission", format: .rgba16Float)
        pass.fullscreen(pipeline, to: emission, label: "neon emission") { encoder in
            encoder.setUniforms(uniforms, index: 0, vertex: false)
            encoder.setFragmentBuffer(tubes, offset: 0, index: 1)
            encoder.setFragmentBuffer(ghosts, offset: 0, index: 2)
        }
        let levels = settings.quality == .low ? 4 : (settings.quality == .medium ? 5 : 6)
        return glow.blur(emission, commandBuffer: pass.commandBuffer, levels: levels, spread: 0.7)
    }

    private static let source = edgeMaskSource + """
    struct NeonUniforms {
        float4 view;    // 寬、高 pt、每 pt 像素數、音訊時鐘
        float4 tube;    // 左界、間距、管半徑、中線到管口
        float4 counts;  // 管數、最長管長、餘暉格數、電弧數
        float4 look;    // 光暈強度、動態強度、低頻、縮圖
        float4 color[3];
        float4 arc[3];  // 前端 0…1、亮度、時間步、方向 × (種子 + 1)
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

    inline NeonSample neon_sample(float2 p, constant NeonUniforms &u, const device float4 *tubes, const device float *ghosts) {
        NeonSample s;
        float index = clamp(floor((p.x - u.tube.x) / u.tube.y), 0.0, u.counts.x - 1);
        float4 tube = tubes[uint(index)];
        float dx = abs(p.x - (u.tube.x + (index + 0.5) * u.tube.y)), dy = abs(p.y - u.view.y * 0.5);
        float radius = u.tube.z, foot = u.tube.w + radius;
        // 過壓時管子裡的氣體多衝出去一點。
        float whole = u.counts.y * neon_envelope(index, u);
        float len = whole * min(1.0, tube.x * (1 + 0.09 * tube.y));
        s.color = palette3(u.color, u.counts.x > 1 ? index / (u.counts.x - 1) : 0);
        s.distance = length(float2(dx, dy - clamp(dy, foot, foot + len))) - radius;
        // 兩端跟著圓頭收：管芯在管口、管尾都是圓的。
        s.across = saturate(s.distance / radius + 1);
        s.along = len > 0.5 ? saturate((dy - foot) / len) : 0;
        s.charge = tube.y;
        s.surge = tube.z;
        s.height = tube.x;
        s.glass = length(float2(dx, dy - clamp(dy, foot, foot + whole))) - radius - 0.7;
        float slot = (p.x - u.tube.x) / u.tube.y - 0.5, near = floor(slot);
        float a = tubes[uint(clamp(near, 0.0, u.counts.x - 1))].x, b = tubes[uint(clamp(near + 1, 0.0, u.counts.x - 1))].x;
        s.inside = 1 - smoothstep(-0.35, 0.05, (dy - foot) / whole - mix(a, b, smoothstep(0.0, 1.0, slot - near)));
        float rows = u.counts.z, row = (dy - foot) / whole * rows - 0.5;
        float lower = clamp(floor(row), 0.0, rows - 1), upper = min(lower + 1, rows - 1);
        uint base = uint(index * rows);
        float g = mix(ghosts[base + uint(lower)], ghosts[base + uint(upper)], saturate(row - lower));
        g *= 1 - smoothstep(rows - 1.5, rows, row);
        s.ghost = g * step(-0.5, row) * exp(-1.9 * dx * dx / (radius * radius));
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

    // 沿中線的電弧：x 光核、y 較寬的電漿光。
    // 尺寸跟著上下兩排管口的距離縮放，大視窗與矮視窗的比例都一樣；以下長度以常見視窗（155 pt 高）為準。
    inline float2 neon_arc(float2 p, constant NeonUniforms &u) {
        float2 light = 0;
        float k = clamp(u.tube.w / 3.7, 0.45, 2.4);
        float left = u.tube.x / k, width = u.tube.y * u.counts.x / k, x = p.x / k, y = (p.y - u.view.y * 0.5) / k;
        if (abs(y) > 26 || x < left - 12 || x > left + width + 12) return light;
        float ends = smoothstep(left - 12, left + 10, x) * (1 - smoothstep(left + width - 10, left + width + 12, x));
        for (int i = 0; i < int(u.counts.w + 0.5); i++) {
            float4 a = u.arc[i];
            float along = a.w > 0 ? (x - left) / width : 1 - (x - left) / width;
            float behind = (a.x - along) * width;                 // 離前端多遠（後方為正）
            float body = smoothstep(-1.0, 5.0, behind) * exp(-max(behind, 0.0) / 95) * ends;
            float head = exp(-length(float2(behind, y * 1.2)) / 6) * ends;
            if (body + head < 0.004) continue;
            float seed = abs(a.w), now = floor(a.z), t = smoothstep(0.55, 1.0, a.z - now);
            float reach = 0.55 + 0.45 * exp(-max(behind, 0.0) / 60);
            float centre = mix(neon_path(x, now, seed), neon_path(x, now + 1, seed), t) * reach;
            float ahead = mix(neon_path(x + 0.6, now, seed), neon_path(x + 0.6, now + 1, seed), t) * reach;
            float slope = (ahead - centre) / 0.6;
            float d = abs(y - centre) / sqrt(1 + slope * slope);
            float side = mix(neon_path(x, now + 40, seed), neon_path(x, now + 41, seed), t) * 1.7 * reach;
            float d2 = abs(y - side) / sqrt(2.0);
            float power = a.y * body;
            light.x += power * (exp(-d * d / 0.42) + 0.45 * exp(-d2 * d2 / 0.2)) + a.y * head * head * 0.9;
            light.y += power * exp(-d / 2.4) + a.y * head * 0.6;
        }
        return light;
    }

    // 中線的電極軌：平常只有一點點電。
    inline float neon_rail(float2 p, constant NeonUniforms &u) {
        float left = u.tube.x, right = u.view.x - left, y = abs(p.y - u.view.y * 0.5);
        float ends = smoothstep(left - 4, left + 34, p.x) * (1 - smoothstep(right - 34, right + 4, p.x));
        return ends * exp(-y * y / 0.55);
    }

    fragment float4 neon_emission(FullscreenOut in [[stage_in]], constant NeonUniforms &u [[buffer(0)]],
                                  const device float4 *tubes [[buffer(1)]], const device float *ghosts [[buffer(2)]]) {
        float2 p = in.uv * u.view.xy;
        NeonSample s = neon_sample(p, u, tubes, ghosts);
        float body = saturate(0.5 - s.distance * u.view.z * 0.5);
        float power = 0.62 + 0.5 * s.surge * u.look.y + 1.5 * s.charge;
        float3 light = s.color * (body * power + s.ghost * 0.34 * (1 - body));
        float2 arc = neon_arc(p, u);
        float3 rail = palette3(u.color, (p.x - u.tube.x) / (u.tube.y * u.counts.x));
        light += mix(rail, float3(0.85, 0.93, 1.0), 0.45) * (arc.x * 2.4 + arc.y * 0.35);
        light += rail * neon_rail(p, u) * 0.4;
        return float4(light, 1);
    }

    fragment float4 neon_sign(FullscreenOut in [[stage_in]], constant NeonUniforms &u [[buffer(0)]],
                              const device float4 *tubes [[buffer(1)]], const device float *ghosts [[buffer(2)]],
                              texture2d<float> glow [[texture(0)]]) {
        float2 p = in.uv * u.view.xy;
        NeonSample s = neon_sample(p, u, tubes, ghosts);

        // 光暈灑在薄霧上：霧只調變光的濃淡，沒有光的地方完全透明。
        float mist = 0.72 + 0.62 * fbm(p * 0.017 + float2(u.view.w * 0.05, u.view.w * -0.03), 3);
        float3 halo = glow.sample(linearZero, in.uv).rgb * u.look.x * mix(mist, 1.0, u.look.w);
        // 管群裡面的光疊得最多：壓低一些，管子之間才留得住暗處，不會糊成一塊。
        halo = 1 - exp(-halo * mix(0.72, 0.3, s.inside));
        float haloA = max(halo.r, max(halo.g, halo.b)) * 0.9;
        float4 out = float4(halo, haloA);

        // 沒點亮的玻璃管：只有兩道極淡的邊線，附近有光時會跟著反光。
        float wall = saturate(1 - abs(s.glass + 0.35) * 1.6) * (1 - u.look.w);
        float side = p.x > u.tube.x + (floor((p.x - u.tube.x) / u.tube.y) + 0.5) * u.tube.y ? 0.42 : 0.68;
        float ends = smoothstep(0.0, 5.0, min(p.x - u.tube.x, u.view.x - u.tube.x - p.x) / u.tube.y + 0.6);
        float glassA = wall * (0.13 + 0.35 * haloA) * ends;
        out = float4(mix(float3(side), s.color, saturate(haloA * 2)) * glassA, glassA) + out * (1 - glassA);

        // 餘暉：留在原地、慢慢熄滅的氣體。
        float g = s.ghost * 0.62;
        out = float4(s.color * mix(0.78, 1.0, s.ghost) * g, g * 0.85) + out * (1 - g * 0.85);

        // 管身：中央亮、管壁飽和；管外一點深色讓淺色桌布上也有輪廓。
        float px = u.view.z;
        float rim = saturate(1 - s.distance / 1.3) * saturate(0.5 + s.distance * px) * 0.13 * (1 - u.look.w);
        out = float4(s.color * 0.22 * rim, rim) + out * (1 - rim);
        float body = saturate(0.5 - s.distance * px);
        float round_ = sqrt(saturate(1 - s.across * s.across * 0.92));
        float hot = saturate(1.0 - 0.5 * s.along + 0.45 * s.charge + 0.35 * s.surge) * mix(0.4, 1.0, saturate(s.height * 8));
        float3 gas = s.color * mix(0.72, 1.12, round_) * (1 + 0.35 * s.charge);
        // 管芯要細、帶一點氣體色：太寬太白的話，在淺色桌布上管子會像空心的外框。
        float core = exp(-s.across * s.across * mix(17.0, 5.0, saturate(s.charge))) * hot;
        float3 tube = softClip(mix(gas, mix(float3(1), s.color, 0.2 * (1 - saturate(s.charge))), saturate(core * 0.95)));
        out = float4(tube, 1) * body + out * (1 - body);

        float3 railColor = palette3(u.color, (p.x - u.tube.x) / (u.tube.y * u.counts.x));
        float rail = neon_rail(p, u) * 0.75;
        out = float4(railColor * rail, rail) + out * (1 - rail);
        float2 arc = neon_arc(p, u);
        float plasma = saturate(arc.y * 0.42), spark = saturate(arc.x);
        out = float4(mix(railColor, float3(1), 0.25) * plasma, plasma * 0.6) + out * (1 - plasma * 0.6);
        out = float4(float3(0.97, 0.99, 1.0) * spark, spark) + out * (1 - spark);
        return dither(min(out, 1.0) * edge_mask(p, u.view.xy, 10), in.position.xy);
    }
    """
}
