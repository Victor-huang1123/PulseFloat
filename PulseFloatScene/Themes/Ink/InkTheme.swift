import Metal
import PulseFloatCore

/// 水墨山水：手卷上的山稜是頻譜，大鼓是落在紙上的墨（Metal）。
@MainActor
final class InkTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()

    init(context: GPUContext) { self.context = context }

    var isAtRest: Bool { beat.isAtRest }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) { beat.update(frame: frame, dt: dt) }

    func encode(_ pass: GPUPass) { pass.encoder(label: "ink")?.endEncoding() }
}
