import Foundation
import Metal
import PulseFloatCore
import simd

/// 圓環放射：繞著封面的頻譜圓環。大鼓把當下的頻譜輪廓變成一圈往外飛散的波環，光線沿著放射方向流到視窗兩端，
/// 最響的放射線末端飄出幾顆餘燼；沒有封面時中央是一張黑膠唱片。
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
        /// 畫質 0...2、半圈的放射線數
        var look: SIMD4<Float>
        var color0, color1, color2, color3, color4: SIMD4<Float>
        /// 波環：前緣半徑（pt）、亮度、尾巴長度（pt）、整圈波環（1）或只有細紋（0）
        var wave0, wave1, wave2, wave3: SIMD4<Float>
        /// 張力、放射線甩開、玻璃感、是否正在演出
        var drop: SIMD4<Float>
        var halo0, halo1, halo2: SIMD4<Float>
    }

    /// 一幀用到的幾何（pt）。
    struct Geometry {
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
    private let embers = SparkPool(capacity: 140, seed: 0x2545_F491_4F6C_DD1D)
    private let historyRing: GPURing
    private let profileRing: GPURing
    private let blank: (any MTLTexture)?
    private var stage: (any MTLTexture)?
    private var beat = BeatField()
    private var pulse = RadialPulse()
    private var drop = RadialDrop()
    private var values: [Float] = []
    private var peaks: [Float] = []
    private var settings = SceneSettings()
    private var palette = VividPalette(.aurora)
    /// 最近一下 hi-hat 的亂數：決定哪幾顆光點閃。
    private var glintSeed: Float = 0
    /// 圓盤大小：0 是沒有圖片，1 是有圖片。
    private var artMix: Float = 0
    /// 最近一次繪製的尺寸；還沒畫過時用常見視窗，餘燼才有位置。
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
        beat.isAtRest && pulse.isSettled && embers.isEmpty && artwork.isSettled && artMix == artTarget && !drop.isActive
    }

    private var artTarget: Float { artwork.current == nil ? 0 : 1 }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        palette = VividPalette(settings.palette)
    }

    func setArtwork(_ next: CenterArtwork?) { artwork.set(next) }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        values = frame.values
        peaks = frame.peaks
        pulse.update(frame: frame, beat: beat, amount: settings.effects.amount)
        drop.update(beat, amount: settings.effects.amount)
        artwork.update(dt: dt, duration: 0.35)
        artMix = approach(artMix, artTarget, dt: beat.dt, attack: 0.2, release: 0.2)
        if let hit = beat.kickHit { throwEmbers(strength: hit.strength) }
        if beat.dropHit != nil {
            var burst = 0
            while burst < 4 { throwEmbers(strength: 1); burst += 1 }
        }
        if let hit = beat.snapHit { glintSeed = hit.seed }
        // 熱空氣讓餘燼慢慢往上飄。
        embers.update(dt: beat.dt, gravity: -16, drag: 2.1)
    }

    // MARK: - 幾何

    /// 每秒約 0.11 弧度。shader 裡隨時鐘擺動、繞行的部分也取六小時整數圈，時鐘回到 0 時不會跳。
    private var rotation: Float { drop.isActive ? Float(beat.angle(0.11)) + drop.spin : Float(beat.angle(0.11)) }

    private func geometry(_ size: SIMD2<Float>) -> Geometry {
        let short = min(size.x, size.y)
        let amount = min(1.3, settings.effects.amount)
        // 脈動最多 3%：封面只是輕輕呼吸，不是彈跳。
        let disc = short * (0.215 + 0.04 * artMix) * (1 + 0.03 * pulse.spring * amount)
        let base = disc + max(1, short * 0.024)
        let reach = max(1, short * 0.462 - base)
        let spokes = min(80, max(6, Int(.pi * base / 2.95)))
        let width = max(0.7, min(3.4, .pi * base / Float(spokes) * 0.56))
        guard drop.isActive else { return Geometry(size: size, center: size / 2, disc: disc, base: base, reach: reach, spokes: spokes, width: width) }
        // 根數與粗細照平常的大小算：封面彈大時放射線才不會忽多忽少。
        let popped = disc * drop.pop, gap = max(1, short * 0.024) * (1 - 0.45 * drop.squeeze) + short * 0.05 * drop.glass
        return Geometry(size: size, center: size / 2, disc: popped, base: popped + gap, reach: max(1, short * 0.462 - base) * (1 - 0.7 * drop.squeeze),
                        spokes: spokes, width: width * (1 + 0.25 * max(0, drop.open)))
    }

    /// 側邊 side（−1 左、+1 右）第 index 根放射線的角度。
    private func angle(_ index: Int, side: Float, of count: Int) -> Float {
        -.pi / 2 + rotation + side * .pi * (Float(index) + 0.5) / Float(count)
    }

    /// 這根放射線的長度（pt）。橫向空間比較多：轉到左右兩側的可以長一點。
    private func spokeLength(_ value: Float, _ direction: SIMD2<Float>, _ g: Geometry) -> Float {
        let x = abs(direction.x), stretch = 1 + 0.4 * x * x * x * min(1, g.size.x / g.size.y - 1)
        let normal = max(g.width * 0.4, value * g.reach * stretch)
        guard drop.open != 0 else { return normal }
        // 爆點：甩到貼著視窗內側的橢圓（以彎過去之後的末端方向算），仍依頻譜有長有短。
        let bend = SIMD2(cos(drop.twist), -sin(drop.twist))
        let end = SIMD2(direction.x * bend.x - direction.y * bend.y, direction.x * bend.y + direction.y * bend.x)
        let rim = 1 / max(1e-4, simd_length(end / (g.size * 0.5 - SIMD2(g.size.x * 0.03, g.size.y * 0.035))))
        return max(g.width * 0.4, normal + (max(0, rim - g.base) * (0.32 + 0.68 * value.squareRoot()) - normal) * drop.open)
    }

    /// 餘燼從最響的放射線末端脫落：往外、也被圓環的轉動帶向切線方向。重拍一把，輕拍只有一兩顆。
    private func throwEmbers(strength: Float) {
        let g = geometry(lastSize)
        guard g.size.y >= 60 else { return }
        let plenty: Float = settings.quality == .low ? 6 : (settings.quality == .medium ? 11 : 16)
        let wanted = Int((plenty * strength * strength * settings.effects.amount + 0.8).rounded())
        var tries = 0, made = 0
        while tries < 80 && made < wanted {
            tries += 1
            let index = min(g.spokes - 1, Int(embers.random() * Float(g.spokes)))
            let value = BeatField.resample(values, index, of: g.spokes)
            guard value > 0.3 + 0.4 * embers.random() else { continue }
            let a = angle(index, side: embers.random() < 0.5 ? -1 : 1, of: g.spokes)
            let out = SIMD2(cos(a), sin(a)), along = SIMD2(-out.y, out.x)
            // 正上與正下離視窗邊緣太近，還沒看清楚就飛出去了。
            guard abs(out.x) > 0.3 else { continue }
            let speed = (60 + 140 * embers.random()) * (0.45 + 0.55 * strength) * g.size.y / 155
            embers.emit(at: g.center + out * (g.base + g.width + spokeLength(value, out, g)),
                        velocity: (out * embers.random(0.75, 1.1) + along * embers.random(0.1, 0.6)) * speed,
                        life: embers.random(0.6, 1.3), radius: embers.random(0.85, 1.65) * max(0.7, min(2, g.size.y / 155)),
                        color: palette.color(at: Float(index) / Float(g.spokes)))
            made += 1
        }
    }

    // MARK: - 繪製

    func encode(_ pass: GPUPass) {
        let size = pass.size
        if size != lastSize {
            embers.removeAll()
            lastSize = size
        }
        let g = geometry(size)
        let format: MTLPixelFormat = settings.quality == .low ? .bgra8Unorm : .rgba16Float
        if stage?.width != pass.width || stage?.height != pass.height || stage?.pixelFormat != format {
            stage = context.texture(width: pass.width, height: pass.height, format: format, label: "radial stage")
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
        // 2 向量層：波環、放射線、餘燼，帶 bloom；低畫質的光暈由底層直接算，省下整條模糊鏈。
        canvas.begin(pass)
        if !pass.isThumbnail { drawWaves(g) }
        if drop.squeeze > 0, !pass.isThumbnail { drop.drawInflow(on: canvas, g, rotation: rotation, palette: palette, count: settings.quality == .low ? 32 : 64) }
        drawSpokes(g, thumbnail: pass.isThumbnail)
        if !pass.isThumbnail { drawEmbers(g) }
        canvas.end(pass, to: stage, clear: false, bloom: settings.quality == .low ? 0 : 0.55 + 0.25 * settings.effects.amount, haze: 0.95, spread: 0.5)
        // 3 往視窗邊緣淡出，再把封面圓盤放在最上面。
        let front = context.renderPipeline(Self.source, fragment: "radial_front", format: pass.target.pixelFormat)
        pass.fullscreen(front, label: "radial front") { encoder in
            encoder.setUniforms(uniforms, index: 0, vertex: false)
            encoder.setFragmentBuffer(history, offset: 0, index: 1)
            encoder.setFragmentTexture(art, index: 0)
            encoder.setFragmentTexture(previous, index: 1)
            encoder.setFragmentTexture(stage, index: 2)
        }
    }

    private func makeUniforms(_ pass: GPUPass, _ g: Geometry) -> Uniforms {
        func wave(_ index: Int) -> SIMD4<Float> {
            guard index < pulse.waves.count, !pass.isThumbnail else { return .zero }
            let wave = pulse.waves[index], left = 1 - wave.progress
            return SIMD4(front(wave, g), wave.strength * left * left, 16 + 46 * wave.progress, wave.isRing ? 1 : 0)
        }
        let progress = artwork.progress, eased = progress * progress * (3 - 2 * progress)
        return Uniforms(
            view: SIMD4(g.size.x, g.size.y, pass.scale, Float(beat.time)),
            disc: SIMD4(g.center.x, g.center.y, g.disc, rotation),
            ring: SIMD4(g.base, g.reach, pulse.spring, settings.effects.amount),
            flow: SIMD4(pulse.phase, g.size.x * 0.5 / Float(RadialPulse.historyRows), pass.isThumbnail ? 1 : 0, beat.bass),
            art: SIMD4(artwork.current == nil ? 0 : eased, artwork.previous == nil ? 0 : 1 - eased,
                       artwork.kind == .appIcon ? 1 : 0, artwork.previousKind == .appIcon ? 1 : 0),
            look: SIMD4(settings.quality == .low ? 0 : (settings.quality == .medium ? 1 : 2), Float(g.spokes), 0, 0),
            color0: palette.stops.0, color1: palette.stops.1, color2: palette.stops.2, color3: palette.stops.3, color4: palette.stops.4,
            wave0: wave(0), wave1: wave(1), wave2: wave(2), wave3: wave(3),
            drop: SIMD4(drop.squeeze, max(0, drop.open), drop.glass, drop.isActive ? 1 : 0),
            halo0: drop.ring(0, size: g.size, disc: g.disc), halo1: drop.ring(1, size: g.size, disc: g.disc), halo2: drop.ring(2, size: g.size, disc: g.disc))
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
            w += 1
            guard wave.isRing else { continue }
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
                    let tint = VividPalette.pure(palette.color(at: t), 1.2)
                    var side: Float = -1
                    while side <= 1 {
                        let a = angle(index, side: side, of: g.spokes), direction = SIMD2(cos(a), sin(a))
                        let tip = g.center + direction * outer
                        let edge = Self.edge(tip, g.size)
                        if edge > 0.01 {
                            canvas.line(from: g.center + direction * (outer - length), to: tip, width: g.width * 0.5,
                                        endWidth: g.width * min(1.5, 0.75 + 0.2 * spread), color: SIMD4(tint, 0),
                                        endColor: SIMD4(tint, min(1, alpha * edge)), glow: 0.9 * edge)
                        }
                        side += 2
                    }
                }
                index += 1
            }
        }
    }

    /// 波環靠近視窗邊緣時提早淡出。
    static func edge(_ p: SIMD2<Float>, _ size: SIMD2<Float>) -> Float {
        let x = min(p.x, size.x - p.x) / 46, y = min(p.y, size.y - p.y) / 15
        let ex = min(1, max(0, x)), ey = min(1, max(0, y))
        return ex * ex * (3 - 2 * ex) * ey * ey * (3 - 2 * ey)
    }

    private func drawSpokes(_ g: Geometry, thumbnail: Bool) {
        // hi-hat：高音端外圈的光點輪流閃一下。
        let glint = beat.snap * min(1.2, settings.effects.amount)
        var index = 0
        while index < g.spokes {
            let t = (Float(index) + 0.5) / Float(g.spokes)
            let value = BeatField.resample(values, index, of: g.spokes), peak = BeatField.resample(peaks, index, of: g.spokes)
            // 根部深、末端亮：不用描邊，在淺色桌布上也分得出一根一根。
            let base = palette.color(at: t), root = VividPalette.pure(base, 1.7) * (palette.neutral ? 0.6 : 0.82)
            let tip = lifted(base, (0.08 + 0.26 * value * value) * (palette.neutral ? 0.4 : 1))
            let order = (Float(index) * 0.618_034 + glintSeed).truncatingRemainder(dividingBy: 1)
            let spark = glint * min(1, max(0, (t - 0.45) / 0.25)) * (order < 0.4 ? 1 : 0)
            var side: Float = -1
            while side <= 1 {
                let a = angle(index, side: side, of: g.spokes), direction = SIMD2(cos(a), sin(a))
                let length = spokeLength(value, direction, g)
                let from = g.center + direction * (g.base + g.width * 0.5), to = from + direction * length
                if drop.twist != 0 {
                    drop.drawSwirl(on: canvas, g, angle: a, length: length, root: root, tip: tip, value: value, ghosts: settings.quality == .low ? 0 : 2)
                } else {
                    canvas.line(from: from, to: to, width: g.width, color: SIMD4(root, 0.95), endColor: SIMD4(tip, 1), glow: 0.3 + 0.6 * value)
                }
                let shown = 1 - drop.swirl
                if !thumbnail, shown > 0 {
                    let outward = SIMD2(cos(a - drop.twist), sin(a - drop.twist))
                    let dot = g.center + outward * (g.base + g.width * 1.9 + max(length, spokeLength(peak, direction, g)))
                    canvas.circle(center: dot, radius: g.width * (0.42 + 0.34 * spark), color: SIMD4(lifted(base, 0.5 * spark), min(1, 0.55 + 0.4 * peak + spark) * shown),
                                  glow: (0.4 * peak + 2.4 * spark) * shown)
                }
                side += 2
            }
            index += 1
        }
    }

    /// 餘燼：小而圓、帶著光暈，由熱轉冷、越來越小。尾巴只有一兩個像素，看起來是在飄，不是刮痕。
    private func drawEmbers(_ g: Geometry) {
        var index = 0
        while index < embers.sparks.count {
            let ember = embers.sparks[index]
            index += 1
            let left = ember.life / ember.maxLife, fade = ember.brightness(fadeIn: 0.05) * Self.edge(ember.position, g.size)
            guard fade > 0.01 else { continue }
            let hot = max(0, left * 2 - 1), cold = max(0, 1 - left * 2)
            let tint = lifted(VividPalette.pure(ember.color, 1.2 + 0.8 * cold), 0.4 * hot), radius = ember.radius * (0.45 + 0.55 * left)
            canvas.line(from: ember.position - ember.velocity * min(0.012, ember.maxLife - ember.life), to: ember.position, width: radius, endWidth: radius * 2,
                        color: SIMD4(ember.color, 0), endColor: SIMD4(tint, fade), glow: 1 + 3 * left)
        }
    }

    static let source = GPUShader(VividPalette.msl + RadialDrop.shader + """
    struct RadialUniforms {
        float4 view;   // 寬、高 pt、每 pt 像素數、音訊時鐘
        float4 disc;   // 中心、半徑 pt、旋轉角
        float4 ring;   // 放射線起點半徑、最長長度、脈動、動態強度
        float4 flow;   // 歷史相位、每列 pt、縮圖、低頻
        float4 art;    // 目前／上一張不透明度、目前／上一張是 App 圖示
        float4 look;   // 畫質 0…2、半圈的放射線數
        float4 color[5];
        float4 wave[4]; // 前緣半徑、亮度、尾巴長度、整圈波環
        float4 drop;    // 張力、放射線甩開、玻璃感、是否正在演出
        float4 halo[3]; // 光環：半徑、扁平程度、傾斜角、亮度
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

    // 封面邊緣往外投射的環境光（像電視背後的情境燈）。光只取色相：暗色的封面不發光，否則在淺色桌布上會變成一圈髒汙。
    inline float3 radial_spill(texture2d<float> art, float2 uv, float3 own, float weight) {
        float level = max(0.0, log2(float(art.get_width())) - 2.6);
        float3 c = art.sample(mipClamp, uv, metal::level(level)).rgb;
        float high = max(c.r, max(c.g, c.b));
        return mix(own, c / max(high, 0.05), weight * smoothstep(0.12, 0.4, high));
    }
    inline float3 radial_ambient(texture2d<float> art, texture2d<float> previous, float2 dir, constant RadialUniforms &u) {
        float2 uv = dir * 0.36 + 0.5;
        float3 own = vivid(u.color, radial_position(dir, u));
        float3 c = radial_spill(art, uv, own, u.art.x * (1 - u.art.z) * 0.7);
        return u.art.y > 0.002 ? radial_spill(previous, uv, c, u.art.y * (1 - u.art.w) * 0.7) : c;
    }

    fragment float4 radial_backdrop(FullscreenOut in [[stage_in]], constant RadialUniforms &u [[buffer(0)]], const device float *history [[buffer(1)]],
                                    const device float *profiles [[buffer(2)]], texture2d<float> art [[texture(0)]],
                                    texture2d<float> previous [[texture(1)]]) {
        float2 q = in.uv * u.view.xy - u.disc.xy;
        float r = length(q);
        float2 dir = q / max(r, 1e-3);
        float t = radial_position(q, u);
        float3 own = vivid(u.color, t), broad = vivid_pure(own, 1.6);
        float quality = u.look.x;

        // 封面的光貼著圓盤，打鼓時往外推一點。
        float outside = max(0.0, r - u.disc.z);
        float width = u.disc.z * (0.42 + 0.16 * max(0.0, u.ring.z) * u.ring.w);
        float ambient = exp(-outside / width) * (0.42 + 0.16 * u.flow.w + 0.2 * max(0.0, u.ring.z) * u.ring.w);
        float4 out = float4(radial_ambient(art, previous, dir, u), 0.92) * ambient;
        if (u.flow.z > 0.5) return out;

        // 大面積的光往上下與兩端都要早早淡出，視窗的矩形才不會顯現。
        float beyond = max(0.0, r - u.ring.x);
        float away = smoothstep(0.5, 0.22, abs(q.y) / u.view.y) * smoothstep(0.5, 0.3, abs(q.x) / u.view.x);
        if (quality < 0.5) {
            // 低畫質沒有 bloom：放射線的光暈直接由此刻的頻譜算出來。
            float now = radial_history(history, t, 0);
            float halo = 0.4 * sqrt(now) * exp(-max(0.0, beyond - u.ring.y * sqrt(now)) / (u.ring.y * 0.3)) * away;
            out = float4(broad, 1) * halo + out * (1 - halo);
        } else {
            // 光線：每個頻段的強度沿半徑往外流，離圓環越遠看到的是越早之前的聲音。
            float ray = radial_history(history, t, beyond / u.flow.y - u.flow.x);
            float fine = vnoise(float2(t * 74, 3.7)), wide = vnoise(float2(t * 19, u.view.w * 0.22));
            float shaft = smoothstep(0.25, 0.95, fine * 0.55 + wide * 0.6);
            if (quality > 1.5) {
                // 高畫質：每根放射線各自投出一道光柱，貼近圓環時一根一根分得開，走遠了才糊成一片。
                float comb = 0.5 + 0.5 * cos(TAU * (t * u.look.y - 0.5));
                shaft *= mix(1.0, 0.2 + 1.9 * comb * comb, exp(-beyond / (u.view.x * 0.16)));
            }
            if (u.drop.w > 0) shaft *= (1 - 0.75 * u.drop.x) * (1 + 0.9 * u.drop.y);
            ray *= shaft * exp(-beyond / (u.view.x * 0.17)) * (0.5 + 0.5 * u.ring.w) * away;
            ray = 0.62 * (1 - exp(-ray * 1.15));
            out = float4(broad, 1) * ray + out * (1 - ray);
        }

        // 靜止時也在的同心細線；波環掃過時被點亮，像水面。
        float lit = 0, crest = 0;
        for (int k = 0; k < 4; k++) {
            float4 w = u.wave[k];
            if (w.y < 0.004) continue;
            // 前緣跟著打鼓那一刻的頻譜輪廓起伏。
            float height = radial_profile(profiles, t, k);
            float behind = w.x + 9 * height - r;
            float body = behind > 0 ? exp(-behind / (w.z * (0.35 + 0.9 * height))) : exp(-behind * behind / 5);
            lit = max(lit, w.y * body * (0.35 + 0.65 * height) * w.w);
            crest = max(crest, w.y * exp(-behind * behind / 0.55) * (0.25 + 0.75 * height));
        }
        lit *= away;
        float glow = 0.42 * lit;
        out = float4(broad, 1) * glow + out * (1 - glow);
        float orbit = 0;
        for (int k = 0; k < 3; k++) {
            float radius = u.disc.z * (1.95 + 0.92 * k + 0.12 * k * k), off = r - radius;
            orbit = max(orbit, exp(-off * off / 0.18) * (0.2 - 0.045 * k));
        }
        orbit *= away * (1 + 3.2 * lit);
        float line = saturate(orbit + 0.7 * crest * smoothstep(0.5, 0.36, abs(q.y) / u.view.y) * smoothstep(0.5, 0.36, abs(q.x) / u.view.x));
        return float4(vivid_pure(own, 1.2), 1) * line + out * (1 - line);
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
        float sway = a - 0.75 - 0.22 * sin(u.view.w * (TAU * 2406.0 / 21600.0));
        float sheen = pow(abs(cos(sway)), 26.0) + 0.45 * pow(abs(cos(sway + 1.15)), 40.0);
        float3 tint = vivid(u.color, 0.5 + 0.5 * cos(a - u.disc.w));
        base += tint * sheen * smoothstep(0.34, 0.6, r) * (0.34 + 0.05 * groove);
        // 中央標籤。
        float label = 1 - smoothstep(0.36 - px, 0.36 + px, r);
        float3 paper = vivid(u.color, saturate(0.5 + 0.62 * dot(q / 0.36, float2(cos(u.disc.w), sin(u.disc.w)) * 0.8)));
        paper *= 0.78 + 0.2 * saturate(1 - r / 0.36) + 0.18 * max(0.0, u.ring.z);
        paper *= 1 - 0.28 * smoothstep(0.018, 0.0, abs(r - 0.25));
        base = mix(base, paper, label);
        return mix(base, float3(0.02), 1 - smoothstep(0.05 - px, 0.05 + px, r));
    }

    fragment float4 radial_front(FullscreenOut in [[stage_in]], constant RadialUniforms &u [[buffer(0)]], const device float *history [[buffer(1)]],
                                 texture2d<float> art [[texture(0)]], texture2d<float> previous [[texture(1)]], texture2d<float> stage [[texture(2)]]) {
        float2 p = in.uv * u.view.xy;
        float4 out = stage.sample(linearClamp, in.uv);
        out.rgb = softClip(out.rgb);
        out = saturate(out) * edge_mask(p, u.view.xy, 9);
        float2 q = p - u.disc.xy;
        float r = length(q), R = u.disc.z, px = u.view.z;
        float bezel = 0.13 * R * u.drop.z, border = u.drop.w > 0 ? edge_mask(p, u.view.xy, 16) : 1.0, clock = u.disc.w * 0.22;
        if (u.drop.w > 0) {
            // 蓄力：圓環邊上一圈越來越亮的光。
            float charge = u.drop.x * u.drop.x * (exp(-abs(r - u.ring.x) / 5.0) * 0.45 + exp(-pow(r - u.ring.x + 1, 2.0) / 1.2));
            out = float4(vivid_hot(vivid(u.color, radial_position(q, u)), 0.4 * u.drop.x), 1) * saturate(charge) + out * (1 - saturate(charge));
            for (int k = 0; k < 3; k++) {
                float4 back = radial_ring(q, u.halo[k], 0, clock + 0.33 * k, u.color) * border;
                out = back + out * (1 - back.a);
            }
            if (bezel > 0.3 && r < R + bezel + 1.5) out = radial_bezel(out, q, u.disc, bezel, u.drop.z, u.view, vivid(u.color, radial_position(q, u)), stage);
        }
        if (r < R + 8) {
            // 圓盤浮在圓環上方的影子。
            float shadow = 0.42 * exp(-max(0.0, r - R) / 1.8) * (1 - u.flow.z);
            out = float4(0, 0, 0, shadow) + out * (1 - shadow);
            float2 n = q / R, flatN = n;
            float3 fringe = 0;
            if (u.drop.z > 0) {
                // 玻璃圓頂：中央放大，靠近邊緣急遽壓縮，邊上看得到被折進來的畫面。
                float rr = min(1.0, r / R), dome = rr * rr * rr * rr;
                n *= mix(1.0, 0.80 + 0.42 * dome, u.drop.z);
                float2 off = flatN * dome * 0.055 * u.drop.z;
                float4 near_ = radial_picture(art, n - off, u.art.z), far_ = radial_picture(art, n + off, u.art.z), own_ = radial_picture(art, n, u.art.z);
                fringe = float3(near_.r - own_.r, 0, far_.b - own_.b) * u.art.x;
            }
            float3 face = radial_vinyl(n, u);
            // App 圖示放在黑膠的深色玻璃上，先把標籤壓暗。
            float icon = u.art.x * u.art.z + u.art.y * u.art.w;
            face = mix(face, float3(0.05, 0.055, 0.075) + 0.05 * (1 - dot(n, n)), icon);
            float4 old = radial_picture(previous, n, u.art.w) * u.art.y;
            face = old.rgb + face * (1 - old.a);
            float4 now = radial_picture(art, n, u.art.z) * u.art.x;
            face = now.rgb + face * (1 - now.a);
            if (u.drop.z > 0) { face = saturate(face + fringe); n = flatN; }
            // 邊緣略暗、左上略亮：像一片有厚度的圓鏡。
            face *= 1 - 0.26 * smoothstep(0.8, 1.0, r / R);
            face += 0.05 * saturate(dot(n, float2(-0.55, -0.83))) * smoothstep(0.2, 1.0, r / R);
            float t = radial_position(q, u);
            float3 own = vivid(u.color, t);
            float near = 0;
            if (u.look.x > 1.5 && u.flow.z < 0.5) {
                // 高畫質：放射線的光映在圓鏡的斜邊上，哪一側的聲音大、那一側就亮。
                near = sqrt(radial_history(history, t, 0));
                float bevel = smoothstep(0.84, 0.97, r / R) * near * 0.75;
                face = face * (1 - 0.5 * bevel) + own * bevel;
            }
            float cover = saturate(0.5 - (r - R) * px);
            out = float4(face, 1) * cover + out * (1 - cover);
            // 金屬細邊與繞行的亮點。
            float a = atan2(q.y, q.x);
            float width = max(0.55, R * 0.018);
            float line = saturate(0.5 + (width - abs(r - R + width)) * px);
            float lag = a - u.view.w * (TAU * 3094.0 / 21600.0);
            lag = -(lag - TAU * ceil(lag / TAU));                  // 亮點後方的角度 0…2π
            float comet = exp(-lag * 1.5) + exp(-(TAU - lag) * 14);
            float3 rim = mix(own, float3(1), saturate(comet * 0.85 + near * 0.3));
            float ra = line * saturate(0.55 + 0.45 * comet);
            out = float4(rim, 1) * ra + out * (1 - ra);
            if (u.drop.z > 0 && r < R) {
                // 圓頂左上的反光：一道柔的新月、一個小亮點。
                float moon = smoothstep(0.93, 0.80, r / R) * smoothstep(0.80, 0.98, length(n - float2(0.10, 0.16))) * saturate(dot(n, float2(-0.6, -0.8)));
                float spot = exp(-dot(n - float2(-0.42, -0.60), n - float2(-0.42, -0.60)) * 90);
                float gleam = saturate(0.55 * moon + 0.5 * spot) * u.drop.z;
                out = float4(gleam) + out * (1 - gleam);
            }
        }
        if (u.drop.w > 0) for (int k = 0; k < 3; k++) {
            float4 front = radial_ring(q, u.halo[k], 1, clock + 0.33 * k, u.color) * border;
            out = front + out * (1 - front.a);
        }
        return dither(out, in.position.xy);
    }
    """)
}
