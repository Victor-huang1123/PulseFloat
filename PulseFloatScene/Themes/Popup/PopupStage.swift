import Foundation
import PulseFloatCore
import simd

/// 把一幀的狀態排成卡片：場景、頻譜、彈簧片、主角。順序由前到後，前面的先畫，後面被擋住的就不必算光。
struct PopupStage {
    let motion: PopupMotion
    let beat: BeatField
    let amount: Float
    let isThumbnail: Bool
    /// 有人碰的時候才有。
    let touch: PopupTouch?
    private var bounces = [Float](repeating: 0, count: PopupLayout.layers)

    private var isDropping: Bool { beat.drop.strength > 0 }

    init(motion: PopupMotion, beat: BeatField, amount: Float, isThumbnail: Bool, touch: PopupTouch? = nil) {
        self.touch = touch
        self.motion = motion
        self.beat = beat
        self.amount = amount
        self.isThumbnail = isThumbnail
        var i = 0
        while i < bounces.count {
            bounces[i] = PopupMotion.bounce(beat, layer: i) * min(1.4, amount)
            i += 1
        }
    }

    /// 一片紙這時摺下去多少（0 立直、1 平放）與往前晃的角度。
    private func fold(layer: Int, x: Float, isOld: Bool) -> SIMD2<Float> {
        let depth = Self.sink(isOld ? motion.foldAtDrop : motion.fold, layer: layer), age = beat.drop.age
        if isOld { return SIMD2(depth + (1 - depth) * PopupDrop.collapse(age), 0) }
        guard isDropping else { return SIMD2(depth, 0) }
        let rise = PopupDrop.rise(age, layer: layer, x: x)
        return SIMD2(max(depth, rise.x), rise.y)
    }

    /// 張力把一層層的紙由後往前摺下去；頻譜那兩排最後才倒。
    static func sink(_ tension: Float, layer: Int) -> Float {
        let order: Float = layer == 3 || layer == 4 ? 4.6 : Float(PopupLayout.layers - 1 - layer) * 0.62
        return PopupDrop.smooth(0, 1, tension * 1.75 - order * 0.16)
    }

    func build(into cards: inout [PopupCard]) {
        cards.removeAll(keepingCapacity: true)
        let library = isThumbnail ? PopupLayout.thumbnails : PopupLayout.chapters
        let isTurning = isDropping && beat.drop.age < PopupDrop.turned
        if !isThumbnail { appendJacks(into: &cards) }
        append(library[motion.chapter.rawValue], isOld: false, isTurning: isTurning, into: &cards)
        touch?.bend(&cards, from: 0)
        let count = cards.count
        appendHero(motion.chapter, isOld: false, into: &cards)
        if let touch {
            let place = PopupHero.stance(motion.chapter).place
            touch.bend(&cards, from: count, foot: SIMD3(place.x, PopupLayout.pageHeight(place.x), place.z))
            PopupGadget.build(touch.gadgets, motion.chapter, into: &cards)
        }
        if isTurning {
            append(library[motion.previous.rawValue], isOld: true, isTurning: true, into: &cards)
            appendHero(motion.previous, isOld: true, into: &cards)
        }
    }

    // MARK: - 場景與頻譜

