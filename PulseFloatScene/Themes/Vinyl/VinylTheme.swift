import Metal
import PulseFloatCore

/// 黑膠唱機：封面在唱片中央旋轉，配上有慣性的 VU 表（Metal）。
@MainActor
final class VinylTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()

    init(context: GPUContext) { self.context = context }

    var isAtRest: Bool { beat.isAtRest }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) { beat.update(frame: frame, dt: dt) }

    func encode(_ pass: GPUPass) { pass.encoder(label: "vinyl")?.endEncoding() }
}
