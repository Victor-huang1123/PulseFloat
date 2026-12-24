import Foundation
import Metal
import PulseFloatCore
import simd

/// 粒子球：數萬顆粒子組成的數學雕塑。平常是一顆繞著光環的球，音樂響起後每隔約八小節像鳥群一樣飛成下一個形狀。
///
/// 粒子的位置是「編號、形狀、進度、鼓點」的純函數，在 compute 裡算一次；CPU 每幀只更新一份 uniform。
/// 頻譜沿著畫面由左到右把表面往外推；大鼓是由核心走過整件雕塑的壓力波，小鼓甩出一小段，hi-hat 讓零星幾顆閃一下。
@MainActor
final class ParticleSphereTheme: GPUTheme {
    private static let floorY: Float = -1.06
    /// 每顆粒子算好的資料（MSL 的 `Mote`）。
    private static let moteStride = 48, attractorLength = 512 * 128 * 16

    private let context: GPUContext
    private let bloom: GlowPass
    private let mirrorBlur: GlowPass
    private var settings = SceneSettings()
    private var material = ParticleSphereMaterial.make(style: .porcelain, palette: .aurora)
    private var beat = BeatField()
    private(set) var motion = ParticleSphereMotion()
    private var pointer = PointerField()
    private var touch: ParticleSphereTouch?
    private var camera = OrbitCamera(compact: CameraPose(distance: 4.9, elevation: 5, fov: 26),
                                     sculpture: CameraPose(target: SIMD3(0, -0.36, 0), distance: 6.3, elevation: 13, azimuth: -8, fov: 29))

    private var motes, mirrored, paths: (any MTLBuffer)?
    private var pathsReady = false
    private var sum, cover, bright, mirror: (any MTLTexture)?
    private var targetKey = SIMD3<Int>(0, 0, 0)

    init(context: GPUContext) {
        self.context = context
        bloom = GlowPass(context: context)
        mirrorBlur = GlowPass(context: context)
    }

