import Metal
import PulseFloatCore

/// 時空隧道：頻譜歷史捲成隧道，大鼓是迎面衝來的光環（Metal）。
@MainActor
final class TunnelTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()

    init(context: GPUContext) { self.context = context }

    var isAtRest: Bool { beat.isAtRest }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) { beat.update(frame: frame, dt: dt) }

    func encode(_ pass: GPUPass) { pass.encoder(label: "tunnel")?.endEncoding() }
}
