import Foundation
import Metal
import PulseFloatCore
import simd

/// 音訊地形：音樂堆成一片山脈。最前面的稜線是此刻的頻譜（左低右高），每一刻都被推向地平線，最近九秒的歌就躺在那裡。
///
/// - 高度由 `TerrainHistory`（頻譜的歷史）與著色器裡的碎形細節組成，先畫成一張高度貼圖，網格、稜線、火花都從它取高度。
/// - 線框：有遮擋關係的發光稜線，每一條黏在自己的切片上往後退；曲面：背後有月光的冰。谷裡有霧，月亮半沉在最後一道山後面。
/// - 精簡模式鏡頭固定；雕塑模式是從世界切下來的一塊地，看得到地層，慢慢環繞並接受使用者的鏡頭。
/// - 靜音時大地沉成平緩的沙丘，逐像素靜止。
@MainActor
final class TerrainTheme: GPUTheme {
    private let context: GPUContext
    private let meshes: TerrainDepthStates?
    private let bloom: GlowPass
    private let ring: GPURing
    private let targets: TerrainTargets
    private var settings = SceneSettings()
    private var tones = TerrainTones.make(style: .porcelain, palette: .aurora, surface: .wireframe)
    private var colors = Palette(.aurora).simd
    private(set) var layout = TerrainLayout(SceneSettings())
    private(set) var history: TerrainHistory
    private var beat = BeatField()
    private var film = TerrainFilm()
    private var touch: TerrainTouch?
    private var pointer: PointerField?
    private var orbit = OrbitCamera(compact: CameraPose(), sculpture: TerrainLayout.sculpturePose)
    /// 音樂的分量：靜音時大地沉下去。
    private var life: Float = 0
    /// 低音的呼吸（地平線的光）。
    private var breath: Float = 0
    private var lens = TerrainLens(TerrainStand(), aspect: 2.6)

    init(context: GPUContext) {
        self.context = context
        meshes = TerrainDepthStates(context)
        bloom = GlowPass(context: context)
        ring = GPURing(device: context.device, label: "terrain history")
        targets = TerrainTargets(context: context)
        history = TerrainHistory(columns: layout.columns, rows: layout.rows, rate: layout.rate)
    }