    var isAtRest: Bool { beat.isAtRest && motion.isSettled && touch == nil }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        material = ParticleSphereMaterial.make(style: settings.style, palette: settings.palette)
        camera.presentation = settings.presentation
    }

    func setPointer(_ pointer: PointerField) { self.pointer = pointer }

    func setUserCamera(yaw: Float, pitch: Float, zoom: Float) { camera.adjust(yaw: yaw, pitch: pitch, zoom: zoom) }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        motion.update(beat, frame: frame)
        guard touch != nil || !pointer.isIdle else { return }
        var hand = touch ?? ParticleSphereTouch()
        hand.update(pointer, dt: beat.dt)
        touch = hand.isLive ? hand : nil
    }

    // MARK: - 繪製

    func encode(_ pass: GPUPass) {
        let small = pass.isThumbnail, isFloor = settings.presentation == .sculpture && !small
        let count = small ? 9_024 : Self.particleCount(settings.quality)
        guard prepare(pass, floor: isFloor), let motes, let paths, let sum, let cover, let bright,
              let place = context.computePipeline(ParticleSphereShaders.source, "particle_place"),
              let draw = context.renderPipeline(ParticleSphereShaders.source, vertex: "particle_vertex", fragment: "particle_fragment",
                                                format: .rgba16Float, blend: .additive),
              let resolve = context.renderPipeline(ParticleSphereShaders.source, fragment: "particle_resolve", format: pass.target.pixelFormat) else {
            pass.encoder(label: "particles clear")?.endEncoding()
            return
        }
        var uniforms = makeUniforms(pass, count: count)
        guard let compute = pass.commandBuffer.makeComputeCommandEncoder() else { return }
        compute.label = "particles place"
        if !pathsReady, let trace = context.computePipeline(ParticleSphereShaders.source, "particle_attractor") {
            compute.setComputePipelineState(trace)
            compute.setBuffer(paths, offset: 0, index: 0)
            compute.dispatchThreadgroups(MTLSize(width: 8, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
            pathsReady = true
        }
        func dispatch(_ target: any MTLBuffer, _ number: Int) {
            compute.setComputePipelineState(place)
            compute.setBuffer(target, offset: 0, index: 0)
            compute.setUniforms(uniforms, index: 1)
            compute.setBuffer(paths, offset: 0, index: 2)
            compute.dispatchThreadgroups(MTLSize(width: number / 64, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
        }
        dispatch(motes, count)
        let reflections = count / 3 / 64 * 64
        if isFloor, let mirrored {
            uniforms.ground.y = 1
            dispatch(mirrored, reflections)
            uniforms.ground.y = 0
        }
        compute.endEncoding()

        func scatter(_ source: any MTLBuffer, _ number: Int, to texture: any MTLTexture, _ label: String) {
            guard let encoder = pass.encoder(to: texture, label: label) else { return }
            encoder.setRenderPipelineState(draw)
            encoder.setVertexBuffer(source, offset: 0, index: 0)
            encoder.setUniforms(uniforms, index: 1, fragment: false)
            encoder.setVertexTexture(cover, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: number)
            encoder.endEncoding()
        }
        if uniforms.ground.w > 0 { encodeCover(pass, uniforms, count: count, to: cover) }
        scatter(motes, count, to: sum, "particles")
        pass.fullscreen(context.renderPipeline(ParticleSphereShaders.source, fragment: "particle_bright", format: .rgba16Float), to: bright, label: "particles bright") {
            $0.setUniforms(uniforms, index: 0, vertex: false)
            $0.setFragmentTexture(sum, index: 0)
        }
        let light = bloom.blur(bright, commandBuffer: pass.commandBuffer, levels: small ? 3 : (settings.quality == .low ? 4 : 5), spread: 0.62)
        var reflection: (any MTLTexture)?
        if isFloor, let mirrored, let mirror {
            uniforms.ground.w = 0
            scatter(mirrored, reflections, to: mirror, "particles mirror")
            reflection = mirrorBlur.blur(mirror, commandBuffer: pass.commandBuffer, levels: 2, spread: 0.2)
        }
        let finish = makeResolve(pass, uniforms, floor: reflection != nil, small: small)
        pass.fullscreen(resolve, label: "particles resolve") {
            $0.setUniforms(uniforms, index: 0, vertex: false)
            $0.setUniforms(finish, index: 1, vertex: false)
            $0.setFragmentTexture(sum, index: 0)
            $0.setFragmentTexture(light, index: 1)
            $0.setFragmentTexture(reflection ?? light, index: 2)
        }
    }

    private func encodeCover(_ pass: GPUPass, _ uniforms: ParticleSphereUniforms, count: Int, to cover: any MTLTexture) {
        guard let pipeline = context.renderPipeline(ParticleSphereShaders.source, vertex: "particle_cover_vertex", fragment: "particle_cover_fragment",
                                                    format: .r16Float, blend: .maximum),
              let encoder = pass.encoder(to: cover, label: "particles cover") else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(motes, offset: 0, index: 0)
        encoder.setUniforms(uniforms, index: 1, fragment: false)
        encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: count)
        encoder.endEncoding()
    }

    /// 64 的倍數（compute 一組 64 顆）。
    static func particleCount(_ quality: RenderQuality) -> Int {
        switch quality {
        case .low: 28_032
        case .medium: 56_000
        case .high: 110_080
        }
    }

    private func makeUniforms(_ pass: GPUPass, count: Int) -> ParticleSphereUniforms {
        let size = SIMD2(Float(pass.width), Float(pass.height)), aspect = size.x / max(1, size.y), amount = settings.effects.amount
        let drop = beat.drop, filming = drop.strength > 0, age = drop.age + 0.05
        var out = ParticleSphereUniforms()

        // 鏡頭：張力時慢慢推近，爆開的瞬間衝進碎片裡，跟著新的形狀一起退回原位。
        var shot = camera, near = 1 - 0.13 * motion.pull
        if filming {
            let dive = Self.smooth(drop.age / 0.34) * (1 - Self.smooth((drop.age - 0.36) / 1.30))
            near = 1 - motion.filmWeight * (0.60 * dive + 0.13 * exp(-drop.age / 0.12) * (1 - Self.smooth(drop.age / 0.5)))
        }
        near *= max(1, 2.45 / max(0.3, aspect))
        shot.compact.distance *= near
        shot.sculpture.distance *= near
        let view = shot.view(aspect: aspect, orbit: beat.angle(0.052))
        out.viewProjection = view.viewProjection
        let distance = simd_length(SIMD3(view.eye.x, view.eye.y, view.eye.z) - (settings.presentation == .compact ? shot.compact : shot.sculpture).target)
        (out.eye, out.right, out.up, out.forward) = (SIMD4(view.eye.x, view.eye.y, view.eye.z, distance), view.right, view.up, view.forward)
        out.view = SIMD4(size.x, size.y, pass.scale, size.y * 0.5 / view.up.w)

        out.flow = SIMD4(Float(beat.angle(0.105)), Float(beat.angle(0.17)), Float(beat.angle(0.46)), Float(beat.angle(0.62)))
        out.stage = SIMD4(Float(motion.from.rawValue), Float(motion.to.rawValue), motion.phase, Float(motion.flight % 16) * 0.377)
        out.film = SIMD4(filming ? age : -1, motion.filmWeight, motion.pull, drop.seed)
        let shutter: Float = filming ? 1 / 30 : (motion.isFlying || motion.pull > 0 ? 1 / 42 : 0)
        out.past = SIMD4(max(0, motion.phase - motion.rate * shutter), filming ? max(0, age - shutter) : -1,
                         min(1, max(0, motion.pull - motion.pullRate * shutter)), shutter)
        out.beat = SIMD4(beat.kick, motion.energy, motion.bass, amount)
        let grain = material.grain * pow(76_800 / Float(count), 0.42)
        out.make = SIMD4(grain, material.spread, material.solid, material.bloom)
        out.light = material.light
        (out.low, out.mid, out.high) = (SIMD4(material.low, 1), SIMD4(material.mid, 1), SIMD4(material.high, 1))
        (out.hot, out.shade) = (SIMD4(material.hot, material.heat), SIMD4(material.shade, 1))
        var i = 0
        while i < 6 {
            let kick = beat.kicks.slots[i], snap = beat.snaps.slots[i]
            out.hits[i] = SIMD4(kick.age, kick.strength, 0, kick.seed)
            out.hits[i + 6] = SIMD4(snap.age, snap.strength, 0, snap.seed)
            i += 1
        }
        i = 0
        while i < 12 {
            out.bands[i] = SIMD4(motion.bands[i * 4], motion.bands[i * 4 + 1], motion.bands[i * 4 + 2], motion.bands[i * 4 + 3])
            i += 1
        }
        let film = filming ? motion.filmWeight : 0
        out.ground = SIMD4(Self.floorY, 0, Float(count), (1 - min(1, motion.pull * 1.5)) * (1 - film * (1 - Self.smooth((drop.age - 1.35) / 0.4))))
        touch?.fill(&out, scale: pass.scale, weight: filming || beat.tension > 0 ? 0.4 : 1)
        return out
    }

    /// 核心的光、爆點的光環與合成的參數。
    private func makeResolve(_ pass: GPUPass, _ uniforms: ParticleSphereUniforms, floor: Bool, small: Bool) -> ParticleSphereResolve {
        func heart(_ shape: ParticleSphereMotion.Shape) -> Float {
            switch shape {
            case .sphere: 0.30
            case .galaxy: 0.42
            case .wormhole: 0.24
            case .lotus: 0.16
            default: 0
            }
        }
        let center = uniforms.viewProjection * SIMD4<Float>(0, 0, 0, 1), w = max(0.01, center.w), drop = beat.drop
        let amount = settings.effects.amount, away = Self.smooth(motion.phase)
        let core = heart(motion.from) * (1 - away) + heart(motion.to) * away
        var flare = core * (1 + 1.1 * beat.kick * amount), beam = 0.25 * beat.kick * amount
        flare += motion.pull * motion.pull * 2.6
        beam += motion.pull * 1.3
        var out = ParticleSphereResolve()
        if drop.strength > 0 {
            let landed = Self.smooth((drop.age - 1.3) / 0.5), blast = exp(-drop.age / 0.15) * 1.9
            flare = flare * landed + blast + 0.22 * exp(-drop.age / 0.5) * (1 - landed)
            beam = max(beam * landed, blast * 0.9)
            out.ring = SIMD4(14 + drop.age * 560, 3.5 + drop.age * 26, 1.1 * exp(-drop.age * 3.4) * drop.strength * motion.filmWeight, 1.35)
            if drop.age > 0.9 { out.ring.z = 0 }
        }
        let spot = SIMD2((center.x / w * 0.5 + 0.5) * uniforms.view.x, (0.5 - center.y / w * 0.5) * uniforms.view.y)
        if let touch, drop.strength == 0 { flare *= 1 - touch.cover(spot / pass.scale) * (1 - motion.pull) }
        out.flare = SIMD4(spot.x, spot.y, flare, beam)
        let frame = drop.strength > 0 ? motion.filmWeight * Self.smooth(drop.age / 0.15) * (1 - Self.smooth((drop.age - 1.3) / 0.5)) : 0
        out.mix = SIMD4(material.bloom, frame, floor ? 1 : 0, small ? 1 : 0)
        return out
    }

    private static func smooth(_ x: Float) -> Float { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }

    // MARK: - 資源

    /// 尺寸、畫質或呈現方式改變時才重建；平常只比對。
    private func prepare(_ pass: GPUPass, floor: Bool) -> Bool {
        let wanted = SIMD3(pass.width, pass.height, floor ? 1 : 0)
        if wanted != targetKey {
            targetKey = wanted
            sum = context.texture(width: pass.width, height: pass.height, label: "particles sum")
            cover = context.texture(width: pass.width / 4, height: pass.height / 4, format: .r16Float, label: "particles cover")
            bright = context.texture(width: pass.width / 2, height: pass.height / 2, label: "particles bright")
            mirror = floor ? context.texture(width: pass.width / 2, height: pass.height / 2, label: "particles mirror") : nil
            if !floor { mirrorBlur.releaseTextures() }
        }
        let most = (pass.isThumbnail ? 9_024 : Self.particleCount(settings.quality)) * Self.moteStride
        if motes?.length != most { motes = buffer(most, "particles") }
        if floor, mirrored?.length != most / 3 { mirrored = buffer(most / 3, "particles mirrored") }
        if !floor { mirrored = nil }
        if paths == nil { paths = buffer(Self.attractorLength, "particles attractor") }
        return sum != nil && cover != nil && bright != nil && motes != nil && paths != nil
    }

    private func buffer(_ length: Int, _ label: String) -> (any MTLBuffer)? {
        let made = context.device.makeBuffer(length: length, options: .storageModePrivate)
        made?.label = label
        return made
    }
}
