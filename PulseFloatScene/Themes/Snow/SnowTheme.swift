import Metal
import PulseFloatCore

/// 雪夜：掛滿燈串的雪地森林（Metal）。
@MainActor
final class SnowTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()

    init(context: GPUContext) { self.context = context }

    var isAtRest: Bool { beat.isAtRest }
    var ownsDrop: Bool { true }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) { beat.update(frame: frame, dt: dt) }

    func encode(_ pass: GPUPass) { pass.encoder(label: "snow")?.endEncoding() }
}
