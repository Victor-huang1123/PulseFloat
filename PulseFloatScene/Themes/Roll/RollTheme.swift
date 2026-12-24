import Foundation
import Metal
import PulseFloatCore

/// 琴譜：一排琴鍵上面，每彈下一個音就有一條光從那個鍵長出來往上走，寫著音名，左右手各一個顏色（Metal）。
@MainActor
final class RollTheme: GPUTheme {
    private var settings = SceneSettings()
    private var beat = BeatField()
    private var motion = RollMotion()
    private var renderer: RollRenderer

    init(context: GPUContext) { renderer = RollRenderer(context: context) }

    var isAtRest: Bool { beat.isAtRest && motion.isSettled }

    func apply(_ settings: SceneSettings) { self.settings = settings }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        motion.update(beat: beat, frame: frame)
    }

    func encode(_ pass: GPUPass) {
        motion.fit(pass.size)
        renderer.encode(pass, motion: motion, beat: beat, settings: settings)
    }
}
