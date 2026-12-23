import Metal
import PulseFloatCore

/// 晶片：立體的金屬繞線層，大鼓是沿時脈樹擴散的脈衝（Metal）。
@MainActor
final class ChipTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()

    init(context: GPUContext) { self.context = context }

    var isAtRest: Bool { beat.isAtRest }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) { beat.update(frame: frame, dt: dt) }

    func encode(_ pass: GPUPass) { pass.encoder(label: "chip")?.endEncoding() }
}
