import Metal
import PulseFloatCore

/// 合成波公路：跑車開向巨大的夕陽，遠山的稜線是頻譜（Metal）。
@MainActor
final class OutrunTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()

    init(context: GPUContext) { self.context = context }

    var isAtRest: Bool { beat.isAtRest }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) { beat.update(frame: frame, dt: dt) }

    func encode(_ pass: GPUPass) { pass.encoder(label: "outrun")?.endEncoding() }
}
