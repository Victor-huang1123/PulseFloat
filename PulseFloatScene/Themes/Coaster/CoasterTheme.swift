import Metal
import PulseFloatCore

/// 雲霄飛車：海邊的夜間遊樂園，爆點就是俯衝的那一刻（Metal）。
@MainActor
final class CoasterTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()

    init(context: GPUContext) { self.context = context }

    var isAtRest: Bool { beat.isAtRest }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) { beat.update(frame: frame, dt: dt) }

    func encode(_ pass: GPUPass) { pass.encoder(label: "coaster")?.endEncoding() }
}
