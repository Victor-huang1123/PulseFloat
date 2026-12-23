import Foundation
import Metal
import PulseFloatCore
import simd

/// 鋼琴：88 個琴鍵彈出歌裡真正的音，光從按下的鍵往上升，後面是一整排跟著頻譜振動的弦（Metal）。
@MainActor
final class PianoTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()
    private var motion = PianoMotion()
    private var tones = PianoTones(.glacier)
    private var renderer: PianoRenderer

    init(context: GPUContext) {
        self.context = context
        renderer = PianoRenderer(context: context)
    }

    var isAtRest: Bool { beat.isAtRest && motion.isSettled }

    func apply(_ settings: SceneSettings) {
        if settings.palette != self.settings.palette || settings.quality != self.settings.quality { renderer.invalidate() }
        self.settings = settings
        tones = PianoTones(settings.palette)
    }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        motion.update(beat: beat, frame: frame, tones: tones, amount: settings.effects.amount)
    }

    func encode(_ pass: GPUPass) {
        if !renderer.encode(pass, motion: motion, beat: beat, tones: tones, settings: settings) {
            pass.encoder(label: "piano")?.endEncoding()
        }
    }
}
