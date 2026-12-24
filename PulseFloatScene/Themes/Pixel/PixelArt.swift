/// 手畫的小圖：小怪、道具、營火、地磚、字。字元對照見 `Ink.index`；外框線由畫布統一加。
enum PixelArt {
    // MARK: 小怪（面向左，兩格一循環）

    /// 頭上長葉子的果凍、舉著尾巴的蠍子、戴毛球帽的雪球、自己會走路的蠟燭幽靈。
    static let foes: [[PixelSprite]] = [
        [PixelSprite("""
        .....GG...
        ..GG.m....
        ...mm.....
        ..FFFFf...
        .FFwffff..
        .Ffffffff.
        Ff#ff#fffd
        ff#ff#fffd
        .dfffffdd.
        """), PixelSprite("""
        ..........
        ..GG..GG..
        ....mm....
        ..........
        ..FFFFff..
        FFFwfffff.
        Ff#ff#fffd
        ff#ff#ffdd
        dddddddddd
        """)],
        [PixelSprite("""
        .....ff...
        .......Ff.
        ........Fd
        F.F....Ffd
        fF..FFFfd.
        .fF#FfffFd
        .FFFfffffd
        ..ffddddd.
        .d.d..d.d.
        """), PixelSprite("""
        ....ff....
        ......Ff..
        ........Fd
        ..F....Ffd
        FFf.FFFfd.
        ..F#FfffFd
        .FFFfffffd
        ..ffddddd.
        ..d.dd.d..
        """)],
        [PixelSprite("""
        ....w.....
        ..RRrr....
        .RRrrrq...
        .wwwwgg...
        .w#w#wg...
        yyywwwg...
        .wwwwwgg..
        wwwwwwwgg.
        .wwwwwgg..
        ..d...d...
        """), PixelSprite("""
        ..........
        ...w......
        ..RRrr....
        .RRrrrq...
        .wwwwgg...
        .w#w#wg...
        yyywwwg...
        .wwwwwggg.
        wwwwwwwggg
        ...d.d....
        """)],
        [PixelSprite("""
        ....Y.....
        ...Yy.....
        ...gg.....
        ..wwwwg...
        .wwwwwwg..
        .w#w#wwg..
        .w#w#wwgg.
        .wwwwwwwg.
        ..wwwwwwgg
        ...w.ww.g.
        """), PixelSprite("""
        ...Y......
        ...yY.....
        ...gg.....
        ..wwwwg...
        .wwwwwwg..
        .w#w#wwg..
        .w#w#wwg..
        .wwwwwwwg.
        ..wwwwwwg.
        ..w.ww.gg.
        """)],
    ]

    // MARK: 道具

    static let crate = PixelSprite("""
    YYYYYYYYYo
    YeeeeeeeEo
    Yeoyyyyoeo
    Yeyoyyoyeo
    YeyyooyyeB
    YeyyooyyeB
    YeyoyyoyeB
    YeoyyyyoeB
    YeeeeeeeeB
    ooBBBBBBBB
    """)
    static let coin: [PixelSprite] = [
        PixelSprite("""
        .YYy.
        YwyyY
        Yyoyy
        Yyoyo
        Yyoyo
        YyyYo
        .yoo.
        """), PixelSprite("""
        ..Yy.
        .Ywyo
        .Yyoo
        .Yyoo
        .Yyoo
        .Yyyo
        ..yo.
        """), PixelSprite("""
        ..Y..
        ..w..
        ..Y..
        ..Y..
        ..y..
        ..y..
        ..o..
        """), PixelSprite("""
        .yY..
        oywY.
        ooyY.
        ooyY.
        ooyY.
        oyyY.
        .oy..
        """),
    ]
    static let spark = PixelSprite("""
    ..Y..
    ..w..
    YwwwY
    ..w..
    ..Y..
    """)
    static let logs = PixelSprite("""
    ..............
    .be........eb.
    ..bbeb..bebb..
    .Ebbbbebbbbb..
    EeebbbBBbbbeE.
    eEebBBBBBbbeee
    """)
    static let flames: [PixelSprite] = [PixelSprite("""
    .....y....
    ..y.yy....
    ...yYy.y..
    ..yYYyyy..
    .yyYwYYyo.
    .yYwwwYyo.
    .oYwwwYy..
    ..oYYYyo..
    """), PixelSprite("""
    ..........
    ....y.y...
    ..yyy.....
    ..yYYyy...
    .oyYYYyy..
    .yYwwYYyo.
    .oYwwwYyo.
    ..oYYYyo..
    """)]

