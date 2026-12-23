import Foundation
import Metal
import PulseFloatCore
import simd

/// 爆點的爆炸圖：儀表拆成三片玻璃（主圖、外框、讀數），在空間裡前後拉開、整組轉一個角度，
/// 背後的六角格由中央一圈圈點亮；接著三片依序卡回原位。全部是 `drop.age` 的函數。
struct HUDMotion {
    /// 主圖、外框、讀數、六角格：平面座標（pt，原點在畫面中央）→ 畫面座標的單應矩陣。
    var planes: (simd_float3x3, simd_float3x3, simd_float3x3, simd_float3x3)
    /// 三片各自離開原位多少 0...1（決定玻璃邊框的明暗）與卡回去那一刻的閃光。
    var away = SIMD4<Float>(repeating: 0), contact = SIMD4<Float>(repeating: 0)
    /// 整組離開平常樣子的程度 0...1；0 時輸出與平常相同。
    var spread: Float
    /// 掃描環飛進儀表的進度 0...1。
    var homing: Float

    static let end: Float = 2.26
    private static let dock: SIMD4<Float> = SIMD4(1.16, 1.44, 1.72, 0), dockTime: Float = 0.38

    init(drop: BeatPulse, size: SIMD2<Float>, amount: Float) {
        let t = drop.age, side: Float = drop.seed < 0.5 ? -1 : 1, pitch: Float = Int(drop.seed * 7) % 2 == 0 ? 1 : -0.8
        let force = (0.7 + 0.3 * drop.strength) * (0.7 + 0.3 * min(1.3, amount)), unit = min(1.7, max(0.5, size.y / 155))
        let open = Self.settle(min(1, 0.22 + t / 0.34))
        let level = 1 - Self.smooth((t - 1.26) / 0.84)
        spread = level * min(1, open)
        homing = Self.smooth((t - 1.30) / 0.52)
        // 停在空中時仍慢慢轉，視差才一直看得到。
        let yaw = side * force * open * level * (0.50 - 0.17 * min(1.4, t)), tilt = pitch * force * open * level * (0.09 + 0.04 * min(1.4, t))
        let rotation = simd_float3x3(rows: [SIMD3(cos(yaw), 0, sin(yaw)), SIMD3(0, 1, 0), SIMD3(-sin(yaw), 0, cos(yaw))])
            * simd_float3x3(rows: [SIMD3(1, 0, 0), SIMD3(0, cos(tilt), -sin(tilt)), SIMD3(0, sin(tilt), cos(tilt))])
        let depths = SIMD3<Float>(-88, 0, 74) * unit * force, focal = 780 * unit
        // 往後退一點，轉開的三片才都留在視窗裡；一開始由鎖定時的大小往外衝。
        let scale = 1 - 0.10 * force * spread - 0.16 * max(0, 1 - t / 0.12)
        func plane(_ z: Float, _ scale: Float) -> simd_float3x3 {
            let x = rotation.columns.0 * scale, y = rotation.columns.1 * scale, o = rotation.columns.2 * z
            return simd_float3x3(SIMD3(x.x * focal, x.y * focal, -x.z), SIMD3(y.x * focal, y.y * focal, -y.z), SIMD3(o.x * focal, o.y * focal, focal - o.z))
        }
        var i = 0
        while i < 3 {
            let home = (t - Self.dock[i]) / Self.dockTime
            away[i] = open * (1 - Self.settle(home))
            contact[i] = home > 0.45 ? exp(-(home - 0.45) * 5) * max(0, min(1, (Self.end - t) / 0.12)) : 0
            i += 1
        }
        planes = (plane(depths.x * away.x, scale), plane(depths.y * away.y, scale), plane(depths.z * away.z, scale * (1 - 0.09 * away.z)), plane(-130 * unit * open, 1.2))
    }

    /// 機械式的到位：衝過頭約 8% 再退回來；0 以前是 0、1 以後正好是 1。
    static func settle(_ x: Float) -> Float {
        let u = min(1, max(0, x)) - 1
        return 1 + u * u * (2.4 * u + 1.4)
    }

    static func smooth(_ x: Float) -> Float {
        let t = min(1, max(0, x))
        return t * t * (3 - 2 * t)
    }
}