    private func append(_ pieces: [PopupPiece], isOld: Bool, isTurning: Bool, into cards: inout [PopupCard]) {
        // 翻頁途中舊的右半邊跟著紙的正面走，新的左半邊平貼在紙背上一起翻過來。
        let atlas = PopupAtlas.shared, rides: Float = isOld || !isTurning ? 1 : 2
        let sway = motion.swing * min(1.3, amount)
        var i = 0
        while i < pieces.count {
            let piece = pieces[i]
            i += 1
            // 舊的左半邊已經被落下的紙壓在底下。
            if isOld, piece.x < 0.3, beat.drop.age > 0.40 { continue }
            let state = fold(layer: piece.layer, x: piece.x, isOld: isOld), size = atlas.size(piece.art) * piece.scale
            // 平躺的紙不會跳。
            let bounce = bounces[piece.layer] * (1 - state.x), press = isDropping ? PopupDrop.press(beat.drop.age, x: piece.x, isOld: isOld) : 0
            var x = piece.x, y = piece.y, slide: Float = 0, width = size.x, height = size.y, turn: Float = 0, shrink: Float = 1, isWhole = false
            var card = PopupCard()
            card.more = SIMD4(rides, 1 - state.x, 1, piece.isFlipped ? -1 : 1)
            card.look = SIMD4(piece.papers, 0, 0, piece.seed)
            var pitch = 0.15 * bounce * (1 - 0.06 * Float(piece.layer)) + state.y * 0.75 + 0.012 * sway * beat.wave(0.9, Double(piece.x) * 1.7)
            switch piece.role {
            case .fixed:
                y += max(0, bounce) * 0.11
            case .strip(let index):
                let stretch = isThumbnail ? 2 : 1
                var level = motion.levels[index * stretch].x
                if isThumbnail { level = max(level, motion.levels[index * stretch + 1].x) }
                // 紙片由書頁的切縫往上滑；大鼓時整排往上一彈，低音那一側彈得最多。
                let low = 1 - Float(index * stretch) / Float(PopupLayout.strips)
                // 一半立刻跳起，另一半是由書背往兩側傳出去的波。
                let ripple = PopupMotion.bounce(beat, layer: piece.layer, delay: abs(piece.x) * 0.030) * min(1.4, amount)
                let shown = PopupLayout.restHeight(piece.x, piece.seed) + pow(max(0, level), 1.6) * 1.90 + bounce * (0.12 + 0.20 * low) + ripple * 0.22
                slide = height - min(height - 0.02, max(0.12, shown))
                pitch *= 0.7
                turn = 0.10 * sin(piece.seed * 40) + 0.08 * bounce * (piece.seed > 0.5 ? 1 : -1)
            case .cloud(let drift):
                x += drift * 0.55 * sway * beat.wave(0.17, Double(piece.x))
                y += 0.05 * bounce - 0.03 * sway * beat.wave(0.6, Double(piece.x) * 2)
                y *= 1 - state.x
                shrink = 1 - state.x * 0.9
                pitch = 0
                isWhole = true
                appendStrut(x: x, z: piece.z - 0.02, top: y + size.y * 0.3 * shrink, rides: rides, into: &cards)
            case .rosette:
                shrink = (1 - state.x) * (1 + 0.055 * bounce)
                y = (y + size.y / 2) * (1 - state.x) - size.y / 2 * shrink
                card.look.z = 40
                isWhole = true
                pitch = 0
            case .tram:
                x += 0.9 + sway * 3.0 * beat.wave(0.19)
                y += max(0, bounce) * 0.17
            case .planet:
                y += 0.05 * bounce
                y *= 1 - state.x
                shrink = 1 - state.x * 0.95
                isWhole = true
                appendStrut(x: x, z: piece.z - 0.03, top: (y + 0.3) * shrink, rides: rides, into: &cards)
            case .ring:
                shrink = 1 - state.x * 0.95
                isWhole = true
                pitch = 0
            }
            width *= shrink
            height *= shrink
            if width < 0.01 || height - slide < 0.01 { continue }
            var right = SIMD3<Float>(cos(turn), 0, sin(turn)), up = SIMD3<Float>(0, cos(pitch), sin(pitch))
            var base = SIMD3(x, PopupLayout.pageHeight(x) + y + 0.003, piece.z)
            if case .rosette = piece.role {
                // 繞自己的中心轉。
                let a = -motion.wheel.x, center = base + SIMD3(0, height / 2, 0)
                right = SIMD3(cos(a), sin(a), 0)
                up = SIMD3(-sin(a), cos(a), 0)
                base = center - up * (height / 2)
            } else if case .ring = piece.role {
                // 環斜斜地套在星球上：中心和星球相同，平面幾乎躺平。
                let planet = atlas.size(.planet).y * 1.18, tilt: Float = 0.30 + 0.05 * bounce, a: Float = 0.24
                let center = SIMD3(x, PopupLayout.pageHeight(x) + (piece.y + 0.05 * bounce) * (1 - state.x) + planet / 2 * shrink, piece.z)
                right = SIMD3(cos(a), sin(a), 0)
                up = simd_normalize(SIMD3(-sin(a) * sin(tilt), cos(a) * sin(tilt), -cos(tilt)))
                base = center - up * (height / 2)
                card.more.w = 2
            }
            card.origin = SIMD4(base, slide)
            card.right = SIMD4(right, width)
            if isWhole { card.more.y = 0 }
            card.up = SIMD4(up, height)
            card.fold = SIMD4(isWhole ? 0 : state.x * (1.50 + 0.07 * press) + max(0, -bounce) * 0.10, piece.creases, piece.fold, isWhole ? 0 : 0.03 * bounce)
            card.rect = atlas.cells[piece.art.rawValue].rect
            cards.append(card)
        }
    }

