import Metal
import PulseFloatCore

/// 天燈：山谷裡放天燈，前排每一盞的高度是一段頻率（Metal）。
@MainActor
final class LanternTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()

    init(context: GPUContext) { self.context = context }

    var isAtRest: Bool { beat.isAtRest }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) { beat.update(frame: frame, dt: dt) }

    func encode(_ pass: GPUPass) { pass.encoder(label: "lantern")?.endEncoding() }
}
