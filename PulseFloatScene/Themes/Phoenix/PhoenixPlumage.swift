import Foundation
import PulseFloatCore
import simd

/// 由狀態算出每一根羽毛：鳥本身的約 390 根，爆點時再加上一對巨翼。
struct PhoenixPlumage {
    /// 由後往前：巨翼在前 `giantCount` 格，之後是鳥。
    private(set) var feathers: [PhoenixFeather]
    private(set) var giantCount = 0
    /// 火幕的底線，由左翼尖到右翼尖：xy 位置、z 頻段、w 火焰方向。
    private(set) var ridge = [SIMD4<Float>](repeating: .zero, count: ridgeCount)
    /// 頭：xy 位置、z 傾斜、w 不透明度。
    private(set) var head = SIMD4<Float>(0, 0, 0, 0)
    /// 頭與胸的發熱。
    private(set) var headHeat: Float = 0

    static let ridgeCount = 65
    private var trunk = PhoenixBody()

    var liveCount: Int { giantCount + PhoenixLayout.specs.count }

    init() { feathers = [PhoenixFeather](repeating: PhoenixFeather(), count: PhoenixLayout.giants.count + PhoenixLayout.specs.count) }

    mutating func build(_ motion: PhoenixMotion, _ beat: BeatField) {
        let drop = beat.drop, isDropping = drop.strength > 0, age = isDropping ? drop.age : 10
        let live = motion.live, gather = max(motion.gather, 0)
        let open = motion.open * motion.open * (3 - 2 * motion.open)
        giantCount = 0
        if isDropping, age < 1.2 { giants(age: age, strength: drop.strength, motion, beat) }

        // 骨架：棲息 → 滑翔 → 收攏；慢慢的呼吸，響的時候翅膀抬高一點。
        var pose = PhoenixPose.mix(.perch, .glide, open)
        pose = PhoenixPose.mix(pose, .shroud, PhoenixMotion.smooth(0, 0.75, gather))
        // 與巨翼分開之後翅膀高高揚起，再慢慢落回滑翔。
        let lifted = isDropping ? 0.26 * PhoenixMotion.smooth(1.02, 1.62, age) * (1 - PhoenixMotion.smooth(1.0, 2.36, age)) : 0
        if isDropping { pose = PhoenixRebirth.birdPose(age, pose) }
        let calm = 1 - gather
        let breath = live * calm * (0.040 * beat.wave(1.15) + 0.022 * beat.wave(0.47, 1.3)) + live * calm * 0.10 * (motion.loudness - 0.35) + lifted
        let strength = calm
        func joints(_ side: Float) -> PhoenixPose.Joints {
            let sway = live * calm * 0.022 * beat.wave(0.62, Double(side)) * side
            return pose.joints(SIMD3(breath + sway - 0.30 * strength * motion.swing(0),
                                     breath * 0.4 - 0.25 * strength * motion.swing(0.022),
                                     -0.36 * strength * motion.swing(0.050)))
        }
        let wings = (joints(-1), joints(1))

        // 身體：往下一拍時身體被抬起來，頭晚一點點跟上、往反方向點。
        let lift = 0.036 * strength * motion.swing(0.01) + live * calm * 0.006 * beat.wave(1.15, 0.6)
        let nod = -0.026 * strength * motion.swing(0.07) - 0.012 * strength * motion.swing(0.03)
        trunk.set(open: open, bow: PhoenixMotion.smooth(0.05, 0.7, gather), lift: lift, nod: nod, sway: live * calm * 0.010 * beat.wave(0.53, 2))
        let chest = 0.10 + live * 0.16 * motion.loudness + 0.75 * motion.pulse(0) * strength
        let reborn = isDropping ? PhoenixMotion.smooth(0.30, 0.50, age) : 1
        let glory: Float = isDropping ? 1.5 * reborn * (1 - PhoenixMotion.smooth(0.95, 2.1, age)) : 0
        let crown = trunk.sample(1), hidden = PhoenixMotion.smooth(0.45, 0.8, gather)
        head = SIMD4(crown.point.x, crown.point.y, (0.10 * (1 - open) + 0.75 * gather) + nod * 2.5, (1 - hidden) * (isDropping ? reborn : 1))
        headHeat = min(1.6, 0.55 * motion.pulse(0.03) * strength + 0.55 * glory + 0.35 * beat.snap)

        let count = PhoenixLayout.specs.count
        var index = 0
        while index < count {
            let spec = PhoenixLayout.specs[index], seed = PhoenixLayout.hash(index, 7)
            var feather = spec.side != 0 && (spec.kind == .flight || spec.kind == .covert)
                ? Self.wing(spec, spec.side < 0 ? wings.0 : wings.1, scale: 1, reach: pose.reach, motion: motion, strength: strength)
                : torso(spec, motion: motion, beat: beat, chest: chest, glory: glory)
            feather.look.y = seed
            if gather > 0 { Self.fold(&feather, index: index, count: count, kind: spec.kind, seed: seed, gather: gather) }
            if isDropping { rebirth(&feather, spec: spec, index: index, count: count, seed: seed, age: age, shell: motion.shell, reborn: reborn, glory: glory) }
            feathers[giantCount + index] = feather
            index += 1
        }
        shapeRidge(wings.0, wings.1, motion, open: open, gather: gather, age: age, lift: lift)
    }

