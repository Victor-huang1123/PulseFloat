import Foundation

/// 主角：戴著白色狐耳兜帽、圍長圍巾的小旅人。身體分件畫在小畫布上再一起描邊，
/// 所以每個姿勢都有乾淨的輪廓；圍巾與兜帽的耳朵慢半拍跟上。
struct PixelHeroPose {
    enum Kind: Equatable { case run, rise, fall, land, slash, charge, fire, cheer, stand, wave, sit, sleep }
    var kind = Kind.run
    /// 跑步是 0..<8 的影格；其他姿勢是 12 fps 的計數。
    var frame = 0
    /// 揮劍的進度 0...1。
    var progress: Float = 0
    /// 圍巾末端往上（負）或往下甩的格數。
    var lift: Float = 0
    /// 回頭、抬頭（負的往上），以及伸手去搆的地方（相對於肩膀）。
    var looksBack = false
    var nod = 0
    var reach: (Int, Int)?
}

final class PixelHero {
    /// 腳底中央在畫布上的位置。
    static let anchorX = 30, anchorY = 38
    let canvas = PixelCanvas(width: 60, height: 42)

    /// 一條腿在 8 格裡的膝蓋與腳（相對於髖部，x 向前、y 向下）；另一條腿差 4 格。
    private static let stride: [(knee: (Int, Int), foot: (Int, Int))] = [
        ((2, 2), (4, 4)), ((2, 2), (2, 5)), ((1, 2), (0, 5)), ((-1, 3), (-3, 5)),
        ((-1, 2), (-5, 3)), ((0, 3), (-4, 1)), ((2, 2), (-1, 3)), ((3, 1), (3, 3)),
    ]

    private static let head = PixelSprite("""
    ..w.....w..
    ..ww...ww..
    ..wrw.wrw..
    ..wwwwwww..
    .gwwwwwwww.
    .gwwwwwwwww
    .gwwwssssss
    .gwws#ss#ss
    .ggws#ss#ss
    ..ggwsssss.
    """)
    private static let headBlink = PixelSprite("""
    ..w.....w..
    ..ww...ww..
    ..wrw.wrw..
    ..wwwwwww..
    .gwwwwwwww.
    .gwwwwwwwww
    .gwwwssssss
    .gwwsssssss
    .ggws##s##s
    ..ggwsssss.
    """)

    func compose(_ pose: PixelHeroPose) {
        let c = canvas
        c.clear()
        c.originX = Self.anchorX
        c.originY = Self.anchorY
        defer { c.originX = 0; c.originY = 0 }
        if pose.kind == .sit || pose.kind == .sleep { rest(pose) } else { upright(pose) }
    }

    private func upright(_ pose: PixelHeroPose) {
        let c = canvas
        var bob = 0, lean = 0
        var front: (knee: (Int, Int), foot: (Int, Int)) = ((1, 2), (1, 5)), back: (knee: (Int, Int), foot: (Int, Int)) = ((-1, 2), (-2, 5))
        // 手相對於肩膀。
        var handA = (3, 3), handB = (-3, 3)
        switch pose.kind {
        case .run:
            let f = pose.frame & 7
            front = Self.stride[f]; back = Self.stride[(f + 4) & 7]
            bob = [0, 1, 0, -1][f & 3]
            lean = 1
            let swing = [4, 3, 1, -2, -4, -3, 0, 3][f]
            handA = (-swing, abs(swing) > 2 ? 2 : 4); handB = (swing, abs(swing) > 2 ? 2 : 4)
        case .rise: front = ((3, 0), (3, 3)); back = ((-1, 2), (-3, 5)); handA = (4, -3); handB = (-4, -1); bob = -1
        case .fall: front = ((2, 1), (4, 3)); back = ((-2, 1), (-3, 3)); handA = (4, -4); handB = (-5, -3)
        case .land: front = ((3, 0), (3, 2)); back = ((-3, 0), (-3, 2)); handA = (4, 1); handB = (-4, 1); bob = 3
        case .slash:
            front = ((3, 1), (5, 4)); back = ((-1, 2), (-4, 4)); lean = 2; bob = 1
            handA = pose.progress < 0.25 ? (3, -4) : (pose.progress < 0.6 ? (6, 0) : (4, 4)); handB = (-4, 2)
        case .charge: front = ((2, 1), (4, 4)); back = ((-3, 1), (-4, 4)); bob = 1 + (pose.frame & 1); handA = (6, -1); handB = (-3, 2)
        case .fire: front = ((3, 1), (5, 4)); back = ((-3, 2), (-6, 4)); bob = 1; lean = -1; handA = (9, 0); handB = (7, 1)
        case .cheer: handA = (7, -7); handB = (-7, -7); bob = pose.frame % 4 < 2 ? 0 : 1; front = ((1, 2), (2, 5)); back = ((-1, 2), (-2, 5))
        case .wave: handA = pose.frame % 6 < 3 ? (6, -6) : (3, -9); bob = pose.frame % 12 < 6 ? 0 : 1
        case .stand, .sit, .sleep: bob = pose.frame % 8 < 4 ? 0 : 1
        }
        if let reach = pose.reach, pose.kind != .slash { handA = reach }
        // 蹲低時腳留在地上。
        let hipY = -6 + max(0, bob), top = hipY - 5
        scarf(x: lean - 3, y: top + 1, pose)
        arm(lean - 1, top + 1, handB, Ink.cloth)
        leg(-1, hipY, back, shade: true, planted: pose.kind != .rise && pose.kind != .fall)
        leg(1, hipY, front, shade: false, planted: pose.kind != .rise && pose.kind != .fall)
        // 斗篷下的短衣。
        c.rect(lean - 3, top, 6, 6, Ink.mid + 1)
        c.rect(lean - 3, top, 1, 6, Ink.mid)
        c.rect(lean + 1, top, 2, 5, Ink.mid + 2)
        c.rect(lean - 3, top + 4, 6, 1, Ink.gold + 1)
        c.put(lean + 1, top + 4, Ink.gold + 2)
        c.draw(pose.kind == .cheer ? Self.headBlink : Self.head, lean - (pose.looksBack ? 6 : 5), top - 9 + (bob < 0 ? 1 : 0) + pose.nod, flipped: pose.looksBack)
        // 圍巾在下巴前繞一圈。
        c.rect(lean - 3, top, 7, 2, Ink.cloth + 1)
        c.rect(lean - 1, top, 5, 1, Ink.cloth + 2)
        c.outline()
        // 前面的手在輪廓之上，另外描一圈就好。
        arm(lean + 1, top + 2, handA, Ink.cloth + 1)
    }

