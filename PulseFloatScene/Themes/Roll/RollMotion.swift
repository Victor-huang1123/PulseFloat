import Foundation
import PulseFloatCore
import simd

/// 琴譜的狀態：每一次彈下是一條往上走的音條，加上琴鍵的動作與看得到的範圍。全部由 `BeatField` 與 `SpectrumFrame` 推導，靜音後回到同一排安靜的琴鍵。
struct RollMotion {
    /// 一次彈下留下的音條；彈下的那一刻是上緣，放開的那一刻是下緣。
    struct Bar {
        var key: Int = 0
        /// 彈下後、放開後經過的秒數（還按著時 `gone` 為負）。
        var age: Float = 0, gone: Float = -1
        /// 沒有放開就又彈了一次：下緣停在下一條的上緣。
        var isCut = false
        /// 爆點那一刻已經放開：往上衝、炸成火花，不會再回來。
        var isLoose = false
        /// 力度 0...1；0 是空格。
        var strength: Float = 0
        var isLeft = false
        /// 名字為了不壓到鄰居往上移幾個字級。
        var lift: Float = 0
        /// 名字走到頂之後停在離畫面上緣幾個字級的地方；0 是還在跟著音條走。
        var pin: Float = 0
        /// 位置讓給了別的名字：放開琴鍵後就淡掉。
        var isCrowded = false
        /// 名字目前的不透明度。
        var name: Float = 0
        var seed: Float = 0

        var isAlive: Bool { strength > 0 }
        var isHeld: Bool { gone < 0 }
    }

    struct Key {
        var action = KeyAction()
        /// 琴鍵裡的光、剛彈下的閃光。
        var glow: Float = 0, flash: Float = 0
        var isLeft = false
        var isStill: Bool { action.isStill && glow == 0 && flash == 0 }
    }

    static let capacity = 320
    /// 從琴鍵走到最上面的秒數。
    static let travel: Float = 3

    private(set) var heard = HeardKeys()
    private(set) var view = RollView()
    private(set) var chord = RollChord()
    private(set) var bars = [Bar](repeating: Bar(), count: capacity)
    private(set) var keys = [Key](repeating: Key(), count: HeardKeys.count)
    /// 播放中 0...1；安靜之後音條一起淡掉的程度 0...1；張力。
    private(set) var live: Float = 0, hush: Float = 0, tension: Float = 0
    /// 名字現在的字級（pt）：看得到的範圍打開時慢慢換，不會一格變小。
    private(set) var lettering: Float = 0
    private var silence: Float = 0
    private var cursor = 0, strikes = 0
    private var size = SIMD2<Float>(402, 155)

    init() {
        view.fit(size.x)
        lettering = nameSize
    }

    var isSettled: Bool {
        guard live == 0, tension == 0, chord.presence == 0, view.isSettled, !hasBars else { return false }
        var i = 0
        while i < keys.count {
            if !keys[i].isStill { return false }
            i += 1
        }
        return true
    }

    private var hasBars: Bool {
        var i = 0
        while i < bars.count {
            if bars[i].isAlive { return true }
            i += 1
        }
        return false
    }

    /// 畫面多大（pt）；名字與看得到的範圍依它排。
    mutating func fit(_ size: SIMD2<Float>) {
        self.size = size
        view.fit(size.x)
    }

    mutating func update(beat: BeatField, frame: SpectrumFrame) {
        let dt = beat.dt, isPlaying = beat.activity > 0
        heard.update(beat: beat, frame: frame)
        live = approach(live, isPlaying ? 1 : 0, dt: dt, attack: 0.2, release: 0.35, snap: 4e-3)
        tension = approach(tension, beat.tension, dt: dt, attack: 0.06, release: beat.drop.strength > 0 ? 0.05 : 0.22)
        silence = isPlaying ? 0 : silence + dt
        hush = isPlaying ? max(0, hush - dt / 0.25) : min(1, hush + (silence > 0.7 ? dt / 1.4 : 0))
        view.update(heard.keys, isPlaying: isPlaying, dt: dt)
        chord.update(heard.keys, isPlaying: isPlaying, dt: dt)
        lettering = hasBars ? approach(lettering, nameSize, dt: dt, attack: 0.1, release: 0.1, snap: 0.02) : nameSize
        advanceBars(dt, drop: beat.drop, isHit: beat.dropHit != nil)
        play(dt, drop: beat.drop)
    }

    // MARK: - 音條

