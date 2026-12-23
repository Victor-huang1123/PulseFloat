import Metal
import PulseFloatCore

/// 錦鯉池：俯視的水池，節拍是落在水面的漣漪（Metal）。
@MainActor
final class KoiTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()

    init(context: GPUContext) { self.context = context }

    var isAtRest: Bool { beat.isAtRest }
    var ownsDrop: Bool { true }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) { beat.update(frame: frame, dt: dt) }

    func encode(_ pass: GPUPass) { pass.encoder(label: "koi")?.endEncoding() }
}