    /// 撐住雲、星星與主角的細紙條。
    private func appendStrut(x: Float, z: Float, top: Float, rides: Float, into cards: inout [PopupCard]) {
        guard top > 0.05, !isThumbnail else { return }
        var card = PopupCard()
        card.origin = SIMD4(x, PopupLayout.pageHeight(x), z, 0)
        card.right.w = 0.045
        card.up.w = top
        card.rect = PopupAtlas.shared.cells[PopupArt.plain.rawValue].rect
        card.look.x = PopupLayout.papers(.cream, .cream, .cream)
        card.more.x = rides
        cards.append(card)
    }

    // MARK: - 彈簧片

    private func appendJacks(into cards: inout [PopupCard]) {
        let art: PopupArt = switch motion.chapter {
        case .city, .forest: .bird
        case .sea: .fish
        case .space: .star
        }
        let tones = [PopupLayout.papers(.cream, .accent, .foil), PopupLayout.papers(.accent, .cream, .foil), PopupLayout.papers(.foil, .cream, .accent)]
        var i = 0
        while i < motion.jacks.count {
            let jack = motion.jacks[i], reach = jack.reach
            let x = PopupJack.places[i], z: Float = 0.42 + 0.10 * Float(i % 2)
            i += 1
            guard reach > 0.02 else { continue }
            let tall = (0.75 + 1.15 * jack.strength * jack.strength) * min(1.25, 0.6 + 0.4 * amount) * reach * (1 - motion.fold)
            let base = SIMD3(x, PopupLayout.pageHeight(x), z), lean = (jack.seed - 0.5) * 0.24 + 0.10 * sin(jack.age * 21) * exp(-jack.age * 5)
            let up = SIMD3(sin(lean), cos(lean), 0), right = SIMD3(cos(lean), -sin(lean), 0)
            // 彈簧片是一條風琴摺，伸得越長摺得越開。
            let spring = Float(9), panel: Float = 0.26, open = min(0.98, tall / (spring * panel))
            var strip = PopupCard()
            strip.origin = SIMD4(base, 0)
            strip.right = SIMD4(right, 0.085)
            strip.up = SIMD4(up, spring * panel)
            strip.fold = SIMD4(acos(open), spring, 0, 0)
            strip.rect = PopupAtlas.shared.cells[PopupArt.plain.rawValue].rect
            strip.look = SIMD4(PopupLayout.papers(.cream, .cream, .cream), 0, 0, 0)
            strip.more = SIMD4(0, 0.6, 1, 2)
            cards.append(strip)
            let size = PopupAtlas.shared.size(art) * (0.72 + 0.34 * jack.strength) * min(1, reach * 1.6)
            let tilt = lean * 2 + 0.22 * sin(jack.age * 17 + 1) * exp(-jack.age * 3.5)
            var body = PopupCard()
            body.right = SIMD4(cos(tilt), -sin(tilt), 0, size.x)
            body.up = SIMD4(sin(tilt), cos(tilt), 0, size.y)
            body.origin = SIMD4(base + up * tall - SIMD3(sin(tilt), cos(tilt), 0) * size.y * 0.35 + SIMD3(0, 0, 0.05), 0)
            body.rect = PopupAtlas.shared.cells[art.rawValue].rect
            body.look = SIMD4(tones[i % tones.count], 0, 0, jack.seed)
            body.more = SIMD4(0, 0, 1, jack.seed > 0.5 ? -2 : 2)
            cards.append(body)
        }
    }

    // MARK: - 主角