    private mutating func advanceBars(_ dt: Float, drop: BeatPulse, isHit: Bool) {
        let isOver = hush == 1, isShattered = drop.strength == 0 || drop.age > RollDrop.shatter
        var i = 0
        while i < bars.count {
            if bars[i].isAlive {
                bars[i].age += dt
                if bars[i].gone >= 0 {
                    bars[i].gone += dt
                } else if !heard.keys[bars[i].key].isDown {
                    bars[i].gone = 0
                }
                if isHit, bars[i].gone >= 0 { bars[i].isLoose = true }
                if bars[i].gone > Self.travel || isOver || (bars[i].isLoose && isShattered) { bars[i] = Bar() }
            }
            i += 1
        }
    }

    private mutating func play(_ dt: Float, drop: BeatPulse) {
        var struck = false, i = 0
        while i < keys.count {
            let heard = heard.keys[i]
            var key = keys[i]
            if heard.strike > 0 {
                release(i)
                add(i, heard)
                if key.action.press > 0.3 { key.action.lift() }
                (key.isLeft, key.flash, struck) = (heard.isLeft, 0.55 + 0.45 * heard.strike, true)
            } else {
                key.flash = approach(key.flash, 0, dt: dt, attack: 0, release: 0.11, snap: 4e-3)
            }
            // 滑奏的光經過時，琴鍵也跟著沉一下。
            let ghost = drop.strength > 0 ? drop.strength * RollDrop.press(age: drop.age, along: PianoLayout.keys[i].along) : 0
            key.action.advance(to: max(heard.isDown ? 1 : 0, ghost), dt: dt)
            key.glow = approach(key.glow, heard.isDown ? 0.88 + 0.12 * heard.level : 0, dt: dt, attack: 0.004, release: 0.07, snap: 4e-3)
            keys[i] = key
            i += 1
        }
        if struck { arrangeNames() }
        pinNames()
        fadeNames(dt)
    }

    private mutating func release(_ key: Int) {
        var i = 0
        while i < bars.count {
            if bars[i].isAlive, bars[i].key == key, bars[i].gone < 0.05 { (bars[i].gone, bars[i].isCut) = (max(0, bars[i].gone), true) }
            i += 1
        }
    }

    /// 從上一次的下一格開始找空格；全滿時換掉最舊的。
    private mutating func add(_ key: Int, _ heard: HeardKeys.Key) {
        var slot = cursor, step = 0, oldest = cursor
        while step < Self.capacity {
            let at = (cursor + step) % Self.capacity
            if !bars[at].isAlive { slot = at; break }
            if bars[at].age > bars[oldest].age { oldest = at }
            step += 1
        }
        if step == Self.capacity { slot = oldest }
        cursor = (slot + 1) % Self.capacity
        strikes &+= 1
        // 名字還沒排過：`lift` 為負。
        bars[slot] = Bar(key: key, strength: 0.35 + 0.65 * heard.strike, isLeft: heard.isLeft, lift: -1, name: 1,
                         seed: (Float(strikes % 4096) * 0.618_034).truncatingRemainder(dividingBy: 1))
    }

    // MARK: - 名字

    /// 字級（pt）：跟著白鍵的寬度，太小就讀不出來。
    var nameSize: Float { Self.nameSize(whiteWidth: size.x / max(1, view.goalSpan)) }
    static func nameSize(whiteWidth: Float) -> Float { min(17, max(7.6, whiteWidth * 0.68)) }

    /// 名字的中心離音條上緣幾個字級（往下為正）；同時彈下的音，名字排在同一行。
    static func nameOffset(_ bar: Bar) -> Float { 0.53 - max(0, bar.lift) }
    /// 名字最高停在離畫面上緣幾個字級的地方；兩行名字的距離。
    private static let ceiling: Float = 0.75, line: Float = 0.84

    /// 音條一秒走幾個字級。
    private var flow: Float { size.y * RollStage.lane / Self.travel / lettering }
    /// 名字的中心離畫面上緣幾個字級：跟著音條的上緣走，到頂之後停在 `pin`。
    func nameRow(_ bar: Bar) -> Float { max((Self.travel - bar.age) * flow + Self.nameOffset(bar), bar.pin) }
    /// 名字還看得到多少：音條的下緣走到名字旁邊時已經淡掉。rows 是再往上走幾個字級之後。
    func nameFade(_ bar: Bar, after rows: Float = 0) -> Float {
        RollStage.fade(max(0, bar.gone) + (max(0, bar.pin - Self.ceiling) + rows) / flow)
    }

