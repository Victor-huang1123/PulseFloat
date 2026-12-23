import Metal
import PulseFloatCore

/// 雷雲：浮在桌面上的積雨雲，大鼓是劈下來的閃電（Metal）。
@MainActor
final class StormTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()

    init(context: GPUContext) { self.context = context }

    var isAtRest: Bool { beat.isAtRest }
    var ownsDrop: Bool { true }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) { beat.update(frame: frame, dt: dt) }

    func encode(_ pass: GPUPass) { pass.encoder(label: "storm")?.endEncoding() }
}
