import Metal
import PulseFloatCore

/// 演唱會：光束、雷射與手燈的舞台，大螢幕播放正在聽的封面（Metal）。
@MainActor
final class ConcertTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()

    init(context: GPUContext) { self.context = context }

    var isAtRest: Bool { beat.isAtRest }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) { beat.update(frame: frame, dt: dt) }

    func encode(_ pass: GPUPass) { pass.encoder(label: "concert")?.endEncoding() }
}
