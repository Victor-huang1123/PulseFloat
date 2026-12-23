import Metal
import PulseFloatCore

/// 夜櫻：水邊的枝垂櫻，節拍是吹過枝條的風（Metal）。
@MainActor
final class BlossomTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()

    init(context: GPUContext) { self.context = context }

    var isAtRest: Bool { beat.isAtRest }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) { beat.update(frame: frame, dt: dt) }

    func encode(_ pass: GPUPass) { pass.encoder(label: "blossom")?.endEncoding() }
}