    // MARK: - 翅膀

    private static func wing(_ spec: PhoenixLayout.Spec, _ joints: PhoenixPose.Joints, scale: Float, reach: Float,
                             motion: PhoenixMotion, strength: Float) -> PhoenixFeather {
        let at = joints.sample(spec.along), side = spec.side, along = spec.along
        let level = BeatField.sample(motion.bands, at: spec.band)
        let isFlight = spec.kind == .flight
        // 每一拍像鞭子一樣由翼根跑到翼尖：外側的羽毛更晚動，移動時羽尖往後彎。
        let delay = 0.045 + 0.085 * along + (isFlight ? 0.02 : 0)
        let late = motion.swing(delay) * strength, early = motion.swing(max(0, delay - 0.045)) * strength
        let turn = -(0.16 + 0.34 * along) * late * (isFlight ? 1 : 0.7)
        let whip = (early - late) * (0.35 + 0.75 * along) * (isFlight ? 1 : 0.4)
        var angle = at.fan + turn + spec.turn, bend = spec.bend + whip
        let flutter = motion.live * strength * 0.035 * Float(sin(motion.flow * (2119 * 2 * .pi / PhoenixMotion.flowPeriod) + Double(along) * 9 + Double(spec.offset) * 60))
        angle += flutter * (0.3 + along)
        bend += flutter * 1.6
        var point = at.point + SIMD2(-sin(at.bone), cos(at.bone)) * spec.offset
        // 右翼略遠：四分之三側面。
        point *= scale
        let depth: Float = side > 0 ? 0.965 : 1
        let heat = motion.pulse(0.02 + 0.13 * along) * strength
        let length = spec.length * (isFlight ? reach * (1 + 0.24 * level * motion.live) : (scale > 1 ? reach * 0.62 : 1))
        if side < 0 {
            angle = .pi - angle
            bend = -bend
            point.x = -point.x
        }
        point.x *= depth
        var feather = PhoenixFeather()
        feather.spine = SIMD4(point.x, point.y, angle, length * depth)
        feather.form = SIMD4(spec.width * (scale > 1 ? scale * 1.45 : 1), bend, side < 0 ? -spec.curl : spec.curl, side)
        feather.fire = isFlight
            ? SIMD4(0.14 + 0.95 * level + 0.70 * heat, 0.10 + 0.85 * level + 0.3 * heat, motion.live * strength * (0.10 + 0.75 * level + 0.25 * heat), 0)
            : SIMD4(0.10 + 0.42 * level + 0.62 * heat, 0.25 + 0.4 * level, 0, 0)
        feather.look = SIMD4(spec.kind.rawValue, 0, spec.shade, 1)
        return feather
    }

    // MARK: - 身體與長尾