    /// 主角離開書、飛近鏡頭時自己的陰影貼圖對準哪裡：xyz 中心、w 涵蓋範圍的倒數；0 表示用不到。
    var heroLight: SIMD4<Float> {
        guard isDropping, !isThumbnail, PopupDrop.approach(beat.drop.age) > 0, let hero = heroStage(motion.chapter, isOld: false) else { return .zero }
        return SIMD4(hero.pose.point(PopupHero.stance(motion.chapter).middle), 1 / 3.1)
    }

    /// 主角這一刻的姿勢、離鏡頭多近、還沒離開書背多少；完全收起來時為 nil。
    private func heroStage(_ chapter: PopupChapter, isOld: Bool) -> (pose: PopupPose, home: SIMD3<Float>, near: Float, leaving: Float)? {
        let stance = PopupHero.stance(chapter), age = beat.drop.age, bounce = bounces[2], sway = motion.swing * min(1.3, amount)
        // 張力一開始就先收起主角。
        var down = Self.sink(isOld ? motion.foldAtDrop : motion.fold, layer: 7), near: Float = 0, spin: Float = 0, lift: Float = 0
        if isOld {
            down = max(down, PopupDrop.collapse(age))
        } else if isDropping {
            down = max(down, 1 - PopupDrop.hatch(age))
            near = PopupDrop.approach(age)
            spin = PopupDrop.spin(age)
            lift = PopupDrop.settle(age)
        }
        guard down < 0.985 else { return nil }
        // 演出時往後讓一點，整個機關才看得完整。
        let act = isDropping && !isOld ? PopupDrop.gesture(age) : 0
        var home = stance.place
        home.y = home.y * (1 - down) + PopupLayout.pageHeight(home.x) + 0.10 * bounce + 0.05 * sway * beat.wave(0.8) + 0.16 * lift
        home.x += 0.10 * sway * beat.wave(0.33, 0.7)
        // 由書背中央竄出來，直直衝向鏡頭，再收回原位。
        let back = PopupTheme.cameraBack, close = back * (PopupTheme.cameraDistance - stance.distance) + PopupTheme.cameraUp * PopupTheme.sightline(stance.distance)
        let start = SIMD3<Float>(0.3, 0.3, 0.1), leaving = isDropping && !isOld ? 1 - PopupDrop.smooth(0.9, 1.5, age) : 0
        let rest = home + (start - home) * leaving
        let scale = (stance.scale + (stance.closeScale - stance.scale) * near) * (1 - stance.yield * act)
        var pose = PopupPose(origin: rest + (close - rest) * near, yaw: stance.yaw + (stance.closeYaw - stance.yaw) * near + (stance.isLooping ? 0 : spin) + 0.34 * act * (age - 1.3) + 0.30 * sway * beat.wave(0.37) * (1 - near),
                             pitch: stance.closePitch * near,
                             roll: stance.roll + (stance.closeRoll - stance.roll) * near + 0.06 * bounce + 0.03 * sway * beat.wave(0.55, 1.2) - (stance.isLooping ? spin : 0),
                             scale: scale * (1 - 0.82 * down), open: 1 - down)
        pose.origin -= pose.direction(stance.middle) * (scale * near) - stance.drift * (act * (0.70 + 0.55 * (age - 1)))
        return (pose, home, near, leaving)
    }

    private func appendHero(_ chapter: PopupChapter, isOld: Bool, into cards: inout [PopupCard]) {
        guard let (pose, home, near, leaving) = heroStage(chapter, isOld: isOld) else { return }
        // 主角飛回來時，紙條由書頁往上伸去接住它。
        let reach = 1 - PopupDrop.smooth(0, 0.30, max(near, leaving))
        appendStrut(x: home.x, z: home.z - 0.03, top: (home.y - PopupLayout.pageHeight(home.x) + 0.2) * reach, rides: 1, into: &cards)
        PopupHero.build(chapter, pose, bounce: bounces[2], phase: Float(beat.angle(0.42)), swing: motion.swing * min(1.3, amount), turn: isDropping && !isOld ? PopupGesture.headTurn * PopupDrop.gesture(beat.drop.age) : 0,
                        isThumbnail: isThumbnail, into: &cards)
        if isDropping, !isOld, !isThumbnail { PopupGesture.build(chapter, pose, age: beat.drop.age, into: &cards) }
    }
}