    private func leg(_ x: Int, _ y: Int, _ joints: (knee: (Int, Int), foot: (Int, Int)), shade: Bool, planted: Bool) {
        let c = canvas, cloth = shade ? Ink.ground : Ink.ground + 1
        let kneeX = x + joints.knee.0, kneeY = min(-2, y + joints.knee.1)
        let footX = x + joints.foot.0, footY = planted ? min(-1, y + joints.foot.1) : y + joints.foot.1
        c.line(x - 1, y, kneeX - 1, kneeY, cloth, thick: true)
        c.line(kneeX - 1, kneeY, footX - 1, footY, cloth, thick: true)
        c.rect(footX - 1, footY - 1, 3, 2, shade ? Ink.cloth : Ink.cloth + 1)
        if !shade { c.put(footX, footY - 1, Ink.cloth + 2) }
    }

    private func arm(_ x: Int, _ y: Int, _ hand: (Int, Int), _ sleeve: UInt8) {
        let c = canvas
        c.line(x, y, x + hand.0, y + hand.1, sleeve, thick: true)
        c.rect(x + hand.0, y + hand.1, 2, 2, Ink.skin + 1)
    }

    private func scarf(x: Int, y: Int, _ pose: PixelHeroPose) {
        let c = canvas
        let calm = pose.kind == .stand || pose.kind == .cheer || pose.kind == .wave
        var i = 0
        while i < 13 {
            let t = Float(i) / 12
            let wave = sin(Float(pose.frame) * .pi / 4 - Float(i) * 0.75) * (0.4 + t * 1.8)
            let px = x - (calm ? i * 2 / 3 : i), py = y + Int((wave + pose.lift * t * t + (calm ? t * 6 : t * 1.5)).rounded())
            c.rect(px, py, 1, i > 10 ? 1 : 2, Ink.cloth + 1)
            c.put(px, py, i % 5 == 4 ? Ink.gold + 2 : Ink.cloth + 2)
            i += 1
        }
    }

    /// 坐在火邊；sleep 時頭垂下來、眼睛閉上，圍巾裹在身上。
    private func rest(_ pose: PixelHeroPose) {
        let c = canvas, asleep = pose.kind == .sleep
        c.rect(-5, -7, 8, 6, Ink.mid + 1)
        c.rect(-5, -7, 1, 6, Ink.mid)
        c.rect(1, -6, 2, 4, Ink.mid + 2)
        // 盤起的腿。
        c.rect(-4, -3, 11, 3, Ink.ground + 1)
        c.rect(-4, -1, 11, 1, Ink.ground)
        c.rect(6, -4, 3, 3, Ink.cloth + 1); c.put(7, -4, Ink.cloth + 2)
        c.draw(asleep ? Self.headBlink : Self.head, -5 + (asleep ? 1 : 0), -17 + (asleep ? 2 : 0))
        c.rect(-6, -7, 10, 2, Ink.cloth + 1)
        c.rect(-3, -7, 7, 1, Ink.cloth + 2)
        c.rect(-8, -5, 3, 5, Ink.cloth + 1); c.rect(-8, -5, 1, 4, Ink.cloth + 2); c.rect(-9, -1, 4, 1, Ink.cloth)
        c.put(-7, -2, Ink.gold + 2)
        c.rect(3, -5, 2, 2, Ink.skin + 1)
        c.outline()
    }
}
