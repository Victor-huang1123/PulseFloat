import Foundation

/// 被碰到時多畫的東西；一切都在同一個像素格上，用同一套顏色。
extension PixelPainter {
    /// 跟著滑鼠的主角：頭轉過去、跳起來伸手；靜音時在營火旁醒來、招手，再睡回去。
    func watch(_ game: PixelGame, _ touch: PixelTouch) {
        if game.camp > 0 { wakeful(game, touch); return }
        let x = heroX + Int((game.lunge + touch.offset).rounded()), leap = touch.altitude
        let ground = floor(heroX) - Int(touch.footing.rounded()), up = min(Int(max(game.altitude, leap).rounded()), max(0, ground - 21))
        var pose = PixelHeroPose(kind: .run, frame: Int((game.distance + Double(touch.travel)) / 4.2))
        pose.lift = -game.climb * 7
        look(&pose, touch)
        if game.slashAge < PixelGame.slashTime { pose.kind = .slash; pose.progress = game.slashAge / PixelGame.slashTime }
        else if up > 0 {
            pose.kind = (leap > game.altitude ? touch.isRising : game.climb > -0.15) ? .rise : .fall
            pose.frame = Int(game.clock * 12)
        }
        else if game.jumpAge < game.jumpTime + 0.07, game.jumpHeight > 9 { pose.kind = .land }
        else if game.speed < 0.25, !touch.isMoving { pose.kind = .stand; pose.frame = Int(game.clock * 8) }
        stand(pose, x, ground - up)
        if game.slashAge < PixelGame.slashTime { slash(x + 3, ground - up - 9, game.slashAge / PixelGame.slashTime) }
    }

    private func look(_ pose: inout PixelHeroPose, _ touch: PixelTouch) {
        guard touch.isWatching else { return }
        pose.looksBack = touch.gaze.x < -4
        pose.nod = touch.gaze.y > 8 ? -1 : 0
        if touch.gaze.y > 9, abs(touch.gaze.x) < 26 { pose.reach = (max(-7, min(7, Int(touch.gaze.x))), -8) }
    }

    /// 營火旁：先睜眼（頭上一個驚嘆號），坐起來，站起來招手；沒事了坐下，再打瞌睡。
    private func wakeful(_ game: PixelGame, _ touch: PixelTouch) {
        campfire(game, blaze: touch.blaze)
        let x = heroX - 3 + Int(touch.offset.rounded()), ground = floor(heroX - 3) - Int(touch.footing.rounded()), up = min(Int(touch.altitude.rounded()), max(0, ground - 21))
        let isUp = touch.awake > PixelTouch.rises && touch.tired < PixelTouch.sits
        var pose = PixelHeroPose(kind: .sit)
        if isUp {
            pose.kind = up > 0 ? (touch.isRising ? .rise : .fall) : (touch.isMoving ? .run : .wave)
            pose.frame = touch.isMoving ? Int(touch.travel / 4.2) : Int((touch.awake + touch.tired) * 11)
            look(&pose, touch)
            pose.looksBack = false
        } else if touch.awake == 0 || touch.tired > PixelTouch.dozes { pose.kind = .sleep }
        stand(pose, x, ground - up, flipped: isUp && touch.facesBack)
        if touch.awake > 0, touch.awake < 0.34 { put(PixelArt.bang, x + 2, ground - up - 24, on: actors) }
        if pose.kind == .sleep { put(PixelArt.snore, heroX + 8, floor(heroX) - 18, on: actors) }
    }

    /// 金幣、按下的那圈方塊、被打到的小怪，以及「減少動態效果」時手指照亮的地方。
    func touched(_ game: PixelGame, _ touch: PixelTouch) {
        var i = 0
        while i < touch.rings.count {
            burst(touch.rings[i])
            i += 1
        }
        i = 0
        while i < touch.events.count {
            let e = touch.events[i], x = heroX + Int(e.x.rounded())
            stomp(e, x, floor(x) - Int(e.y), game)
            i += 1
        }
        i = 0
        while i < touch.coins.count {
            let c = touch.coins[i], x = heroX + Int(c.x.rounded()), y = height - Int(c.y.rounded())
            if c.taken >= 0 { put(PixelArt.spark, x, y - Int(c.taken * 40), on: actors) }
            // 快消失的時候閃爍，和老遊戲一樣。
            else if c.age < 0.85 || Int(c.age * 24) & 1 == 0 { put(PixelArt.coin[Int(c.age * 16) & 3], x, y, on: actors) }
            i += 1
        }
        if touch.glow > 0 || touch.flash > 0 { light(Int(touch.hand.x), height - Int(touch.hand.y), 24 + 14 * touch.flash, 1.6 * touch.glow + 1.6 * touch.flash) }
    }

    /// 方形的像素往八個方向散開，中間一閃。
    private func burst(_ ring: PixelTouch.Ring) {
        let x = heroX + Int(ring.x.rounded()), y = height - Int(ring.y.rounded()), t = ring.age / 0.42, far = 5 + 17 * (1 - (1 - t) * (1 - t))
        if ring.age < 0.05 { actors.rect(x - 4, y - 4, 9, 9, Ink.white) }
        let size = t < 0.45 ? 3 : (t < 0.75 ? 2 : 1), count = 12
        var i = 0
        while i < count {
            let a = (Float(i) + 0.5) / Float(count) * 2 * .pi, d = i & 1 == 0 ? far : far * 0.72
            let px = x + Int((cos(a) * d).rounded()) - size / 2, py = y + Int((sin(a) * d).rounded()) - size / 2
            if size > 1 { actors.rect(px - 1, py - 1, size + 2, size + 2, Ink.line) }
            actors.rect(px, py, size, size, i % 3 == 0 ? Ink.white : (i % 3 == 1 ? Ink.gold + 2 : Ink.cloth + 2))
            i += 1
        }
        light(x, y, 26, 1.7 * (1 - t))
    }
}
