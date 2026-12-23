import Metal
import PulseFloatCore

/// 祥龍：在雲海裡游動的龍，背鰭是頻譜，大鼓沿著身體傳下去（Metal）。
@MainActor
final class DragonTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()

    init(context: GPUContext) { self.context = context }

    var isAtRest: Bool { beat.isAtRest }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) { beat.update(frame: frame, dt: dt) }

    func encode(_ pass: GPUPass) { pass.encoder(label: "dragon")?.endEncoding() }
}
