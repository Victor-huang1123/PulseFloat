import simd

/// 直條上方的小光點：火花、閃點、爆點的彗星與落地的光圈。
extension BarsTheme {
    func fillMotes(_ pass: GPUPass, _ grid: Grid, rail: Float, cap: Float) {
        motes.removeAll(keepingCapacity: true)
        guard !pass.isThumbnail, grid.count > 0 else { return }
        let size = pass.size, unit = min(2, max(0.7, size.y / 155))
        // 柱子收攏時火花也跟著擠在一起。
        let stage = grid.width * drop.position(1), left = grid.left + (grid.width - stage) / 2, step = stage / Float(grid.count)
        let toPoints = SIMD2(stage / stageWidth, size.y / 100)
        var index = 0
        while index < sparks.sparks.count {
            let spark = sparks.sparks[index], t = spark.life / spark.maxLife
            let head = SIMD2(left, 0) + spark.position * toPoints, velocity = spark.velocity * toPoints
            // 落到柱頂附近就熄掉，不會糊在柱子上。
            let under = min(grid.count - 1, max(0, Int((head.x - left) / step)))
            let clear = BarsWave.smooth(0, 5 * unit, rail - bands[under].shape.y - 2 - head.y)
            let bright = clear * BarsWave.smooth(0, 0.45, t), radius = spark.radius * unit * (0.5 + 0.5 * t)
            let trail = min(0.13, spark.maxLife - spark.life)
            add(Mote(a: SIMD4(lowHalf: head, highHalf: velocity), b: SIMD4(radius, bright, 0, 1.5 + 2.5 * t), c: SIMD4(trail, Self.gravity * toPoints.y, 0.4 + 0.6 * t, 0),
                     hot: SIMD4(repeating: 1), edge: bands[under].wall, glow: bands[under].glow), rail: rail)
            index += 1
        }
        index = 0
        while index < twinkles.count {
            let twinkle = twinkles[index], band = twinkle.band / grid.group
            if band < grid.count {
                let bright = sin(twinkle.age / twinkle.life * .pi), radius = twinkle.size * unit * (0.7 + 0.5 * bright)
                let sway = touch.isActive ? bands[band].touch.x * BarsTouch.belly(bands[band].shape.y, maxHeight: size.y * heightFraction) : 0
                let center = SIMD2(bands[band].place.x + sway, rail - bands[band].state.x - bands[band].shape.y - 1.5 - 0.5 * cap)
                add(Mote(a: SIMD4(lowHalf: center, highHalf: .zero), b: SIMD4(radius, bright, 1, 2.2), c: .zero,
                         hot: SIMD4(repeating: 1), edge: bands[band].glow, glow: bands[band].glow), rail: rail)
            }
            index += 1
        }
        if drop.isBursting { fillComets(size, grid, rail: rail, cap: cap, unit: unit) }
    }

    /// 鏡像模式下半部也畫一份。
    private func add(_ mote: Mote, rail: Float) {
        motes.append(mote)
        guard settings.mirror else { return }
        var below = mote
        below.a.y = 2 * rail - mote.a.y
        below.a.w = -mote.a.w
        below.c.y = -mote.c.y
        motes.append(below)
    }

    private func fillComets(_ size: SIMD2<Float>, _ grid: Grid, rail: Float, cap: Float, unit: Float) {
        let center = grid.left + 0.5 * grid.width, ceiling = ceiling(rail: rail, cap: cap), lid = 1.5 + 0.5 * cap
        var index = 0
        while index < grid.count {
            let band = bands[index], side = grid.side(index), roof = rail - band.state.x - band.shape.y - lid
            var comet = BarsComet(index, side: side, drop: drop)
            if comet.isAirborne(drop.age) {
                // 起飛的柱子在自己的柱子與中央之間。
                let offset = comet.origin, source = min(grid.count - 1, max(0, Int((offset + 1) * 0.5 * Float(grid.count))))
                let course = BarsComet.Course(from: SIMD2(center + 0.5 * grid.width * offset, rail - ceiling * drop.crown(source, abs(offset)) - lid),
                                              roof: rail - bands[source].shape.x - lid, to: SIMD2(grid.left + (Float(index) + 0.5) * grid.pitch, roof), height: size.y)
                comet.fly(drop.age, course, drop: drop)
                let mote = Mote(a: SIMD4(lowHalf: comet.position, highHalf: comet.velocity), b: SIMD4(1.6 * unit * comet.size, comet.light * (1 - comet.descent * (1 - band.state.w)), 0.25, 2.8),
                                c: SIMD4(comet.trail, comet.pull.y, 1, comet.pull.x), hot: SIMD4(repeating: 1), edge: band.wall, glow: band.glow)
                add(mote, rail: rail)
                let glitter = comet.glitter(drop.age)
                if glitter.light > 0.02 {
                    add(Mote(a: SIMD4(lowHalf: glitter.position, highHalf: .zero), b: SIMD4((5 + 3 * comet.size) * unit, glitter.light * drop.strength, 1, 1.8), c: .zero,
                             hot: SIMD4(repeating: 1), edge: band.glow, glow: band.glow), rail: rail)
                }
                if settings.reflection, !settings.mirror {
                    // 地板上壓扁的映像。
                    var image = mote
                    image.a.y = rail + 0.3 * (rail - mote.a.y)
                    image.a.w = -0.3 * mote.a.w
                    image.c.y = -0.3 * mote.c.y
                    image.b.x *= 0.65
                    image.b.y = 0.36 * mote.b.y
                    image.b.w = 0.8
                    image.c.z = 0.35
                    motes.append(image)
                }
            } else if let since = comet.landed(drop.age), band.shape.z > 0 {
                // 落地：一圈平躺在柱頂上散開的光。
                let t = since / 0.4, fade = (1 - t) * (1 - t)
                add(Mote(a: SIMD4(band.place.x, roof, 0, 0), b: SIMD4(3 * unit + 2 * grid.pitch * t.squareRoot(), 0.5 * fade * drop.strength, 2, 1.8), c: .zero,
                         hot: SIMD4(repeating: 1), edge: band.glow, glow: band.glow), rail: rail)
            }
            index += 1
        }
    }
}
