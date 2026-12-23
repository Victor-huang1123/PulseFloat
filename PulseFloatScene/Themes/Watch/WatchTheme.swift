import Metal
import PulseFloatCore

/// 機械錶芯：真的互相咬合的鏤空機芯，大鼓是擒縱的一格（Metal）。
@MainActor
final class WatchTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()

    init(context: GPUContext) { self.context = context }

    var isAtRest: Bool { beat.isAtRest }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) { beat.update(frame: frame, dt: dt) }

    func encode(_ pass: GPUPass) { pass.encoder(label: "watch")?.endEncoding() }
}
