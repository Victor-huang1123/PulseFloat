import Metal
import PulseFloatCore

/// 磁流體：黑亮的液面隨頻段豎起尖刺（Metal ray marching）。
@MainActor
final class FerroTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()

    init(context: GPUContext) { self.context = context }

    var isAtRest: Bool { beat.isAtRest }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) { beat.update(frame: frame, dt: dt) }

    func encode(_ pass: GPUPass) { pass.encoder(label: "ferro")?.endEncoding() }
}
