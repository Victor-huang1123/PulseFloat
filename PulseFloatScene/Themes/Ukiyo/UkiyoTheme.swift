import Metal
import PulseFloatCore

/// 浮世繪：會動的木版畫，浪脊的起伏是頻譜（Metal）。
@MainActor
final class UkiyoTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()

    init(context: GPUContext) { self.context = context }

    var isAtRest: Bool { beat.isAtRest }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) { beat.update(frame: frame, dt: dt) }

    func encode(_ pass: GPUPass) { pass.encoder(label: "ukiyo")?.endEncoding() }
}
