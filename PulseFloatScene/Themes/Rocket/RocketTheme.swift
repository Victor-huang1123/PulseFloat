import Metal
import PulseFloatCore

/// 火箭發射：夜裡的發射場，一整排光柱是頻譜，爆點是點火升空（Metal）。
@MainActor
final class RocketTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()

    init(context: GPUContext) { self.context = context }

    var isAtRest: Bool { beat.isAtRest }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) { beat.update(frame: frame, dt: dt) }

    func encode(_ pass: GPUPass) { pass.encoder(label: "rocket")?.endEncoding() }
}
