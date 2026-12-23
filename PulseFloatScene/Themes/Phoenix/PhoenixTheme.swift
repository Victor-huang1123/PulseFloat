import Metal
import PulseFloatCore

/// 鳳凰：由發光羽毛組成，大鼓是一次振翅（Metal）。
@MainActor
final class PhoenixTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()

    init(context: GPUContext) { self.context = context }

    var isAtRest: Bool { beat.isAtRest }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) { beat.update(frame: frame, dt: dt) }

    func encode(_ pass: GPUPass) { pass.encoder(label: "phoenix")?.endEncoding() }
}
