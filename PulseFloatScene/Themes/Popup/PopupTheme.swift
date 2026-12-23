import Metal
import PulseFloatCore

/// 立體書：紙做的世界從書頁裡站起來，爆點翻到下一章（Metal）。
@MainActor
final class PopupTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()

    init(context: GPUContext) { self.context = context }

    var isAtRest: Bool { beat.isAtRest }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) { beat.update(frame: frame, dt: dt) }

    func encode(_ pass: GPUPass) { pass.encoder(label: "popup")?.endEncoding() }
}