    private func torso(_ spec: PhoenixLayout.Spec, motion: PhoenixMotion, beat: BeatField, chest: Float, glory: Float) -> PhoenixFeather {
        var feather = PhoenixFeather()
        feather.look = SIMD4(spec.kind.rawValue, 0, spec.shade, 1)
        let snap = beat.snap * (1 - motion.gather)
        switch spec.kind {
        case .streamer:
            let root = trunk.sample(0.03), side = spec.side, calm = motion.live * (1 - motion.gather)
            let drag = motion.swing(0.10 + 0.05 * spec.along) * (1 - motion.gather)
            let sway = calm * 0.07 * beat.wave(0.71, Double(spec.along) * 2 + Double(side)) + 0.16 * drag
            let angle = spec.turn - sway, bend = spec.bend + sway * 0.8
            feather.spine = SIMD4(root.point.x + side * 0.012 * (1 + spec.along), root.point.y, side < 0 ? .pi - angle : angle, spec.length)
            feather.form = SIMD4(spec.width, side < 0 ? -bend : bend, side < 0 ? -spec.curl : spec.curl, side)
            feather.fire = SIMD4(0.16 + motion.live * 0.35 * motion.loudness + 1.1 * snap + 0.35 * motion.pulse(0.12), 0.3, calm, 0)
        case .crest:
            let base = trunk.sample(1), flare = 0.9 * snap + 0.35 * motion.pulse(0.06)
            let angle = 2.05 - spec.along * (1.15 + 0.42 * flare) + 0.25 * flare + head.z * 0.8 + motion.live * 0.05 * beat.wave(1.4, Double(spec.along) * 3)
            feather.spine = SIMD4(base.point.x + 0.004 + 0.026 * spec.along, base.point.y + 0.028 - 0.016 * spec.along, angle, spec.length * (1 + 0.22 * flare))
            feather.form = SIMD4(spec.width, spec.bend * (1 - 0.4 * flare), spec.curl, 1)
            feather.fire = SIMD4(0.22 + 1.2 * snap + 0.3 * motion.live * motion.loudness + glory, 0.8, 0, 0)
            feather.look.w = min(1, head.w)
        case .egg:
            // 爆點之後卵殼的裂縫在 0.1 秒內撐開、整顆脹大一點；shell 是裂開前的樣子。
            let formed = beat.drop.strength > 0 ? motion.shell : motion.gather, age = beat.drop.strength > 0 ? beat.drop.age + 0.017 : 0
            let swell = 1 + 0.10 * min(1.2, age / 0.12)
            feather.spine = SIMD4(0, 0.225 + spec.length * (swell - 1) / 2, -.pi / 2, spec.length * swell)
            feather.form = SIMD4(spec.width * swell, 0, 0, 1)
            feather.fire = SIMD4(PhoenixMotion.smooth(0.3, 1, formed), age / 0.12, 0, 0)
            feather.look.w = PhoenixMotion.smooth(0.42, 0.80, formed) * (1 - PhoenixMotion.smooth(0.05, 0.13, age))
        default:
            let at = trunk.sample(spec.along)
            let across = SIMD2(sin(at.angle), -cos(at.angle))
            let isFlesh = spec.kind == .flesh, isTail = spec.kind == .tail || spec.kind == .covert
            let point = at.point + across * (spec.offset * at.width)
            feather.spine = SIMD4(point.x, point.y, isTail ? -.pi / 2 + spec.turn : at.angle - .pi + spec.turn, spec.length)
            feather.form = SIMD4(isFlesh ? at.width * 0.92 : spec.width, spec.bend, 0, spec.offset < 0 ? -1 : 1)
            let height = spec.along
            feather.fire = SIMD4(isFlesh ? 0.1 : chest * (0.55 + 0.45 * (1 - abs(spec.offset))) + glory * 0.8 + 0.10 * height, isTail ? 0.3 : 0.7, 0, 0)
        }
        return feather
    }

    // MARK: - 收攏與重生

    /// 張力：火由翼尖開始一根根熄掉，羽毛飛進來疊成一顆卵。
    private static func fold(_ feather: inout PhoenixFeather, index: Int, count: Int, kind: PhoenixLayout.Kind, seed: Float, gather: Float) {
        guard kind != .egg else { return }
        let start = 0.22 + 0.34 * seed, t = PhoenixMotion.smooth(start, start + 0.36, gather)
        let ash = PhoenixMotion.smooth(0.05 + 0.4 * seed, 0.45 + 0.4 * seed, gather)
        feather.fire.w = ash
        feather.fire.x = feather.fire.x * (1 - 0.8 * ash) + 0.25 * ash
        feather.fire.z *= 1 - ash
        if kind == .flesh || kind == .crest { feather.look.w *= 1 - PhoenixMotion.smooth(0.4, 0.8, gather); return }
        toEgg(&feather, PhoenixRebirth.egg(index, of: count), t)
        // 貼上卵面之後融進卵殼。
        feather.look.w *= 1 - PhoenixMotion.smooth(0.82, 1, t)
    }

