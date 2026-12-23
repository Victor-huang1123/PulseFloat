import Foundation
import Metal
import PulseFloatCore
import simd

/// 圓環放射：繞著封面的頻譜圓環。大鼓把當下的頻譜輪廓變成一圈往外飛散的波環，光線沿著放射方向流到視窗兩端，
/// 最響的放射線被甩出切線方向的火花；沒有封面時中央是一張黑膠唱片。
@MainActor
final class RadialTheme: GPUTheme {
    private struct Uniforms: BitwiseCopyable {
        /// 寬、高（pt）、每 pt 像素數、音訊時鐘
        var view: SIMD4<Float>
        /// 圓盤中心、半徑（pt）、圓環旋轉角
        var disc: SIMD4<Float>
        /// 放射線起點半徑、最長長度（pt）、脈動、動態強度
        var ring: SIMD4<Float>
        /// 歷史的小數相位、每列走幾 pt、縮圖（1）、低頻
        var flow: SIMD4<Float>
        /// 目前封面不透明度、上一張不透明度、目前是 App 圖示（1）、上一張是 App 圖示（1）
        var art: SIMD4<Float>
        var color0, color1, color2: SIMD4<Float>
        /// 大面積的光用的深一階配色（淺色配色鋪開才不會像白霧）
        var deep0, deep1, deep2: SIMD4<Float>
        /// 波環：前緣半徑（pt）、亮度、尾巴長度（pt）、保留
        var wave0, wave1, wave2, wave3: SIMD4<Float>
    }

    /// 一幀用到的幾何（pt）。
    private struct Geometry {
        var size: SIMD2<Float>
        var center: SIMD2<Float>
        var disc: Float
        var base: Float
        var reach: Float
        var spokes: Int
        var width: Float
    }

    private let context: GPUContext
    private let canvas: Canvas2D
    private let artwork: ArtworkTexture
    private let sparks = SparkPool(capacity: 180, seed: 0x2545_F491_4F6C_DD1D)
    private let historyRing: GPURing
    private let profileRing: GPURing
    private let blank: (any MTLTexture)?
    private var stage: (any MTLTexture)?
    private var beat = BeatField()
    private var strikes = StrikeSplitter()
    private var pulse = RadialPulse()
    private var values: [Float] = []
    private var peaks: [Float] = []
    private var settings = SceneSettings()
    private var colors = Palette(.aurora).simd
    private var deep = Palette(.aurora).simd
    /// 圓盤大小：0 是沒有圖片，1 是有圖片。
    private var artMix: Float = 0
    /// 最近一次繪製的尺寸；還沒畫過時用常見視窗，火花才有位置。
    private var lastSize = SIMD2<Float>(402, 155)

    init(context: GPUContext) {
        self.context = context
        canvas = Canvas2D(context: context)
        artwork = ArtworkTexture(context: context)
        historyRing = GPURing(device: context.device, label: "radial history")
        profileRing = GPURing(device: context.device, label: "radial wave profiles")
        blank = context.texture(width: 1, height: 1, format: .bgra8Unorm, usage: .shaderRead, label: "radial blank")
    }

    var isAtRest: Bool {
        beat.isAtRest && pulse.isSettled && sparks.isEmpty && artwork.isSettled && artMix == artTarget
    }

