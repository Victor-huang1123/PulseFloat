import Foundation
import simd

/// 鏡頭：全景 ↔ 坐上第一節車爬坡（張力的連續函數）→ 俯衝到回到全景（爆點秒數的函數）。
enum CoasterRide {
    struct Shot {
        var eye: SIMD3<Float>
        var forward: SIMD3<Float>
        var up: SIMD3<Float>
        /// 垂直視角一半的正切。
        var lens: Float
        /// 0 全景…1 坐在車上。
        var seated: Float = 0
    }

    /// 爆點後幾秒鏡頭離開車、幾秒停在全景。
    static let leave: Float = 1.70, land: Float = 2.35
    /// 煙火最後的火星熄滅。
    static let finale: Float = 2.95
    /// 鏈條坡一共幾齒。
    static let teeth: Float = 10
    /// 張力走到哪裡鏡頭才開始上車、哪裡坐定：平常的歌裡偶爾有 0.2 以下的弱張力，那時只熄燈、不離開全景。
    private static let boarding: ClosedRange<Float> = 0.22...0.64

    static let wide = Shot(eye: SIMD3(0, 1.45, 34), forward: simd_normalize(SIMD3(0, 0.0545, -1)), up: SIMD3(0, 1, 0), lens: 0.156)

    static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    private static func smoother(_ x: Float) -> Float {
        let t = min(1, max(0, x))
        return t * t * t * (t * (t * 6 - 15) + 10)
    }

    /// 音樂進行中的全景：鏡頭極慢地左右漂，前後景才有視差。上車與下車也由這裡出發、回到這裡，交接時才不會跳。
    static func strolling(_ sway: Float) -> Shot {
        var shot = wide
        shot.eye.x += sway
        shot.forward = simd_normalize(shot.forward + SIMD3(-sway / 34, 0, 0))
        return shot
    }

    // MARK: 爬坡

    /// 張力 → 第一節車在鏈條坡上的弧長；一齒一齒往上。
    static func climb(_ tension: Float, _ track: CoasterTrack) -> Float {
        let q = min(1, max(0, (tension - 0.28) / 0.72)) * teeth, tooth = q.rounded(.down)
        let from = track.marks.foot, to = track.marks.crest - 0.35
        return from + (to - from) * min(1, (tooth + smooth(0, 0.62, q - tooth)) / teeth)
    }

    /// 每過一齒的一頓（單位長度）。
    static func ratchet(_ tension: Float) -> Float {
        let q = min(1, max(0, (tension - 0.28) / 0.72)) * teeth, u = q - q.rounded(.down)
        return tension >= 1 ? 0 : 0.030 * sin(u * 2 * .pi) * exp(-u * 5)
    }

    static func climbing(_ tension: Float, _ track: CoasterTrack, from start: Shot = wide) -> Shot {
        let u = smoother((tension - boarding.lowerBound) / (boarding.upperBound - boarding.lowerBound))
        guard u > 0 else { return start }
        let s = climb(tension, track)
        var car = seat(s, track, lens: 0.56 + 0.10 * tension)
        // 抬頭看坡頂，但留一點地平線在畫面下緣。
        let level = simd_normalize(SIMD3(car.forward.x, car.forward.y * (0.62 + 0.20 * tension), car.forward.z))
        car.forward = level
        car.up = SIMD3(0, 1, 0)
        car.eye.y += ratchet(tension)
        // 從旋轉木馬上空繞進車裡，不穿過任何東西。
        return blend(start, car, u, over: SIMD3(13.5, 9.5, 9))
    }

    // MARK: 俯衝

    /// 爆點秒數 → 弧長：地標之間用單調的三次曲線接起來，速度連續。
    static func distance(_ age: Float, _ track: CoasterTrack) -> Float {
        let m = track.marks
        let t: [Float] = [0, 0.46, 0.93, 1.38, 1.60, 1.94, 2.40]
        let s: [Float] = [m.crest + 0.75, m.valley - 0.2, m.loopEnd, m.hub, m.water, m.turnEnd, m.turnEnd + 4.0]
        // 爆點之前假裝已經在衝：命中的那一幀燈光就拉成光條。
        guard age > 0 else { return s[0] + age * 13 }
        guard age < t[6] else { return s[6] + (age - t[6]) * exitSpeed }
        func slope(_ k: Int) -> Float { (s[k + 1] - s[k]) / (t[k + 1] - t[k]) }
        func tangent(_ k: Int) -> Float {
            if k == 0 { return slope(0) * 0.45 }
            if k == 6 { return exitSpeed }
            let a = slope(k - 1), b = slope(k)
            return 2 * a * b / (a + b)
        }
        var k = 0
        while age > t[k + 1] { k += 1 }
        let h = t[k + 1] - t[k], u = (age - t[k]) / h, u2 = u * u, u3 = u2 * u
        return (2 * u3 - 3 * u2 + 1) * s[k] + (u3 - 2 * u2 + u) * h * tangent(k) + (3 * u2 - 2 * u3) * s[k + 1] + (u3 - u2) * h * tangent(k + 1)
    }

