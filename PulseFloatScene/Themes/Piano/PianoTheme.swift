import Metal
import PulseFloatCore

/// 鋼琴：琴鍵彈出歌裡真正的音，光從按下的鍵往上升（Metal）。
@MainActor
final class PianoTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()

    init(context: GPUContext) { self.context = context }

    var isAtRest: Bool { beat.isAtRest }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) { beat.update(frame: frame, dt: dt) }

    func encode(_ pass: GPUPass) { pass.encoder(label: "piano")?.endEncoding() }
}