    private var artTarget: Float { artwork.current == nil ? 0 : 1 }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        colors = luminous(settings.palette, saturation: 0.38, boost: 0.5, light: 0.5)
        deep = luminous(settings.palette, saturation: 0.72, boost: 0.6, light: 0.4)
    }

    func setArtwork(_ next: CenterArtwork?) { artwork.set(next) }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        strikes.update(values: frame.values, beat: beat)
        values = frame.values
        peaks = frame.peaks
        pulse.update(frame: frame, beat: beat, strikes: strikes, amount: settings.effects.amount)
        artwork.update(dt: dt, duration: 0.35)
        artMix = approach(artMix, artTarget, dt: beat.dt, attack: 0.2, release: 0.2)
        if strikes.kick > 0 { throwSparks(strength: strikes.kick) }
        sparks.update(dt: beat.dt, gravity: 0, drag: 1.9)
    }

    // MARK: - 幾何

    private var rotation: Float { Float((beat.time * 0.11).truncatingRemainder(dividingBy: 2 * .pi)) }

    private func geometry(_ size: SIMD2<Float>) -> Geometry {
        let short = min(size.x, size.y)
        let amount = min(1.3, settings.effects.amount)
        // 脈動最多 3%：封面只是輕輕呼吸，不是彈跳。
        let disc = short * (0.215 + 0.04 * artMix) * (1 + 0.03 * pulse.spring * amount)
        let base = disc + max(1, short * 0.024)
        let reach = max(1, short * 0.462 - base)
        let spokes = min(80, max(6, Int(.pi * base / 2.95)))
        let width = max(0.7, min(3.4, .pi * base / Float(spokes) * 0.56))
        return Geometry(size: size, center: size / 2, disc: disc, base: base, reach: reach, spokes: spokes, width: width)
    }

    /// 側邊 side（−1 左、+1 右）第 index 根放射線的角度。
    private func angle(_ index: Int, side: Float, of count: Int) -> Float {
        -.pi / 2 + rotation + side * .pi * (Float(index) + 0.5) / Float(count)
    }

    /// 0...1 位置的顏色（已處理過淺色與暗色端）。
    private func color(_ t: Float) -> SIMD3<Float> {
        let x = BeatField.unit(t) * 2
        return x < 1 ? colors.0 + (colors.1 - colors.0) * x : colors.1 + (colors.2 - colors.1) * (x - 1)
    }

    /// 從最響的放射線末端，沿旋轉方向的切線甩出去。
    private func throwSparks(strength: Float) {
        let g = geometry(lastSize)
        guard g.size.y >= 60 else { return }
        let wanted = Int(11 * strength * settings.effects.amount)
        var tries = 0, made = 0
        while tries < 80 && made < wanted {
            tries += 1
            let index = min(g.spokes - 1, Int(sparks.random() * Float(g.spokes)))
            let value = StrikeSplitter.resample(values, index, of: g.spokes)
            guard value > 0.35 + 0.4 * sparks.random() else { continue }
            let a = angle(index, side: sparks.random() < 0.5 ? -1 : 1, of: g.spokes)
            let out = SIMD2(cos(a), sin(a)), along = SIMD2(-out.y, out.x)
            let speed = (95 + 150 * sparks.random()) * (0.6 + 0.5 * strength) * g.size.y / 155
            let velocity = along * speed * 0.7 + out * speed * sparks.random(0.6, 1.1)
            sparks.emit(at: g.center + out * (g.base + g.reach * value + 7), velocity: velocity, life: sparks.random(0.5, 1.05),
                        radius: sparks.random(0.7, 1.25), color: color(Float(index) / Float(g.spokes)))
            made += 1
        }
    }

    // MARK: - 繪製

    func encode(_ pass: GPUPass) {
        let size = pass.size
        if size != lastSize {
            sparks.removeAll()
            lastSize = size
        }
        let g = geometry(size)
        if stage?.width != pass.width || stage?.height != pass.height {
            stage = context.texture(width: pass.width, height: pass.height, format: .rgba16Float, label: "radial stage")
        }
        guard let stage, let history = historyRing.upload(pulse.history), let profiles = profileRing.upload(pulse.profiles) else { return }
        let uniforms = makeUniforms(pass, g)
        let art = artwork.current ?? blank, previous = artwork.previous ?? blank

        // 1 底層：往外流的光、波環的柔光、封面的環境光。
        let backdrop = context.renderPipeline(Self.source, fragment: "radial_backdrop", format: stage.pixelFormat)
        pass.fullscreen(backdrop, to: stage, label: "radial backdrop") { encoder in
            encoder.setUniforms(uniforms, index: 0, vertex: false)
            encoder.setFragmentBuffer(history, offset: 0, index: 1)
            encoder.setFragmentBuffer(profiles, offset: 0, index: 2)
            encoder.setFragmentTexture(art, index: 0)
            encoder.setFragmentTexture(previous, index: 1)
        }
        // 2 向量層：波環、放射線、火花，帶 bloom。
        canvas.begin(pass)
        if !pass.isThumbnail {
            drawWaves(g)
            sparks.draw(on: canvas, stretch: 0.055, glow: 2.2, alpha: 0.95)
        }
        drawSpokes(g, thumbnail: pass.isThumbnail)
        canvas.end(pass, to: stage, clear: false, bloom: 0.55 + 0.25 * settings.effects.amount, haze: 0.85, spread: 0.5)
        // 3 往視窗邊緣淡出，再把封面圓盤放在最上面。
        let front = context.renderPipeline(Self.source, fragment: "radial_front", format: pass.target.pixelFormat)
        pass.fullscreen(front, label: "radial front") { encoder in
            encoder.setUniforms(uniforms, index: 0, vertex: false)
            encoder.setFragmentTexture(art, index: 0)
            encoder.setFragmentTexture(previous, index: 1)
            encoder.setFragmentTexture(stage, index: 2)
        }
    }

    private func makeUniforms(_ pass: GPUPass, _ g: Geometry) -> Uniforms {
        func wave(_ index: Int) -> SIMD4<Float> {
            guard index < pulse.waves.count, !pass.isThumbnail else { return .zero }
            let wave = pulse.waves[index], left = 1 - wave.progress
            return SIMD4(front(wave, g), wave.strength * left * left, 16 + 46 * wave.progress, 0)
        }
        let progress = artwork.progress, eased = progress * progress * (3 - 2 * progress)
        return Uniforms(
            view: SIMD4(g.size.x, g.size.y, pass.scale, Float(beat.time)),
            disc: SIMD4(g.center.x, g.center.y, g.disc, rotation),
            ring: SIMD4(g.base, g.reach, pulse.spring, settings.effects.amount),
            flow: SIMD4(pulse.phase, g.size.x * 0.5 / Float(RadialPulse.historyRows), pass.isThumbnail ? 1 : 0, beat.bass),
            art: SIMD4(artwork.current == nil ? 0 : eased, artwork.previous == nil ? 0 : 1 - eased,
                       artwork.kind == .appIcon ? 1 : 0, artwork.previousKind == .appIcon ? 1 : 0),
            color0: SIMD4(colors.0, 1), color1: SIMD4(colors.1, 1), color2: SIMD4(colors.2, 1),
            deep0: SIMD4(deep.0, 1), deep1: SIMD4(deep.1, 1), deep2: SIMD4(deep.2, 1),
            wave0: wave(0), wave1: wave(1), wave2: wave(2), wave3: wave(3))
    }

    /// 波環前緣的半徑：從放射線的中段出發，走到視窗兩端以外。
    private func front(_ wave: RadialPulse.Wave, _ g: Geometry) -> Float {
        g.base + g.reach * 0.55 + (g.size.x * 0.5 - g.base) * wave.travel * (0.45 + 0.55 * min(1.1, settings.effects.amount))
    }

    /// 飛散的波環：每根放射線的「回聲」，長度就是打鼓那一刻的頻譜高度。
    private func drawWaves(_ g: Geometry) {
        var w = 0
        while w < pulse.waves.count {
            let wave = pulse.waves[w]
            let radius = front(wave, g), left = 1 - wave.progress
            let spread = radius / g.base
            var index = 0
            while index < g.spokes {
                let t = (Float(index) + 0.5) / Float(g.spokes)
                let height = wave.height(at: t)
                // 每一段在不同時刻熄滅，波環是散開的，不是整圈一起變暗。
                let order = (Float(index) * 0.618_034).truncatingRemainder(dividingBy: 1)
                let life = min(1, max(0, (left - 0.45 * order) / 0.45))
                let alpha = wave.strength * life * (0.2 + 0.8 * height)
                if alpha > 0.015 {
                    let outer = radius + 9 * height, length = (1.5 + 0.62 * g.reach * height) * (0.45 + 0.55 * life)
                    let tint = lifted(color(t), 0.12)
                    var side: Float = -1
                    while side <= 1 {
                        let a = angle(index, side: side, of: g.spokes), direction = SIMD2(cos(a), sin(a))
                        let tip = g.center + direction * outer
                        let edge = Self.edge(tip, g.size)
                        if edge > 0.01 {
                            canvas.line(from: g.center + direction * (outer - length), to: tip, width: g.width * 0.5,
                                        endWidth: g.width * min(1.7, 0.75 + 0.2 * spread), color: SIMD4(tint, 0),
                                        endColor: SIMD4(tint, alpha * edge * 0.9), glow: 0.9 * edge, additive: 0.15)
                        }
                        side += 2
                    }
                }
                index += 1
            }
            w += 1
        }
    }

    /// 波環靠近視窗邊緣時提早淡出。
    private static func edge(_ p: SIMD2<Float>, _ size: SIMD2<Float>) -> Float {
        let x = min(p.x, size.x - p.x) / 46, y = min(p.y, size.y - p.y) / 15
        let ex = min(1, max(0, x)), ey = min(1, max(0, y))
        return ex * ex * (3 - 2 * ex) * ey * ey * (3 - 2 * ey)
    }

    private func drawSpokes(_ g: Geometry, thumbnail: Bool) {
        var index = 0
        while index < g.spokes {
            let t = (Float(index) + 0.5) / Float(g.spokes)
            let value = StrikeSplitter.resample(values, index, of: g.spokes), peak = StrikeSplitter.resample(peaks, index, of: g.spokes)
            let base = color(t), tip = lifted(base, 0.08 + 0.4 * value * value)
            var side: Float = -1
            while side <= 1 {
                let a = angle(index, side: side, of: g.spokes), direction = SIMD2(cos(a), sin(a))
                // 橫向空間比較多：轉到左右兩側的放射線可以長一點。
                let stretch = 1 + 0.4 * abs(direction.x) * abs(direction.x) * abs(direction.x) * min(1, g.size.x / g.size.y - 1)
                let length = max(g.width * 0.4, value * g.reach * stretch)
                let from = g.center + direction * (g.base + g.width * 0.5), to = from + direction * length
                if !thumbnail {
                    // 細細的深色襯底：淺色桌布上也看得到淡色的放射線。
                    canvas.line(from: from, to: to, width: g.width + 1.5, color: SIMD4(base * 0.3, 0.16))
                }
                canvas.line(from: from, to: to, width: g.width, color: SIMD4(base, 0.82), endColor: SIMD4(tip, 1), glow: 0.3 + 0.6 * value)
                if !thumbnail {
                    let dot = g.center + direction * (g.base + g.width * 1.9 + max(length, peak * g.reach * stretch))
                    canvas.circle(center: dot, radius: g.width * 0.42, color: SIMD4(lifted(base, 0.2), 0.45 + 0.4 * peak), glow: 0.4 * peak)
                }
                side += 2
            }
            index += 1
        }
    }

    private static let source = edgeMaskSource + """
    struct RadialUniforms {
        float4 view;   // 寬、高 pt、每 pt 像素數、音訊時鐘
        float4 disc;   // 中心、半徑 pt、旋轉角
        float4 ring;   // 放射線起點半徑、最長長度、脈動、動態強度
        float4 flow;   // 歷史相位、每列 pt、縮圖、低頻
        float4 art;    // 目前／上一張不透明度、目前／上一張是 App 圖示
        float4 color[3];
        float4 deep[3];
        float4 wave[4]; // 前緣半徑、亮度、尾巴長度
    };

    // 半圈位置：0 是低音（跟著圓環轉），1 是高音，左右對稱。
    inline float radial_position(float2 q, constant RadialUniforms &u) {
        float a = atan2(q.y, q.x) - u.disc.w + PI * 0.5;
        a -= TAU * floor(a / TAU + 0.5);
        return abs(a) / PI;
    }

    inline float radial_profile(const device float *h, float t, int wave) {
        const int cols = \(RadialPulse.angles);
        float x = clamp(t * cols - 0.5, 0.0, float(cols - 1));
        int x0 = int(x), x1 = min(x0 + 1, cols - 1);
        return mix(h[wave * cols + x0], h[wave * cols + x1], smoothstep(0.0, 1.0, x - x0));
    }

    inline float radial_history(const device float *h, float t, float row) {
        const int cols = \(RadialPulse.angles), rows = \(RadialPulse.historyRows);
        float x = clamp(t * cols - 0.5, 0.0, float(cols - 1)), y = clamp(row, 0.0, float(rows - 1));
        int x0 = int(x), y0 = int(y), x1 = min(x0 + 1, cols - 1), y1 = min(y0 + 1, rows - 1);
        float fx = smoothstep(0.0, 1.0, x - x0), fy = y - y0;
        return mix(mix(h[y0 * cols + x0], h[y0 * cols + x1], fx), mix(h[y1 * cols + x0], h[y1 * cols + x1], fx), fy);
    }

    // 圖片在圓盤座標 q（−1…1）的顏色；App 圖示保留形狀、不裁切。
    inline float4 radial_picture(texture2d<float> image, float2 q, float icon) {
        float2 uv = q * (icon > 0.5 ? 0.8 : 0.5) + 0.5;
        // 先取樣再裁切：提早 return 會讓邊界上的導數（mip 等級）未定義，圖示四周會出現細線。
        float4 c = image.sample(mipClamp, uv);
        return c * (icon > 0.5 ? step(abs(uv.x - 0.5), 0.5) * step(abs(uv.y - 0.5), 0.5) : 1.0);
    }

    // 封面邊緣往外投射的環境光（像電視背後的情境燈）。
    inline float3 radial_ambient(texture2d<float> art, texture2d<float> previous, float2 dir, constant RadialUniforms &u) {
        float3 own = palette3(u.color, radial_position(dir, u));
        float2 uv = dir * 0.36 + 0.5;
        float level = max(0.0, log2(float(art.get_width())) - 2.6), before = max(0.0, log2(float(previous.get_width())) - 2.6);
        float4 now = art.sample(mipClamp, uv, metal::level(level)), old = previous.sample(mipClamp, uv, metal::level(before));
        float weight = u.art.x * (1 - u.art.z) * 0.7, weightOld = u.art.y * (1 - u.art.w) * 0.7;
        float3 c = mix(own, now.rgb, weight);
        return mix(c, old.rgb, weightOld);
    }

    fragment float4 radial_backdrop(FullscreenOut in [[stage_in]], constant RadialUniforms &u [[buffer(0)]], const device float *history [[buffer(1)]],
                                    const device float *profiles [[buffer(2)]], texture2d<float> art [[texture(0)]],
                                    texture2d<float> previous [[texture(1)]]) {
        float2 q = in.uv * u.view.xy - u.disc.xy;
        float r = length(q);
        float2 dir = q / max(r, 1e-3);
        float t = radial_position(q, u);
        float3 own = palette3(u.color, t);

        // 封面的光貼著圓盤，打鼓時往外推一點。
        float outside = max(0.0, r - u.disc.z);
        float width = u.disc.z * (0.42 + 0.16 * max(0.0, u.ring.z) * u.ring.w);
        float ambient = exp(-outside / width) * (0.42 + 0.16 * u.flow.w + 0.2 * max(0.0, u.ring.z) * u.ring.w);
        float3 light = radial_ambient(art, previous, dir, u) * ambient;
        float alpha = ambient * 0.8;
        if (u.flow.z > 0.5) return float4(light, alpha);

        // 大面積的光往上下與兩端都要早早淡出，視窗的矩形才不會顯現。
        float3 broad = palette3(u.deep, t);
        float beyond = max(0.0, r - u.ring.x);
        float away = smoothstep(0.5, 0.22, abs(q.y) / u.view.y) * smoothstep(0.5, 0.3, abs(q.x) / u.view.x);

        // 光線：每個頻段的強度沿半徑往外流，離圓環越遠看到的是越早之前的聲音。
        float ray = radial_history(history, t, beyond / u.flow.y - u.flow.x);
        float fine = vnoise(float2(t * 74, 3.7)), wide = vnoise(float2(t * 19, u.view.w * 0.22));
        ray *= smoothstep(0.25, 0.95, fine * 0.55 + wide * 0.6) * exp(-beyond / (u.view.x * 0.17)) * (0.5 + 0.5 * u.ring.w) * away;
        ray = 0.62 * (1 - exp(-ray * 1.15));
        light = broad * ray + light * (1 - ray);
        alpha = ray + alpha * (1 - ray);

        // 靜止時也在的同心細線；波環掃過時被點亮，像水面。
        float lit = 0, crest = 0;
        for (int k = 0; k < 4; k++) {
            float4 w = u.wave[k];
            if (w.y < 0.004) continue;
            // 前緣跟著打鼓那一刻的頻譜輪廓起伏。
            float height = radial_profile(profiles, t, k);
            float behind = w.x + 9 * height - r;
            float body = behind > 0 ? exp(-behind / (w.z * (0.35 + 0.9 * height))) : exp(-behind * behind / 5);
            lit = max(lit, w.y * body * (0.35 + 0.65 * height));
            crest = max(crest, w.y * exp(-behind * behind / 0.55) * (0.25 + 0.75 * height));
        }
        lit *= away;
        float glow = 0.42 * lit;
        light = broad * glow + light * (1 - glow);
        alpha = glow + alpha * (1 - glow);
        float orbit = 0;
        for (int k = 0; k < 3; k++) {
            float radius = u.disc.z * (1.95 + 0.92 * k + 0.12 * k * k), off = r - radius;
            orbit = max(orbit, exp(-off * off / 0.18) * (0.2 - 0.045 * k));
        }
        orbit *= away * (1 + 3.2 * lit);
        float line = saturate(orbit + 0.55 * crest * smoothstep(0.5, 0.36, abs(q.y) / u.view.y) * smoothstep(0.5, 0.36, abs(q.x) / u.view.x));
        light = mix(own, float3(1), 0.25 * crest) * line + light * (1 - line);
        alpha = line + alpha * (1 - line);
        return float4(light, alpha);
    }

    // 沒有封面時的黑膠唱片（q 為 −1…1）。
    inline float3 radial_vinyl(float2 q, constant RadialUniforms &u) {
        float r = length(q), a = atan2(q.y, q.x);
        float3 base = float3(0.045, 0.05, 0.07);
        // 溝紋：細到接近一個像素時自動淡掉，不會出現摩爾紋。
        float px = 1.0 / max(1.0, u.disc.z * u.view.z);
        float groove = sin(r * 130) * (1 - smoothstep(0.006, 0.016, px)) + 0.6 * sin(r * 47);
        float track = smoothstep(0.02, 0.0, abs(r - 0.62)) + smoothstep(0.02, 0.0, abs(r - 0.8));
        base += 0.012 * groove - 0.02 * track;
        // 兩道對角的反光隨時鐘微微搖擺。
        float sway = a - 0.75 - 0.22 * sin(u.view.w * 0.7);
        float sheen = pow(abs(cos(sway)), 26.0) + 0.45 * pow(abs(cos(sway + 1.15)), 40.0);
        float3 tint = palette3(u.color, 0.5 + 0.5 * cos(a - u.disc.w));
        base += tint * sheen * smoothstep(0.34, 0.6, r) * (0.34 + 0.05 * groove);
        // 中央標籤。
        float label = 1 - smoothstep(0.36 - px, 0.36 + px, r);
        float3 paper = palette3(u.color, saturate(0.5 + 0.62 * dot(q / 0.36, float2(cos(u.disc.w), sin(u.disc.w)) * 0.8)));
        paper *= 0.78 + 0.2 * saturate(1 - r / 0.36) + 0.18 * max(0.0, u.ring.z);
        paper *= 1 - 0.28 * smoothstep(0.018, 0.0, abs(r - 0.25));
        base = mix(base, paper, label);
        return mix(base, float3(0.02), 1 - smoothstep(0.05 - px, 0.05 + px, r));
    }

    fragment float4 radial_front(FullscreenOut in [[stage_in]], constant RadialUniforms &u [[buffer(0)]],
                                 texture2d<float> art [[texture(0)]], texture2d<float> previous [[texture(1)]], texture2d<float> stage [[texture(2)]]) {
        float2 p = in.uv * u.view.xy;
        float4 out = stage.sample(linearClamp, in.uv);
        out.rgb = softClip(out.rgb);
        out = saturate(out) * edge_mask(p, u.view.xy, 9);
        float2 q = p - u.disc.xy;
        float r = length(q), R = u.disc.z, px = u.view.z;
        if (r < R + 8) {
            // 圓盤浮在圓環上方的影子。
            float shadow = 0.42 * exp(-max(0.0, r - R) / 1.8) * (1 - u.flow.z);
            out = float4(0, 0, 0, shadow) + out * (1 - shadow);
            float2 n = q / R;
            float3 face = radial_vinyl(n, u);
            // App 圖示放在黑膠的深色玻璃上，先把標籤壓暗。
            float icon = u.art.x * u.art.z + u.art.y * u.art.w;
            face = mix(face, float3(0.05, 0.055, 0.075) + 0.05 * (1 - dot(n, n)), icon);
            float4 old = radial_picture(previous, n, u.art.w) * u.art.y;
            face = old.rgb + face * (1 - old.a);
            float4 now = radial_picture(art, n, u.art.z) * u.art.x;
            face = now.rgb + face * (1 - now.a);
            // 邊緣略暗、左上略亮：像一片有厚度的圓鏡。
            face *= 1 - 0.26 * smoothstep(0.8, 1.0, r / R);
            face += 0.05 * saturate(dot(n, float2(-0.55, -0.83))) * smoothstep(0.2, 1.0, r / R);
            float cover = saturate(0.5 - (r - R) * px);
            out = float4(face, 1) * cover + out * (1 - cover);
            // 金屬細邊與繞行的亮點。
            float a = atan2(q.y, q.x);
            float width = max(0.55, R * 0.018);
            float line = saturate(0.5 + (width - abs(r - R + width)) * px);
            float lag = a - u.view.w * 0.9;
            lag = -(lag - TAU * ceil(lag / TAU));                  // 亮點後方的角度 0…2π
            float comet = exp(-lag * 1.5) + exp(-(TAU - lag) * 14);
            float3 rim = mix(palette3(u.color, radial_position(q, u)), float3(1), saturate(comet * 0.85));
            float ra = line * saturate(0.55 + 0.45 * comet);
            out = float4(rim, 1) * ra + out * (1 - ra);
        }
        return dither(out, in.position.xy);
    }
    """
}
