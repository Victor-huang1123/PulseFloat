import Foundation
import simd

/// 音樂打在玻璃上：大鼓讓大水滴鬆脫，小鼓濺出雨滴，爆點的水幕洗掉整面。
extension RainDrops {
    // MARK: 打擊

    /// 大鼓：撐不住的大水滴鬆脫。輕的一下最多一顆，而且同時滑動的數量有上限，密集的鼓不會把玻璃洗光。
    mutating func kick(_ strength: Float) {
        var wanted = strength > 0.75 ? 2 : (strength > 0.4 ? 1 : 0)
        var running = 0, i = 0
        while i < drops.count { if drops[i].r > 0, drops[i].moving { running += 1 }; i += 1 }
        while wanted > 0, running < 6 {
            var best = -1, weight: Float = 0
            i = 0
            while i < drops.count {
                let d = drops[i]
                if d.r > Self.runnable, !d.moving, d.y < 0.72 {
                    let w = d.r * (0.6 + 0.8 * RainRandomHash.value(d.seed + strength + Float(wanted)))
                    if w > weight { weight = w; best = i }
                }
                i += 1
            }
            guard best >= 0 else { return }
            release(best, speed: 0.5 + 0.6 * strength)
            wanted -= 1
            running += 1
        }
    }

    mutating func release(_ i: Int, speed: Float) {
        drops[i].slip = random.next(0.35...0.9)
        drops[i].hold = 0
        drops[i].v = max(drops[i].v, speed)
        drops[i].life = -1
        drops[i].lastX = drops[i].x
        drops[i].lastY = drops[i].y
    }

    /// 小鼓：幾顆雨滴打上玻璃，濺出一圈小水珠；很輕的（hi-hat）只有一把細雨。
    mutating func snap(_ strength: Float, treble: Float, amount: Float) {
        var hits = strength > 0.75 ? 3 : (strength > 0.45 ? 2 : 0)
        while hits > 0 {
            // 落在右半邊的機會多一點：低頻在左、高頻在右。
            let x = (0.08 + 0.86 * pow(random.next(), 0.72)) * aspect, y = random.next(0.10...0.80)
            impact(SIMD2(x, y), r: random.next(0.024...0.037) * (0.75 + 0.35 * strength), strength: strength, amount: amount)
            hits -= 1
        }
        var specks = 3 + Int((5 * strength + 4 * treble) * amount)
        while specks > 0 {
            let p = SIMD2(random.next() * aspect, random.next(0.04...0.94))
            let r = random.next(0.0045...0.0085)
            if isFree(p.x, p.y, r) { add(x: p.x, y: p.y, r: r, life: random.next(1.5...5), splash: 0.4, age: 0) }
            addSpark(p, .zero, r: r * 1.5, span: random.next(0.10...0.20), light: (0.5 + 0.8 * strength) * amount)
            specks -= 1
        }
    }

    private mutating func impact(_ p: SIMD2<Float>, r: Float, strength: Float, amount: Float) {
        var volume = r * r * r, i = 0
        while i < drops.count {
            let d = drops[i]
            if d.r > 0, simd_distance(SIMD2(d.x, d.y), p) < d.r + r {
                volume += d.r * d.r * d.r
                drops[i].r = 0
            }
            i += 1
        }
        add(x: p.x, y: p.y, r: min(Self.largest * 0.8, cbrt(volume)), splash: 0.6 + 0.4 * strength, age: 0)
        addSpark(p, .zero, r: r * 1.5, span: 0.14, light: (0.05 + 0.12 * strength) * amount)
        let count = 8
        let start = random.next() * 6.28
        i = 0
        while i < count {
            let angle = start + (Float(i) + random.next(-0.85...0.85)) * 6.28318 / Float(count)
            let direction = SIMD2(cos(angle), sin(angle))
            let speed = random.next(0.18...0.95) * (0.6 + 0.5 * strength)
            addSpark(p + direction * r * random.next(0.9...1.6), direction * speed, r: random.next(0.003...0.0065),
                     span: random.next(0.12...0.24), light: random.next(0.4...1) * (0.30 + 0.38 * strength) * amount)
            i += 1
        }
    }

    // MARK: 爆點

    /// 水幕掃到 edge：上面的水滴與痕跡全部帶走。
    mutating func wash(above edge: Float) {
        var i = 0
        while i < drops.count { if drops[i].r > 0, drops[i].y < edge { drops[i].r = 0 }; i += 1 }
        i = 0
        while i < tracks.count { if tracks[i].a.y < edge { tracks[i].age = .infinity }; i += 1 }
        refill = 150
        rain = 0
    }

    /// 洗過之後雨滴重新落定；progress 0...1 是補回的比例。
    mutating func resettle(_ progress: Float) {
        let left = Int((1 - progress) * 150)
        while refill > left {
            refill -= 1
            let isBig = refill % 3 == 0
            let r = isBig ? random.next(0.022...0.052) : random.next(0.005...0.013)
            let x = random.next() * aspect, y = random.next(0.02...0.98)
            if isFree(x, y, r * 1.1) { add(x: x, y: y, r: r, life: isBig ? -1 : random.next(8...20), splash: 0.5, age: 0) }
        }
    }
}
