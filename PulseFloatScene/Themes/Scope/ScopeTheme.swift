import Metal
import PulseFloatCore

/// 示波器：電子束在磷光幕上畫出真正的聲音波形（Metal）。
@MainActor
final class ScopeTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()

    init(context: GPUContext) { self.context = context }

    var isAtRest: Bool { beat.isAtRest }
    var ownsDrop: Bool { true }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) { beat.update(frame: frame, dt: dt) }

    func encode(_ pass: GPUPass) { pass.encoder(label: "scope")?.endEncoding() }
}