    /// 替剛彈下的音排名字。所有音條以同樣的速度往上走，彼此的距離不變，所以排一次就不必再動：
    /// 先放力度大的；被壓到就往上移一點，移太遠還放不下的、還有很快連彈的同一個鍵，只在按著時顯示。
    private mutating func arrangeNames() {
        let scale = nameScale
        while true {
            var next = -1, i = 0
            while i < bars.count {
                if bars[i].isAlive, bars[i].lift < 0, next < 0 || bars[i].strength > bars[next].strength { next = i }
                i += 1
            }
            guard next >= 0 else { return }
            bars[next].lift = 0
            var tries = 0
            while let lift = clearance(next, scale: scale) {
                tries += 1
                guard tries < 5, lift < 1.75 else { (bars[next].isCrowded, bars[next].lift) = (true, 0); break }
                bars[next].lift = lift
            }
        }
    }

    /// 壓到別的名字時，要往上移幾個字級才剛好讓開；沒有壓到是 nil。
    private func clearance(_ index: Int, scale: SIMD2<Float>) -> Float? {
        let bar = bars[index]
        var i = 0
        while i < bars.count {
            let other = bars[i]
            if i != index, other.isAlive, other.lift >= 0, !other.isCrowded, let gap = Self.overlap(bar, other, scale: scale) {
                // 同一個鍵的名字疊上去就分不出是哪一條的：讓給前一個。
                return bar.lift + gap + (bar.key == other.key ? .infinity : Self.line)
            }
            i += 1
        }
        return nil
    }

    /// 白鍵的寬度、音條每秒走的距離，以字級為單位。
    private var nameScale: SIMD2<Float> {
        SIMD2(size.x / max(1, view.goalSpan), size.y * RollStage.lane / Self.travel) / nameSize
    }

    /// 兩個名字疊在一起時，`a` 比 `b` 低幾個字級；沒有疊到是 nil。
    private static func overlap(_ a: Bar, _ b: Bar, scale: SIMD2<Float>) -> Float? {
        guard sharesColumn(a, b, scale: scale) else { return nil }
        let gap = nameOffset(a) - nameOffset(b) + (b.age - a.age) * scale.y
        return abs(gap) < 0.82 ? gap : nil
    }

    /// 排在同一行會不會碰到。
    private static func sharesColumn(_ a: Bar, _ b: Bar, scale: SIMD2<Float>) -> Bool {
        let wide = (NoteGlyphs.widths[a.key] + NoteGlyphs.widths[b.key]) * 0.5 + 0.06
        return abs(PianoLayout.keys[a.key].x - PianoLayout.keys[b.key].x) * scale.x < wide
    }

    /// 名字走到頂就停住；隔壁鍵的名字已經停在那裡、而且還要待一陣子時，停在它下面。
    private mutating func pinNames() {
        let scale = nameScale
        var i = 0
        while i < bars.count {
            let bar = bars[i]
            if bar.isAlive, bar.pin == 0, !bar.isCrowded {
                let row = nameRow(bar)
                if row < Self.ceiling + 3 * Self.line {
                    var stop = Self.ceiling, j = 0
                    while j < bars.count {
                        let other = bars[j]
                        if other.pin > 0, other.key != bar.key, nameFade(other, after: Self.line) > 0.35, Self.sharesColumn(bar, other, scale: scale) {
                            stop = max(stop, other.pin + Self.line)
                        }
                        j += 1
                    }
                    if row <= stop { bars[i].pin = stop }
                }
            }
            i += 1
        }
    }

    /// 排不下的名字只在按著時顯示；這段時間裡，底下已經放開的名字先讓開，之後再回來。
    private mutating func fadeNames(_ dt: Float) {
        let scale = nameScale
        var guests = 0, i = 0
        while i < bars.count {
            if Self.isGuest(bars[i]) { guests += 1 }
            i += 1
        }
        i = 0
        while i < bars.count {
            let bar = bars[i]
            if bar.isAlive {
                let isShown = bar.isCrowded ? Self.isGuest(bar) : bar.isHeld || guests == 0 || !isCovered(bar, scale: scale)
                bars[i].name = approach(bar.name, isShown ? 1 : 0, dt: dt, attack: 0.08, release: 0.04, snap: 0.01)
            }
            i += 1
        }
    }

    private static func isGuest(_ bar: Bar) -> Bool { bar.isAlive && bar.isCrowded && bar.isHeld && bar.age < 0.5 }

    private func isCovered(_ bar: Bar, scale: SIMD2<Float>) -> Bool {
        var i = 0
        while i < bars.count {
            if Self.isGuest(bars[i]), Self.overlap(bar, bars[i], scale: scale) != nil { return true }
            i += 1
        }
        return false
    }
}