    /// 大場面結束時列車的速度，之後交給平常的物理。
    static let exitSpeed: Float = 7

    static func riding(_ age: Float, _ track: CoasterTrack, amount: Float, to end: Shot = wide) -> Shot {
        let s = distance(age, track), speed = (distance(age + 0.01, track) - distance(max(0, age - 0.01), track)) / (age > 0.01 ? 0.02 : 0.01 + age)
        let rush = min(1, speed / 42)
        var car = seat(s, track, lens: 0.66 + 0.24 * rush * min(1.25, 0.6 + 0.4 * amount))
        // 俯衝時眼睛看著谷底與整座樂園，不是正下方的鐵軌；穿過摩天輪之前盯著輪心。
        func gaze(_ target: SIMD3<Float>, _ weight: Float) {
            car.forward = simd_normalize(simd_mix(car.forward, simd_normalize(target - car.eye), SIMD3(repeating: weight)))
        }
        gaze(SIMD3(-7.0, 3.2 - 1.6 * smooth(0, 0.22, age), -3.0), 0.86 * (1 - smooth(0.16, 0.46, age)))
        lookOverhead(&car, 0.96 * smooth(0.47, 0.61, age) * (1 - smooth(0.70, 0.81, age)))
        gaze(CoasterTrack.wheelCenter, 0.85 * smooth(0.98, 1.16, age) * (1 - smooth(1.27, 1.35, age)))
        // 甩尾時先看向燈火通明的碼頭，而不是黑暗的海面。
        gaze(SIMD3(2.6, 1.3, 1.0), 0.55 * smooth(1.42, 1.56, age) * (1 - smooth(1.72, 1.9, age)))
        // 鏡頭只跟著傾斜一半，地平線才不會消失。
        car.up = simd_normalize(simd_mix(car.up, SIMD3(0, 1, 0), SIMD3(repeating: 0.55 * smooth(1.46, 1.62, age))))
        let u = smoother((age - leave) / (land - leave))
        return blend(car, end, u, over: SIMD3(0.8, 3.4, 15))
    }

    /// 倒掛在迴圈頂端時仰頭看樂園：整座碼頭與倒影懸在頭上，星空在腳下。視線在迴圈的平面裡轉到水平再過去一點的角度。
    private static func lookOverhead(_ shot: inout Shot, _ weight: Float) {
        guard weight > 0 else { return }
        var climbed = atan2(shot.forward.y, -shot.forward.x)
        if climbed < -0.5 { climbed += 2 * .pi }
        let nod = simd_quatf(angle: (.pi + 0.27 - climbed) * weight, axis: simd_normalize(simd_cross(shot.forward, shot.up)))
        shot.forward = nod.act(shot.forward)
        shot.up = nod.act(shot.up)
    }

    /// 另一列車趁大場面跑完整段前排棧橋，鏡頭回到全景時剛好滑進車站（回傳還差多遠）。
    static func arriving(_ age: Float) -> Float { 33 * pow(max(0, 1 - age / 2.3), 1.5) }

    // MARK: 共用

    private static func seat(_ s: Float, _ track: CoasterTrack, lens: Float) -> Shot {
        let here = track.at(s), ahead = track.at(s + 2.1), near = track.at(s + 0.7)
        let eye = here.position + here.up * 0.56 - here.forward * 0.10
        let gaze = simd_normalize(ahead.position + ahead.up * 0.42 - eye)
        let up = simd_normalize(here.up + near.up)
        return Shot(eye: eye, forward: simd_normalize(gaze + here.forward * 0.5), up: up, lens: lens, seated: 1)
    }

    /// 沿著二次曲線移動鏡頭，視角取對數內插，物體的大小才會均勻變化。
    private static func blend(_ a: Shot, _ b: Shot, _ u: Float, over: SIMD3<Float>) -> Shot {
        if u <= 0 { return a }
        if u >= 1 { return b }
        let v = 1 - u
        let eye = a.eye * (v * v) + over * (2 * u * v) + b.eye * (u * u)
        let turn = simd_slerp(rotation(a), rotation(b), u)
        return Shot(eye: eye, forward: turn.act(SIMD3(0, 0, -1)), up: turn.act(SIMD3(0, 1, 0)),
                    lens: exp(log(a.lens) * v + log(b.lens) * u), seated: a.seated * v + b.seated * u)
    }

    private static func rotation(_ shot: Shot) -> simd_quatf {
        let back = -simd_normalize(shot.forward), right = simd_normalize(simd_cross(shot.up, back))
        return simd_quatf(simd_float3x3(right, simd_cross(back, right), back))
    }
}