/// 把三片玻璃畫在一張直向的貼圖裡，再依 `HUDMotion` 擺進空間。貼圖只在爆點期間存在。
@MainActor
final class HUDStage {
    /// 與 MSL 的 `Stage` 逐位元相同。
    private struct Uniforms: BitwiseCopyable {
        var view, atlas, motion, away, contact, ring: SIMD4<Float>
        var planes: (simd_float3x3, simd_float3x3, simd_float3x3, simd_float3x3)
        /// 三片玻璃的四個角（畫面 pt），一個向量兩個點。
        var corners: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
        var color0, color1, color2, line: SIMD4<Float>
    }

    /// 三片之間留白，光暈才不會漏到隔壁那一片（pt）。
    private static let gap: Float = 26

    private let context: GPUContext
    private(set) var layers: (any MTLTexture)?
    private(set) var glowSource: (any MTLTexture)?

    init(context: GPUContext) { self.context = context }

    func release() {
        layers = nil
        glowSource = nil
    }

    /// 相鄰兩片在貼圖裡的距離（pt）。
    static func stride(_ size: SIMD2<Float>) -> Float { size.y + gap }

    /// 畫三片玻璃用的目標；每一片在 `stride` 的倍數處，座標與平常相同。
    func pass(for original: GPUPass) -> GPUPass? {
        let tall = Float(original.height) + 2 * Self.gap * original.scale + 2 * Float(original.height)
        // 很大的視窗降低解析度：動得很快，而且只存在兩秒。
        let ratio = min(1, (4_600_000 / (Float(original.width) * tall)).squareRoot())
        let width = max(1, Int((Float(original.width) * ratio).rounded(.up))), height = max(1, Int((tall * ratio).rounded(.up)))
        if layers?.width != width || layers?.height != height {
            layers = context.texture(width: width, height: height, format: original.target.pixelFormat, label: "hud layers")
            glowSource = context.texture(width: max(1, width / 2), height: max(1, height / 2), label: "hud layers glow")
        }
        guard let layers, glowSource != nil else { return nil }
        return GPUPass(context: context, commandBuffer: original.commandBuffer, target: layers, scale: original.scale * ratio)
    }

    func composite(_ pass: GPUPass, layersScale: Float, layout: HUDLayout, beat: BeatField, palette: Palette, line: SIMD3<Float>, amount: Float) {
        guard let layers else { return }
        let motion = HUDMotion(drop: beat.drop, size: pass.size, amount: amount), half = pass.size / 2
        func corner(_ plane: simd_float3x3, _ x: Float, _ y: Float) -> SIMD2<Float> {
            let p = plane * SIMD3((half.x - 7) * x, (half.y - 5) * y, 1)
            return SIMD2(p.x, p.y) / max(1, p.z) + half
        }
        func pair(_ plane: simd_float3x3, _ y: Float) -> SIMD4<Float> { SIMD4(lowHalf: corner(plane, -1, y), highHalf: corner(plane, 1, y)) }
        let (a, b, c, hex) = motion.planes, colors = palette.simd
        let uniforms = Uniforms(
            view: SIMD4(pass.size.x, pass.size.y, pass.scale, (0.75 + 0.25 * beat.drop.strength) * (0.6 + 0.4 * min(1.5, amount))),
            atlas: SIMD4(layersScale / Float(layers.width), layersScale / Float(layers.height), Self.stride(pass.size), layout.isCompact ? 0 : 1),
            motion: SIMD4(beat.drop.age, beat.drop.seed, motion.spread, 1 - HUDMotion.smooth((beat.drop.age - 1.62) / 0.56)),
            away: motion.away, contact: motion.contact,
            ring: SIMD4(layout.gauge.x - half.x, layout.gauge.y - half.y, layout.gaugeRadius, motion.homing),
            planes: (a.inverse, b.inverse, c.inverse, hex.inverse),
            corners: (pair(a, -1), pair(a, 1), pair(b, -1), pair(b, 1), pair(c, -1), pair(c, 1)),
            color0: SIMD4(colors.0, 1), color1: SIMD4(colors.1, 1), color2: SIMD4(colors.2, 1), line: SIMD4(line, 1))
        let audio = beat.uniforms(pass, colors: colors, effects: .standard)
        pass.fullscreen(context.renderPipeline(HUDShaders.source, fragment: "stage_fragment"), label: "hud stage") { encoder in
            encoder.setUniforms(uniforms, index: 0, vertex: false)
            encoder.setUniforms(audio, index: 1, vertex: false)
            encoder.setFragmentTexture(layers, index: 0)
        }
    }

