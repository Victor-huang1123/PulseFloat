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
    private var pointer = PointerField()
    /// 只在有人碰、還沒平復時存在。
    private var touch: PianoTouch?

    init(context: GPUContext) {
        self.context = context
        renderer = PianoRenderer(context: context)
    }

    var isAtRest: Bool { beat.isAtRest && motion.isSettled && touch == nil }

    func setPointer(_ pointer: PointerField) { self.pointer = pointer }

    func apply(_ settings: SceneSettings) {
        if settings.palette != self.settings.palette || settings.quality != self.settings.quality { renderer.invalidate() }
        self.settings = settings
        tones = PianoTones(settings.palette)
    }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        motion.update(beat: beat, frame: frame, tones: tones, amount: settings.effects.amount)
        guard !pointer.isIdle || touch != nil else { return }
        if touch == nil { touch = PianoTouch() }
        // 爆點與張力進行中，手指退到配角。
        touch?.update(pointer, motion: motion, tones: tones, gain: beat.drop.strength > 0 ? 0.4 : 1 - 0.6 * beat.tension, dt: beat.dt)
        if touch?.isActive == false { touch = nil }
    }

    func encode(_ pass: GPUPass) {
        if !renderer.encode(pass, motion: motion, touch: touch, beat: beat, tones: tones, settings: settings) {
            pass.encoder(label: "piano")?.endEncoding()
        }
    }
}
