import Metal
import PulseFloatCore

/// 星鯨：體內裝著星雲的座頭鯨，腹部的褶溝是頻譜（Metal）。
@MainActor
final class WhaleTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()

    init(context: GPUContext) { self.context = context }

    var isAtRest: Bool { beat.isAtRest }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) { beat.update(frame: frame, dt: dt) }

    func encode(_ pass: GPUPass) { pass.encoder(label: "whale")?.endEncoding() }
}