    var isAtRest: Bool { beat.isAtRest && life == 0 && breath == 0 && film.isSettled && touch == nil && pointer == nil }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        let next = TerrainLayout(settings)
        if next.columns != layout.columns || next.rate != layout.rate {
            history = TerrainHistory(columns: next.columns, rows: next.rows, rate: next.rate, from: history)
        }
        layout = next
        orbit.presentation = settings.presentation
        tones = TerrainTones.make(style: settings.style, palette: settings.palette, surface: settings.terrainSurface)
        colors = Palette(settings.palette).simd
    }

    func setPointer(_ pointer: PointerField) { self.pointer = pointer }

    func setUserCamera(yaw: Float, pitch: Float, zoom: Float) { orbit.adjust(yaw: yaw, pitch: pitch, zoom: zoom) }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        film.advance(beat)
        let step = beat.dt
        breath = approach(breath, beat.bass * beat.activity, dt: step, attack: 0.05, release: 0.28, snap: 3e-3)
        life = approach(life, beat.activity > 0.02 ? 1 : 0, dt: step, attack: 0.3, release: 0.38, snap: 4e-3)
        history.advance(values: frame.values, features: frame.features, dt: step, stamp: pow(beat.kick, 1.5))
        if life == 0 { history.clear() }
        react(step)
    }

    /// 沒有人碰、也已經平復：一行都不跑。
    private func react(_ dt: Float) {
        guard let pointer else { return }
        var hand = touch ?? TerrainTouch()
        hand.advance(pointer, lens: lens, reach: layout.block ? TerrainLayout.blockDepth : TerrainLayout.reach, block: layout.block, dt: dt,
                     quiet: film.isSettled ? 1 : 0.35)
        let isDone = pointer.isIdle && hand.isStill
        touch = isDone ? nil : hand
        if isDone { self.pointer = nil } else { self.pointer?.press = nil }
    }

    // MARK: - 繪製

    func encode(_ pass: GPUPass) {
        guard let meshes, let cells = ring.upload(history.cells), targets.prepare(pass, samples: layout.samples, field: layout.field),
              let field = targets.field, let scene = targets.scene, let bright = targets.bright else {
            pass.encoder()?.endEncoding()
            return
        }
        let land = makeLand(pass), audio = beat.uniforms(pass, colors: colors, effects: settings.effects)
        pass.fullscreen(context.renderPipeline(TerrainShaders.source, fragment: "terrain_field", format: .rgba16Float), to: field, label: "terrain field") {
            $0.setUniforms(land, index: 0)
            $0.setUniforms(audio, index: 1)
            $0.setFragmentBuffer(cells, offset: 0, index: 2)
            $0.setUniforms(UInt32(history.head), index: 3, vertex: false)
        }
        guard let encoder = targets.sceneEncoder(pass) else { return }
        let samples = targets.samples
        encoder.setUniforms(land, index: 0)
        encoder.setUniforms(audio, index: 1)
        encoder.setVertexTexture(field, index: 0)
        encoder.setFragmentTexture(field, index: 0)
        func draw(_ vertex: String, _ fragment: String, _ blend: GPUContext.Blend, _ body: () -> Void) {
            guard let pipeline = context.renderPipeline(TerrainShaders.source, vertex: vertex, fragment: fragment, format: .rgba16Float,
                                                        blend: blend, samples: samples, depth: TerrainTargets.depthFormat) else { return }
            encoder.setRenderPipelineState(pipeline)
            body()
        }
        encoder.setDepthStencilState(meshes.ignore)
        draw("fullscreen_vertex", "terrain_sky_fragment", .none) { encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3) }
        // 地面直接覆寫：近的山擋住後面的稜線與月亮，透過去的是桌布。
        let mesh = pass.isThumbnail ? SIMD2<Float>(96, 72) : layout.mesh
        encoder.setDepthStencilState(meshes.nearest)
        encoder.setUniforms(mesh, index: 2, fragment: false)
        draw("terrain_ground_vertex", "terrain_ground_fragment", .none) {
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: Int(mesh.x) * 2, instanceCount: Int(mesh.y) - 1)
        }
        if land.place.y < 0 || layout.block {
            draw("terrain_side_vertex", "terrain_side_fragment", layout.block ? .none : .premultiplied) {
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: Int(mesh.x) * 2, instanceCount: layout.block ? 4 : 1)
            }
        }
        encoder.setDepthStencilState(meshes.visible)
        draw("terrain_ridge_vertex", "terrain_ridge_fragment", .premultiplied) {
            let first = max(0, Int((land.place.y + land.fan.x) * land.flow.z / land.grid.y) - 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: Int(land.detail.z) * 2, instanceCount: Int(land.grid.z), baseInstance: first)
        }
        if !beat.snaps.isEmpty, !pass.isThumbnail {
            draw("terrain_spark_vertex", "terrain_spark_fragment", .premultiplied) {
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 6 * 42)
            }
        }
        encoder.endEncoding()
        pass.fullscreen(context.renderPipeline(TerrainShaders.source, fragment: "terrain_bright_fragment", format: .rgba16Float), to: bright, label: "terrain bright") {
            $0.setUniforms(land, index: 0, vertex: false)
            $0.setFragmentTexture(scene, index: 0)
        }
        let light = bloom.blur(bright, commandBuffer: pass.commandBuffer, levels: pass.isThumbnail ? 3 : 5, spread: 0.6)
        pass.fullscreen(context.renderPipeline(TerrainShaders.source, fragment: "terrain_finish_fragment"), label: "terrain finish") {
            $0.setUniforms(land, index: 0, vertex: false)
            $0.setFragmentTexture(scene, index: 0)
            $0.setFragmentTexture(light ?? bright, index: 1)
        }
    }

    private func makeLand(_ pass: GPUPass) -> TerrainLand {
        let aspect = min(12, max(0.4, Float(pass.width) / Float(max(1, pass.height)))), effects = settings.effects.amount
        var base = TerrainStand()
        // 大鼓落下的那一幀整個鏡頭也沉一下。
        base.height -= 0.035 * beat.kick * effects
        if let touch { base.roll = -0.075 * touch.sway.x; base.pitch += 0.02 * touch.sway.y }
        let stand = film.stand(base), block = layout.block
        lens = block ? TerrainLens(orbit.view(aspect: aspect, orbit: 0.42 * sin(beat.angle(0.11)) + film.turn)) : TerrainLens(stand, aspect: aspect)
        lens.front.w = pass.scale
        let wide = TerrainStand().tall * aspect, rate = Float(layout.rate) / (block ? TerrainLayout.speed / 2 : TerrainLayout.speed)
        var land = TerrainLand(lens: lens, tones: tones)
        if block {
            land.fan = SIMD4(0, TerrainLayout.blockDepth, 0, TerrainLayout.blockWidth / 2)
            land.place = SIMD4(0, 0, 1, TerrainLayout.blockWidth)
        } else {
            let near = max(0.16, -stand.depth), lean = abs(stand.roll)
            let open = atan(lens.right.w * cos(lean) + lens.up.w * sin(lean)) + abs(stand.yaw)
            land.fan = SIMD4(near, 30, tan(min(1.3, open)) * 1.01, 0)
            land.place = SIMD4(stand.x, stand.depth, 0, 2 * wide * 3 * 0.93)
        }
        let gap = Float(layout.lineStep) / rate, range = land.fan.y - land.fan.x
        land.flow = SIMD4(Float(Double(history.count) + history.fraction), Float(history.fraction), rate, Float(history.rows))
        land.grid = SIMD4(Float(history.columns), Float(layout.lineStep), (range / gap).rounded(.up) + 3, layout.field.y)
        land.detail = SIMD4(layout.field.x, layout.octaves, pass.isThumbnail ? 65 : layout.ridge, 0.62)
        land.shape = SIMD4(block ? 0.95 : 1.02, block ? 0 : 0.13, TerrainLayout.reach, effects)
        land.mood = SIMD4(film.flat, life * life * (3 - 2 * life), settings.terrainSurface == .surface ? 1 : 0, breath)
        land.film = SIMD4(film.front, film.weight, film.phase, film.dim)
        land.gates = SIMD4(film.age * 9, film.gates, 0, 0)
        if let touch {
            land.touch = touch.packed
            (land.ring0, land.ring1, land.ring2) = (touch.rings[0], touch.rings[1], touch.rings[2])
        }
        placeSun(&land, wide: wide, effects: effects)
        // 縮圖的線加粗，輪廓才看得到。
        land.canvas = SIMD4(Float(pass.width), Float(pass.height), pass.isThumbnail ? 0.8 : (pass.size.y > 220 ? 1.25 : 1), pass.isThumbnail ? 1 : 0)
        land.skyLow.w = Float(beat.angle(0.13))
        land.skyMiddle.w = Float(beat.angle(0.19))
        return land
    }

    private func placeSun(_ land: inout TerrainLand, wide: Float, effects: Float) {
        let pulse = 0.10 * beat.kick * effects + 0.18 * breath, dark = 1 - 0.9 * film.dim
        if layout.block {
            let center = SIMD3<Float>(1.35, 0.95, -TerrainLayout.blockDepth - 1.1), eye = SIMD3(lens.eye.x, lens.eye.y, lens.eye.z)
            let to = center - eye, distance = max(0.5, simd_length(to))
            // 繞到背面時月亮在前面，會蓋不住大地：淡掉。
            let behind = min(1, max(0, (simd_dot(to, SIMD3(0, 0, -1)) / distance + 0.1) / 0.4))
            land.sun = SIMD4(to / distance, (0.62 + 0.1 * film.sunSwell) / distance)
            land.sky = SIMD4((0.86 + pulse) * dark * behind, 0, film.ember * 0.6, film.rays * behind)
            return
        }
        let across = wide * 0.36 * (1 - 0.75 * film.sunSwell), rise = 0.056 + film.sunRise
        land.sun = SIMD4(simd_normalize(SIMD3(across, rise, -1)), 0.086 * min(1.25, max(0.8, wide / 0.7)) * (1 + 0.55 * film.sunSwell))
        land.sky = SIMD4((0.86 + pulse) * dark, (0.70 + 0.45 * breath + 0.35 * beat.kick * effects) * (1 - 0.8 * film.dim),
                         film.ember, film.rays)
    }
}