    /// 地面上的小東西：每關三種。
    static let decor: [[PixelSprite]] = [
        [PixelSprite("""
        .R.R.
        RRYRR
        .RRR.
        ..n..
        ..nm.
        """), PixelSprite("""
        G...m..
        .m.Gm.G
        .mnmnm.
        """), PixelSprite("""
        .w...
        wYw..
        .w.G.
        .nm..
        """)],
        [PixelSprite("""
        ..n...
        ..mR..
        m.mn..
        mnmn.m
        .nmnm.
        ..mn..
        ..mn..
        """), PixelSprite("""
        .wwwg.
        ww#w#g
        wwwwwg
        .wgwg.
        """), PixelSprite("""
        ..Ee...
        .Eeeb..
        Eeebbb.
        """)],
        [PixelSprite("""
        ...G...
        .GGGm..
        GGGGmmn
        """), PixelSprite("""
        ..F....
        ..Ff.F.
        F.Ff.Ff
        FfFfdFd
        """), PixelSprite("""
        yyyyyyy
        yoooooy
        yyyyyyo
        ...e...
        ..Ge...
        """)],
        [PixelSprite("""
        ..Y..
        ..w..
        ..g..
        .wwg.
        ..e..
        .eeb.
        """), PixelSprite("""
        .RRrr.
        RwrrwR
        .rrrq.
        ..ww..
        ..wg..
        """), PixelSprite("""
        .wwwg.
        ww#w#g
        wwwwwg
        .wgwg.
        """)],
    ]

    /// 地磚，10×10，左右上下都接得起來；兩個方塊寬。
    static let soil: [PixelSprite] = [PixelSprite("""
    eeeeeeebee
    eebeeeeeee
    eEEbeeeeeb
    ebbbeeeeee
    eeeeeeEEee
    eeeeeebbbe
    beeeeeeeee
    eeeebeeeee
    eeeeeeeeeb
    eeEebeeeee
    """), PixelSprite("""
    EEEEbEEEEb
    eeeebeeeeb
    eeeebeeeeb
    bbbbbbbbbb
    EEbEEEEbEE
    eebeeeebee
    bbbbbbbbbb
    EEEEEEbEEE
    eeeeeebeee
    bbbbbbbbbb
    """), PixelSprite("""
    eeeebbeeee
    EeeebeeeeE
    eeebbeeeee
    ebbbeeeebb
    beeeeeebbe
    eeEeeebbee
    eEeeebeeee
    eeeebbbeee
    bbeebeebbe
    ebbbbeeebb
    """), PixelSprite("""
    EEEEBEEEEB
    EeeeBEeeeB
    eeebBeeebB
    BBBBBBBBBB
    EEBEEEEBEE
    eeBEeeeBEe
    ebBeeebBee
    BBBBBBBBBB
    eeeebeeeeb
    BBBBBBBBBB
    """)]

    // MARK: 字

    static let digits: [PixelSprite] = [
        "www\nw.w\nw.w\nw.w\nwww", ".w.\nww.\n.w.\n.w.\nwww", "www\n..w\nwww\nw..\nwww", "www\n..w\n.ww\n..w\nwww", "w.w\nw.w\nwww\n..w\n..w",
        "www\nw..\nwww\n..w\nwww", "www\nw..\nwww\nw.w\nwww", "www\n..w\n..w\n.w.\n.w.", "www\nw.w\nwww\nw.w\nwww", "www\nw.w\nwww\n..w\nwww",
    ].map { PixelSprite($0) }
    static let bang = PixelSprite("""
    RR
    RR
    RR
    ..
    RR
    """)
    static let snore = PixelSprite("""
    wwww
    ..w.
    .w..
    wwww
    """)