    private static func toEgg(_ feather: inout PhoenixFeather, _ egg: (point: SIMD2<Float>, angle: Float, length: Float, width: Float), _ t: Float) {
        guard t > 0 else { return }
        // 走最近的一邊轉過去；路上略往外繞一點弧線。
        var turn = (egg.angle - feather.spine.z).truncatingRemainder(dividingBy: 2 * .pi)
        if turn > .pi { turn -= 2 * .pi } else if turn < -.pi { turn += 2 * .pi }
        let from = SIMD2(feather.spine.x, feather.spine.y)
        let point = from + (egg.point - from) * t + SIMD2(0, 0.05 * sin(t * .pi))
        feather.spine = SIMD4(point.x, point.y, feather.spine.z + turn * t, feather.spine.w + (egg.length - feather.spine.w) * t)
        feather.form.x += (egg.width - feather.form.x) * t
        feather.form.y *= 1 - t
        feather.form.z *= 1 - t
        if t > 0.5, feather.look.x != 0 { feather.look.x = PhoenixLayout.Kind.covert.rawValue }
    }

    private func rebirth(_ feather: inout PhoenixFeather, spec: PhoenixLayout.Spec, index: Int, count: Int, seed: Float, age: Float,
                         shell: Float, reborn: Float, glory: Float) {
        if age < 0.42 {
            // 卵裂開：每一片都往外飛、燒掉。
            guard spec.kind != .egg else { return }
            guard spec.kind != .crest, spec.kind != .flesh else { feather.look.w = min(feather.look.w, reborn); return }
            let egg = PhoenixRebirth.egg(index, of: count)
            Self.toEgg(&feather, egg, PhoenixMotion.smooth(0.2, 0.7, shell))
            let from = SIMD2(feather.spine.x, feather.spine.y), away = from - SIMD2(0, -0.10)
            let direction = away / max(0.03, simd_length(away))
            let reach = (0.5 + 1.3 * seed) * (1 - exp(-(age + 0.017) / 0.16))
            let point = from + direction * reach + SIMD2(0, 0.25 * reach)
            feather.spine = SIMD4(point.x, point.y, atan2(direction.y, direction.x) + (seed - 0.5) * 9 * age, feather.spine.w)
            feather.fire = SIMD4(0.8 + 0.5 * seed, 1, 0.3, max(0, 0.7 - age * 5))
            feather.look.w = (1 - PhoenixMotion.smooth(0.10 + 0.12 * seed, 0.22 + 0.18 * seed, age))
            return
        }
        if spec.isMeteor {
            let order = spec.kind == .flight ? abs(spec.band - 0.5) * 2 : 0.25 + 0.6 * spec.along
            let since = age - PhoenixRebirth.landing(order, seed)
            if since < 0 {
                let t = max(0, 1 + since / 0.78), fall = pow(t, 1.2), side: Float = spec.side < 0 ? -1 : 1
                let offset = SIMD2(side * (0.30 + 0.45 * seed), 0.78 + 0.30 * seed)
                let from = atan2(offset.y, offset.x)
                var turn = (feather.spine.z - from).truncatingRemainder(dividingBy: 2 * .pi)
                if turn > .pi { turn -= 2 * .pi } else if turn < -.pi { turn += 2 * .pi }
                let settle = PhoenixMotion.smooth(0.62, 1.0, t)
                feather.spine.x += offset.x * (1 - fall)
                feather.spine.y += offset.y * (1 - fall)
                feather.spine.z = from + turn * settle
                feather.spine.w *= 0.72 + 0.28 * settle
                feather.form.y *= settle
                feather.form.z *= settle
                feather.fire = SIMD4(1.2, 1, 1.2 - 0.5 * settle, 0)
                feather.look.w = PhoenixMotion.smooth(0.0, 0.12, t)
            } else {
                let flash = exp(-since / 0.11) * (1 - PhoenixMotion.smooth(2.24, 2.39, age))
                feather.fire.x += 1.1 * flash
                feather.fire.y += 0.9 * flash
                feather.fire.z += 0.5 * flash
            }
            return
        }
        if spec.kind == .egg { feather.look.w = 0; return }
        if spec.kind != .covert { feather.look.w = min(feather.look.w, reborn); return }
        let since = PhoenixRebirth.sincePassing(feather.spine.x, age: age)
        feather.look.w = PhoenixMotion.smooth(-0.03, 0.03, since)
        if since > -0.03 { feather.fire.x += 1.35 * exp(-max(0, since) / 0.24) * (1 - PhoenixMotion.smooth(2.2, 2.39, age)) }
    }

