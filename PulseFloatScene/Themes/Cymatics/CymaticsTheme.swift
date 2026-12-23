import Metal
import PulseFloatCore

/// 聲紋沙畫：數萬顆沙粒在振動的金屬板上排成克拉德尼圖形（Metal）。
@MainActor
final class CymaticsTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()

    init(context: GPUContext) { self.context = context }

    var isAtRest: Bool { beat.isAtRest }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) { beat.update(frame: frame, dt: dt) }

    func encode(_ pass: GPUPass) { pass.encoder(label: "cymatics")?.endEncoding() }
}
