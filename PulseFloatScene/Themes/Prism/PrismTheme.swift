import Metal
import PulseFloatCore

/// 稜鏡：白光穿過玻璃晶體，散成由頻段組成的光譜（Metal ray tracing）。
@MainActor
final class PrismTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()

    init(context: GPUContext) { self.context = context }

    var isAtRest: Bool { beat.isAtRest }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) { beat.update(frame: frame, dt: dt) }

    func encode(_ pass: GPUPass) { pass.encoder(label: "prism")?.endEncoding() }
}
