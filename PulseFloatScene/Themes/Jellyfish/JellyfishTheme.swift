import Metal
import PulseFloatCore

/// 深海水母：隨節拍收縮、發著冷光的水母群（Metal）。
@MainActor
final class JellyfishTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()

    init(context: GPUContext) { self.context = context }

    var isAtRest: Bool { beat.isAtRest }
    var ownsDrop: Bool { true }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) { beat.update(frame: frame, dt: dt) }

    func encode(_ pass: GPUPass) { pass.encoder(label: "jellyfish")?.endEncoding() }
}