    /// 魔王的名字：石大王、沙大王、冰大王、火大王。
    static let kings: [PixelSprite] = [PixelSprite("""
    wwwwwwww
    ...w....
    ..w.....
    .wwwwww.
    ww....w.
    .w....w.
    .w....w.
    .wwwwww.
    """), PixelSprite("""
    w...w...
    .w.wwww.
    ..w.w..w
    w...w.w.
    .w..ww..
    ...ww...
    .ww.....
    ww......
    """), PixelSprite("""
    ....w...
    w...w..w
    .w..ww.w
    ..w.www.
    .ww.ww..
    .w.www..
    ww.w.ww.
    w.ww..ww
    """), PixelSprite("""
    ...ww...
    ...ww...
    .w.ww.w.
    .w.www..
    ww.ww...
    ..w..w..
    .ww..ww.
    ww....ww
    """)]
    static let great = PixelSprite("""
    ...ww...
    ...ww...
    wwwwwwww
    ...ww...
    ...ww...
    ..w..w..
    .ww..ww.
    ww....ww
    """)
    static let king = PixelSprite("""
    .wwwwwww
    ....w...
    ....w...
    ..wwwww.
    ....w...
    ....w...
    ....w...
    wwwwwwww
    """)

    /// 過關！：一格一格手排，筆畫粗 2 格，縫隙至少 1 格，墨線填進去仍然讀得出來。
    static let clearBanner: [PixelSprite] = [PixelSprite("""
    .........................
    .ww.....wwwwwwwwwwwww....
    .www....ww.........ww....
    ..www...ww..wwwwwwwww....
    ...ww...ww..ww.....ww....
    ........ww..ww.....ww....
    .....wwwwwwwwwwwwwwwwwww.
    .....wwwwwwwwwwwwwwwwwww.
    wwwww.ww...............ww
    wwwww.ww..wwwwwwwwwww..ww
    ...ww.ww..wwwwwwwwwww..ww
    ..ww..ww..ww.......ww..ww
    ..ww..ww..ww.......ww..ww
    .wwww.ww..wwwwwwwwwww..ww
    .wwww.ww..wwwwwwwwwww..ww
    ...ww.ww...............ww
    ...ww.ww............wwwww
    ..www.ww.............www.
    .wwwww...................
    ww..wwwww................
    ww....wwwwwwwwwwwwwwwwwww
    w........wwwwwwwwwwwwwww.
    """), PixelSprite("""
    wwwwwwwwwww...wwwwwwwwwww
    ww.......ww...ww.......ww
    wwwwwwwwwww...wwwwwwwwwww
    ww.......ww...ww.......ww
    wwwwwwwwwww...wwwwwwwwwww
    ww.....................ww
    ww.....ww.......ww.....ww
    ww....ww..w....ww..w...ww
    ww...ww..ww...ww..ww...ww
    ww....wwww.....wwww....ww
    ww.....ww..w....ww..w..ww
    ww....wwwwwww..wwwwwww.ww
    ww...ww....w..ww....w..ww
    ww.....................ww
    ww...ww..ww....ww..ww..ww
    ww...ww..ww....ww..ww..ww
    ww...wwwwww....wwwwww..ww
    ww.......ww....ww......ww
    ww......ww.....ww......ww
    ww.....ww......ww......ww
    ww....ww.......ww...wwwww
    ww..................wwww.
    """), PixelSprite("""
    wwwww
    wwwww
    wwwww
    wwwww
    wwwww
    wwwww
    wwwww
    .www.
    .www.
    .www.
    .www.
    .www.
    ..w..
    ..w..
    .....
    .....
    .www.
    wwwww
    wwwww
    wwwww
    .www.
    .....
    """)]
}