    // MARK: - 巨翼

    private mutating func giants(age: Float, strength: Float, _ motion: PhoenixMotion, _ beat: BeatField) {
        let pose = PhoenixRebirth.giantPose(age), alpha = PhoenixRebirth.giantOpacity(age)
        let joints = pose.joints(SIMD3(-0.05, -0.04, -0.06) * motion.swing(0.05) * PhoenixMotion.smooth(0.2, 0.35, age))
        let front = PhoenixRebirth.front(age), aligned = PhoenixRebirth.aligned(age)
        giantCount = PhoenixLayout.giants.count
        var slot = 0
        while slot < giantCount {
            let index = PhoenixLayout.giants[slot], spec = PhoenixLayout.specs[index]
            var feather = Self.wing(spec, joints, scale: 1.35 - 0.25 * aligned, reach: pose.reach, motion: motion, strength: 0.3)
            feather.spine.y -= 0.10 * (1 - aligned)
            // 火還在往外燒：羽根已經成形，羽尖全是火舌。
            feather.fire = SIMD4(0.26 + feather.fire.x * 0.32 + 0.6 * exp(-age / 0.15), 0.42, spec.kind == .flight ? 0.55 : 0, 0)
            feather.look.y = PhoenixLayout.hash(index, 7)
            // 浪過之後，後面的巨翼已經燒完；w 帶著浪的前緣給著色器逐像素遮。
            feather.look.w = alpha * min(1, 0.55 + 0.45 * strength)
            feather.look.x = 10 + max(-0.4, min(2.4, front))
            feathers[slot] = feather
            slot += 1
        }
    }

    // MARK: - 火幕

    private mutating func shapeRidge(_ left: PhoenixPose.Joints, _ right: PhoenixPose.Joints, _ motion: PhoenixMotion, open: Float, gather: Float, age: Float, lift: Float) {
        let half = Float(Self.ridgeCount - 1) / 2
        var index = 0
        while index < Self.ridgeCount {
            let u = (Float(index) - half) / half, distance = abs(u), side: Float = u < 0 ? -1 : 1
            // 內側八成沿著骨頭，最外側沿著第一根飛羽延伸出去。
            let joints = u < 0 ? left : right
            let along = min(1, distance / 0.66), at = joints.sample(along)
            var point = at.point
            if distance > 0.66 {
                let reach = (distance - 0.66) / 0.34
                point += PhoenixPose.direction(at.fan + 0.12 * reach + motion.swing(0.13) * -0.45) * (0.36 * reach)
            }
            point.x *= side * (u > 0 ? 0.965 : 1)
            point.y += lift * (1 - along) - 0.03
            let burning = motion.live * (1 - PhoenixMotion.smooth(0.05, 0.50, gather))
            var level = burning * (pow(BeatField.sample(motion.bands, at: (u + 1) / 2), 1.25) * 1.05 + 0.35 * motion.pulse(0.02 + 0.13 * along) + 0.10)
            if age < 2.4 {
                let landed = PhoenixRebirth.landing(distance, 0.5)
                level *= PhoenixMotion.smooth(landed - 0.12, landed + 0.20, age)
            }
            // 頸後的火壓低，頭才有乾淨的輪廓。
            level *= (0.35 + 0.65 * PhoenixMotion.smooth(0.05, 0.28, distance)) * (1 - PhoenixMotion.smooth(0.88, 1, distance))
            ridge[index] = SIMD4(point.x, point.y, level, .pi / 2 - u * 0.62)
            index += 1
        }
    }
}
