import Metal
import PulseFloatCore

/// 城市煙火：頻段是河岸的摩天樓，大鼓把煙火送上夜空（Metal）。
@MainActor
final class CityTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()

    init(context: GPUContext) { self.context = context }

    var isAtRest: Bool { beat.isAtRest }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) { beat.update(frame: frame, dt: dt) }

    func encode(_ pass: GPUPass) { pass.encoder(label: "city")?.endEncoding() }
}
