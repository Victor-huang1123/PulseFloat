import Metal
import PulseFloatCore

/// 銀河列車：星光高架橋上的蒸汽列車，一扇扇車窗是頻譜（Metal）。
@MainActor
final class TrainTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()

    init(context: GPUContext) { self.context = context }

    var isAtRest: Bool { beat.isAtRest }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) { beat.update(frame: frame, dt: dt) }

    func encode(_ pass: GPUPass) { pass.encoder(label: "train")?.endEncoding() }
}
