import Foundation

/// 琴譜左上角的和弦名：換和弦時新的從下面浮上來，舊的往上淡出；聽不出是什麼和弦或沒有聲音時不見。
struct RollChord {
    private(set) var reader = ChordReader()
    private(set) var line = NoteGlyphs.Line(), last = NoteGlyphs.Line()
    private var chord: Chord?
    /// 換成現在這個之後幾秒。
    private var age: Float = 1

    /// 整個名字看得到多少 0...1。
    var presence: Float { reader.presence }
    /// 新的名字出現了多少；舊的還剩多少。
    var arrival: Float { PianoDrop.smooth(0, 0.14, age) }
    var farewell: Float { 1 - PianoDrop.smooth(0, 0.10, age) }

    mutating func update(_ keys: [HeardKeys.Key], isPlaying: Bool, dt: Float) {
        reader.update(keys, isPlaying: isPlaying, dt: dt)
        age = min(1, age + dt)
        guard reader.chord != chord else { return }
        chord = reader.chord
        guard let chord else { return }
        last = presence > 0.05 ? line : NoteGlyphs.Line()
        line = NoteGlyphs.line(chord)
        age = 0
    }
}