    nonisolated static let shader = """
    struct Stage {
        float4 view;       // 寬高 pt、每 pt 像素數、強度
        float4 atlas;      // 一 pt 是多少 uv（x、y）、相鄰兩片的距離 pt、有沒有外框與儀表
        float4 motion;     // 經過秒數、亂數種子、整組離開平常的程度、六角格的淡出
        float4 away;       // 三片各自離開多少
        float4 contact;    // 三片卡回去那一刻的閃光
        float4 ring;       // 儀表中心（相對畫面中央）、半徑、掃描環飛進儀表的進度
        float3x3 planes[4];
        float4 corners[6];
        float4 color[3];
        float4 line;
    };

    inline float2 on_plane(float3x3 m, float2 p) { float3 q = m * float3(p, 1); return q.z > 1e-5 ? q.xy / q.z : float2(1e4); }
    // 有色的光：alpha 等於最亮的通道，淺色桌布上仍是顏色而不是白霧。
    inline void shine(thread float4 &out, float3 c, float a) {
        a = saturate(a);
        out = float4(c * a, a) + out * (1 - a);
    }

    // 六角格：回傳（到邊的距離 0 邊…0.5 中心、第幾圈、格子亂數）。
    inline float3 hexagon(float2 p, float seed) {
        const float2 s = float2(1, 1.7320508);
        p += float2(0.5, 0.8660254); // 中央正好是一格
        float4 c = floor(float4(p, p - float2(0.5, 0.8660254)) / s.xyxy) + 0.5;
        float2 a = p - c.xy * s, b = p - (c.zw + 0.5) * s;
        float2 local = dot(a, a) < dot(b, b) ? a : b, id = p - local - float2(0.5, 0.8660254);
        float2 q = abs(local), far = abs(id);
        float edge = 0.5 - max(dot(q, float2(0.5, 0.8660254)), q.x);
        // 中心格的六角距離：每一圈同時點亮。
        return float3(edge, round(max(far.x + far.y * 0.57735, far.y * 1.1547005)), hash21(round(id * 4) + seed * 91));
    }

    fragment float4 stage_fragment(FullscreenOut in [[stage_in]], constant Stage &u [[buffer(0)]], constant GPUAudio &audio [[buffer(1)]],
                                   texture2d<float> layers [[texture(0)]]) {
        float2 size = u.view.xy, p = in.uv * size, half_ = size * 0.5, c = p - half_;
        float t = u.motion.x, seed = u.motion.y, spread = u.motion.z, power = u.view.w, px = 1 / u.view.z;
        float unit = clamp(size.y / 155, 0.5, 1.7);
        float3 low = rich(u.color[0].rgb, u.color), mid = rich(u.color[1].rgb, u.color), high = rich(u.color[2].rgb, u.color);
        float4 out = 0;

        // 一、六角格由中央一圈圈點亮，之後每一下大鼓再送出一圈。
        // 圓心對準畫面正中央：轉開的時候格子與掃描環仍從同一點往外長。
        float2 h = on_plane(u.planes[3], c) - on_plane(u.planes[3], float2(0));
        if (u.motion.w > 0) {
            float cell = 21 * unit;
            float3 hex = hexagon(h / cell, seed);
            float since = t + 0.035 - hex.y * 0.030, light = 0, wave = 0;
            if (since > 0) {
                wave = exp(-since / 0.09);
                light = wave + (0.10 + 0.34 * hex.z * hex.z) * exp(-since / 0.9);
            }
            for (int i = 0; i < 6; i++) {
                float4 k = audio.kicks[i];
                float after = k.x - hex.y * 0.028;
                if (k.y > 0 && k.x < t - 0.05 && after > 0) light += k.y * 0.5 * exp(-after / 0.13);
            }
            light *= u.motion.w * power;
            float w = fwidth(h.x / cell) * 0.75, edge = smoothstep(0.045 + w, 0.045 - w * 0.5, hex.x);
            float3 tint = mix(mix(low, mid, saturate(hex.y / 6)), high, saturate(hex.y / 6 - 0.9));
            // 某些格子整片亮起來，其餘只亮邊。
            float body = light * (0.12 + 0.55 * step(0.72, hex.z) + 0.8 * wave) * (0.35 + 0.65 * smoothstep(0.0, 0.5, hex.x)) * smoothstep(0.03, 0.09, hex.x);
            shine(out, tint, max(body, edge * min(1.0, light * 1.5)) * 0.92);
        }

        // 二、三片玻璃由後往前。
        for (int i = 0; i < 3; i++) {
            float2 q = on_plane(u.planes[i], c);
            float away = saturate(u.away[i]), flash = u.contact[i];
            float3 tint = i == 0 ? mid : (i == 1 ? low : high);
            float d = sdBox(q, half_ - float2(7, 5), 9), w = max(fwidth(d), 1e-3);
            float inside = saturate(0.5 - d / w);
            float sheet = max(away, 0.0);
            // 玻璃本身：很淡的底、一道斜的反光、發亮的邊。
            float sheen = smoothstep(0.32, 0.0, abs(fract((q.x * 0.8 + q.y) / size.x + 0.45 * t + 0.31 * float(i)) - 0.5));
            shine(out, tint * 0.85, inside * sheet * (0.035 + 0.10 * sheen));
            if (all(abs(q) < half_)) {
                float2 at = float2(q.x + half_.x, q.y + half_.y + float(i) * u.atlas.z) * u.atlas.xy;
                float4 s = layers.sample(linearZero, at);
                out = s + out * (1 - s.a);
            }
            flash += 0.8 * exp(-t / 0.09); // 爆發：三片的邊同時過曝
            float rim = saturate(1.0 - abs(d + 0.6) / max(0.75, w * 0.8)), glow = exp(-abs(d) / 3.5);
            float2 arms = half_ - float2(7, 5) - abs(q);
            float corner = (1 - smoothstep(20.0, 26.0, arms.x)) * (1 - smoothstep(20.0, 26.0, arms.y));
            shine(out, mix(tint, float3(1), 0.35 * corner + 0.3 * flash), rim * min(1.0, sheet * (0.5 + 0.5 * corner) + 0.9 * flash * step(0.5, u.atlas.w)));
            shine(out, tint, glow * (0.10 * sheet + 0.45 * flash) * step(0.5, u.atlas.w));

            // 三、每一片與下一片的四角用細線相連，像爆炸圖的導引線。
            if (i < 2 && spread > 0.01) {
                float line = 1e3;
                for (int k = 0; k < 4; k++) {
                    float4 a = u.corners[i * 2 + k / 2], b = u.corners[i * 2 + 2 + k / 2];
                    line = min(line, k % 2 == 0 ? sdSegment(p, a.xy, b.xy) : sdSegment(p, a.zw, b.zw));
                }
                float dash = 0.55 + 0.45 * step(0.45, fract((p.x + p.y) / 5.0));
                shine(out, u.line.rgb, saturate(1.1 - line / max(px, 0.55)) * 0.75 * dash * saturate(spread * 1.4));
            }

            // 四、掃描環浮在外框前面；最後縮小、飛進右上角的儀表。
            if (i == 1) {
                float homing = u.ring.w, alive = (1 - smoothstep(0.86, 1.0, homing)) ;
                float2 g = on_plane(u.planes[2], c) - mix(on_plane(u.planes[2], float2(0)), u.ring.xy, homing);
                float r = length(g), angle = atan2(g.y, g.x) / TAU, grown = 1 - exp(-(t + 0.05) / 0.10), turn = seed < 0.5 ? 1.0 : -1.0;
                if (alive > 0) for (int k = 0; k < 3; k++) {
                    float want = (38.0 + 29.0 * float(k)) * unit * grown, radius = mix(want, u.ring.z + 4.0, homing);
                    float way = k == 1 ? -turn : turn, head = way * (1.7 + 0.5 * float(k)) * (1 - exp(-t * 1.6)) + float(k) * 0.37 + seed;
                    float behind = fract((head - angle) * way);
                    float burst = exp(-t / 0.10), trail = max(exp(-behind * 3.4), burst), d = abs(r - radius), body = saturate(1.0 + (0.9 - d) / max(px, 0.5) * 0.7);
                    float ticks = step(0.5, fract(angle * (k == 1 ? 72.0 : 48.0))) * step(abs(r - radius + 4.5), k == 1 ? 1.6 : 0.0);
                    float3 tint = k == 0 ? low : (k == 1 ? high : mid);
                    float strong = alive * power;
                    shine(out, tint, exp(-d * d / (26.0 + 60 * burst)) * trail * trail * (0.55 + 0.3 * burst) * strong);
                    shine(out, tint, ticks * 0.75 * strong);
                    shine(out, mix(tint, float3(1), 0.55 * trail * trail), body * (0.16 + 0.84 * trail) * strong);
                }
            }
        }
        // 拉開的時候視窗邊緣要淡出；完全歸位後與平常相同。
        out *= mix(1.0, edge_mask(p, size, 11), saturate(spread * 4));
        return dither(min(out, 1.0), in.position.xy);
    }
    """
}
