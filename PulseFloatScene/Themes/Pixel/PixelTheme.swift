import Metal
import PulseFloatCore

/// 像素冒險：像素畫的小冒險，地形是頻譜，爆點打倒魔王（Metal）。
@MainActor
final class PixelTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()

    init(context: GPUContext) { self.context = context }

    var isAtRest: Bool { beat.isAtRest }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) { beat.update(frame: frame, dt: dt) }

    func encode(_ pass: GPUPass) { pass.encoder(label: "pixel")?.endEncoding() }
}
