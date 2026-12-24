import CoreGraphics
import Metal
import PulseFloatCore
import simd

/// 把每個 Metal 主題與轉場真的畫過一遍，記下建立了哪些 pipeline：`PipelineCatalog.swift` 由此產生，測試也用它檢查清單有沒有過期。
@MainActor
public enum PipelineSurvey {
    /// 一般視窗、低矮的視窗（部分主題會簡化）與選單縮圖（px，@2x）。
    private static let sizes = [(width: 520, height: 200), (width: 240, height: 130), (width: 128, height: 48)]

    /// 用全新的 context 畫每個主題 × 畫質 × 配色或材質 × 封面有無；回傳那個 context。沒有 Metal 裝置時回傳 nil。
    static func run() -> GPUContext? {
        guard let device = MTLCreateSystemDefaultDevice(), let context = GPUContext(device: device),
              let renderer = SceneRenderer(context: context) else { return nil }
        // 開著轉場依序切換，四種進場與淡化也就都畫到了。
        renderer.transitionsEnabled = true
        let artworks = [nil, DemoArtwork.artwork(0), DemoArtwork.appIcon()]
        let dt = 1.0 / 60
        for theme in ThemeID.selectable where GPUThemeFactory.make(theme, context: context) != nil {
            let audio = DemoAudio(seed: 7)
            // 先把沒有人碰的全部演完，再用滑鼠碰著演一遍（音樂、爆點、靜音）：有些主題被碰到時換用別的 pipeline，反應也會留好幾秒。
            for steps in [0..<120, 120..<192] {
                for (index, quality) in RenderQuality.allCases.enumerated() {
                    // 低彩度配色、一般配色與材質各一次。
                    renderer.setTheme(theme, settings: SceneSettings(style: index == 0 ? .palette : .porcelain, palette: index == 1 ? .mono : .aurora, quality: quality))
                    renderer.setNowPlaying(artworks[index % artworks.count])
                    // 碰著的這一遍，爆點前後都要有：先等上一次爆點完全過去。
                    if steps.lowerBound > 0 { audio.program = .silence; for _ in 0..<50 { renderer.advance(frame: audio.next(dt: 0.05), dt: 0.05) } }
                    // 音樂 1.5 秒再靜音 0.5 秒，中間放一次爆點、換一次歌：火花、波紋、大場面、換封面的動畫與靜止的畫面都會出現。
                    for step in steps {
                        audio.program = step < 90 || (120..<168).contains(step) ? .music : .silence
                        var frame = audio.next(dt: dt)
                        if step == 45 || step == 138 { (frame.features.kick, frame.features.drop) = (1, 1) }
                        if step >= 120 { touch(renderer, step: step) }
                        if step == 60, index == 1 { renderer.setNowPlaying(DemoArtwork.artwork(1)) }
                        if step % 6 == 5 {
                            let size = sizes[step / 6 % sizes.count]
                            _ = renderer.renderOffscreen(frame: frame, dt: dt, width: size.width, height: size.height)
                        } else {
                            renderer.advance(frame: frame, dt: dt)
                        }
                    }
                }
            }
        }
        return context
    }

    /// 在最小的一般視窗裡繞圈，每 16 步按一下，視窗也跟著晃。
    private static func touch(_ renderer: SceneRenderer, step: Int) {
        let angle = Float(step) * 0.25, place = SIMD2(60 + 35 * cos(angle), 32 + 16 * sin(angle))
        renderer.pointerMoved(to: place)
        if step % 16 == 8 { renderer.pointerPressed(at: place) }
        renderer.windowMoved(by: SIMD2(12 * cos(angle), 0))
    }

    /// 重新產生的 `PipelineCatalog.swift` 內容（排序過，同樣的主題產生同樣的檔案）；有 shader 或 pipeline 建立失敗時回傳 nil。
    public static func catalogSource() -> String? {
        guard let context = run(), context.lastError == nil else { return nil }
        let render = context.renderVariants.map { variant in
            let formats = ([variant.format] + variant.extraFormats).map { String($0.rawValue) }.joined(separator: ", ")
            return "        .init(\"\(variant.vertex)\", \"\(variant.fragment)\", \(formats)"
                + (variant.blend == .none ? "" : ", blend: .\(variant.blend)") + (variant.samples == 1 ? "" : ", samples: \(variant.samples)")
                + (variant.depth == .invalid ? "" : ", depth: \(variant.depth.rawValue)") + "),"
        }
        let compute = context.computeNames.map { "        \"\($0)\"," }
        return """
        // 由 PulseFloatShots 產生，不要手動修改；主題或 shader 用到的 pipeline 改變後重新產生：
        // scripts/shots.sh --pipelines PulseFloatScene/GPU/PipelineCatalog.swift

        /// 所有 Metal 主題與轉場會用到的 pipeline，給 `GPUContext.prewarm` 在背景先編譯。
        enum PipelineCatalog {
            /// vertex、fragment（空字串：只寫深度）、`MTLPixelFormat` 的 rawValue（80 是 bgra8Unorm、115 是 rgba16Float、252 是 depth32Float）。
            static let render: [GPUContext.RenderVariant] = [
        \(render.sorted().joined(separator: "\n"))
            ]

            static let compute: [String] = [
        \(compute.sorted().joined(separator: "\n"))
            ]
        }

        """
    }
}

extension GPUContext.RenderVariant {
    /// `PipelineCatalog` 的簡短寫法。
    init(_ vertex: String, _ fragment: String, _ formats: UInt..., blend: GPUContext.Blend = .none, samples: Int = 1, depth: UInt = 0) {
        let formats = formats.map { MTLPixelFormat(rawValue: $0) ?? .invalid }
        self.init(vertex: vertex, fragment: fragment, format: formats.first ?? .invalid, extraFormats: Array(formats.dropFirst()),
                  blend: blend, samples: samples, depth: MTLPixelFormat(rawValue: depth) ?? .invalid)
    }
}
