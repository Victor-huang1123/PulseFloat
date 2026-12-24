import Foundation
import Metal
import PulseFloatCore
import simd

/// 把 `PianoMotion` 畫出來：烘焙好的琴身、琴弦、面板裡的倒影、升起的光、琴鍵、光橋與塵埃，最後疊上光暈。
@MainActor
struct PianoRenderer {
    /// 以下與 MSL 的同名結構逐位元相同；欄位說明在 shader。
    private struct Frame: BitwiseCopyable {
        var view, camera, state, look, low, mid, high, felt, lamp, drift, left, right: SIMD4<Float>
        var snap0, snap1, snap2, snap3, snap4, snap5: SIMD4<Float>
    }
    private struct Key: BitwiseCopyable { var place, pose, light, near: SIMD4<Float> }
    private struct Wire: BitwiseCopyable { var ends, look, state: SIMD4<Float> }
    private struct Ribbon: BitwiseCopyable { var place, look: SIMD4<Float> }
    private struct Beam: BitwiseCopyable { var from, to, look: SIMD4<Float> }

    /// 琴身的圖和尺寸、配色、畫質有關。
    private struct BakeKey: Equatable {
        var width, height: Int
        var scale: Float
    }

    private static let samples = 4
    private static let depthFormat = MTLPixelFormat.depth32Float

    private let context: GPUContext
    private let glowPass: GlowPass
    private let keyRing, wireRing, ribbonRing, beamRing, fieldRing: GPURing
    private var keys = [Key](repeating: Key(place: .zero, pose: .zero, light: .zero, near: .zero), count: PianoLayout.keyCount)
    private var wires = [Wire](repeating: Wire(ends: .zero, look: .zero, state: .zero), count: PianoLayout.keyCount)
    private var ribbons: [Ribbon] = []
    private var beams: [Beam] = []
    private let glyphs: NoteGlyphs
    private let nameRing: GPURing
    private var names: [NoteGlyph] = []
    private let writes, tests: (any MTLDepthStencilState)?

    private var bakeKey: BakeKey?
    private var body, mask, color, depth, light: (any MTLTexture)?

    init(context: GPUContext) {
        self.context = context
        glowPass = GlowPass(context: context)
        func ring(_ label: String) -> GPURing { GPURing(device: context.device, label: "piano " + label) }
        (keyRing, wireRing, ribbonRing, beamRing, fieldRing) = (ring("keys"), ring("wires"), ring("ribbons"), ring("beams"), ring("field"))
        (glyphs, nameRing) = (NoteGlyphs(context: context), ring("names"))
        names.reserveCapacity(PianoLayout.keyCount * 3)
        ribbons.reserveCapacity(PianoMotion.capacity + PianoTouch.capacity)
        beams.reserveCapacity(PianoLayout.keyCount)
        func state(write: Bool, _ compare: MTLCompareFunction) -> (any MTLDepthStencilState)? {
            let descriptor = MTLDepthStencilDescriptor()
            descriptor.depthCompareFunction = compare
            descriptor.isDepthWriteEnabled = write
            return context.device.makeDepthStencilState(descriptor: descriptor)
        }
        writes = state(write: true, .less)
        tests = state(write: false, .always)
    }

    /// 配色或畫質改變：琴身要重新烘焙。
    mutating func invalidate() { bakeKey = nil }

    mutating func encode(_ pass: GPUPass, motion: PianoMotion, touch: PianoTouch?, beat: BeatField, tones: PianoTones, settings: SceneSettings) -> Bool {
        let frame = makeFrame(pass, motion: motion, beat: beat, tones: tones, settings: settings)
        guard prepare(pass, frame), let color, let depth, let body, let mask else { return false }
        fill(motion, touch, drop: beat.drop)
        guard let keyBuffer = keyRing.upload(keys), let wireBuffer = wireRing.upload(wires), let field = fieldRing.upload(touch?.field ?? motion.field) else { return false }
        let ribbonBuffer = ribbonRing.upload(ribbons), beamBuffer = beamRing.upload(beams)
        let motes = pass.isThumbnail ? 0 : 6 * 16 + (settings.quality == .low ? 0 : (settings.quality == .medium ? 50 : 110))

        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = color
        descriptor.colorAttachments[0].resolveTexture = pass.target
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].storeAction = .multisampleResolve
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        descriptor.depthAttachment.texture = depth
        descriptor.depthAttachment.loadAction = .clear
        descriptor.depthAttachment.storeAction = .dontCare
        descriptor.depthAttachment.clearDepth = 1
        guard let encoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return false }
        encoder.label = "piano"
        encoder.setUniforms(frame, index: 0)
        encoder.setUniforms(Float(0), index: 4, vertex: false)
        if let tests { encoder.setDepthStencilState(tests) }

        let format = pass.target.pixelFormat
        if let pipeline = pipeline("fullscreen_vertex", "piano_body", format, .none) {
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentBuffer(field, offset: 0, index: 1)
            encoder.setFragmentTexture(body, index: 0)
            encoder.setFragmentTexture(mask, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        quads(encoder, "piano_wire", format, wireBuffer, wires.count, isTouched: touch != nil)
        encoder.setVertexBuffer(keyBuffer, offset: 0, index: 1)
        encoder.setFragmentBuffer(keyBuffer, offset: 0, index: 1)
        encoder.setFragmentBuffer(field, offset: 0, index: 3)
        if settings.quality != .low, !pass.isThumbnail, let pipeline = pipeline("piano_key_vertex", "piano_key_mirror", format, .premultiplied) {
            encoder.setRenderPipelineState(pipeline)
            encoder.setUniforms(Float(1), index: 2, fragment: false)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 36, instanceCount: keys.count)
        }
        if let ribbonBuffer { quads(encoder, "piano_ribbon", format, ribbonBuffer, ribbons.count) }
        if let writes { encoder.setDepthStencilState(writes) }
        if let pipeline = pipeline("piano_key_vertex", "piano_key", format, .none) {
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBuffer(keyBuffer, offset: 0, index: 1)
            encoder.setUniforms(Float(0), index: 2, fragment: false)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 36, instanceCount: keys.count)
        }
        if let beamBuffer { quads(encoder, "piano_beam", format, beamBuffer, beams.count) }
        if let tests { encoder.setDepthStencilState(tests) }
        if motes > 0 { quads(encoder, "piano_mote", format, field, motes) }
        encoder.endEncoding()

        bloom(pass, frame: frame, wires: wireBuffer, ribbons: ribbonBuffer, beams: beamBuffer, field: field, motes: min(motes, 6 * 16),
              isLow: settings.quality == .low, isTouched: touch != nil)
        if !pass.isThumbnail { drawNames(pass, motion, frame, tones) }
        return true
    }

    /// 只有發光物的半解析度圖，暈開後疊回去。
    private func bloom(_ pass: GPUPass, frame: Frame, wires wireBuffer: any MTLBuffer, ribbons ribbonBuffer: (any MTLBuffer)?,
                       beams beamBuffer: (any MTLBuffer)?, field: any MTLBuffer, motes: Int, isLow: Bool, isTouched: Bool) {
        guard let light, frame.state.x > 0 || isTouched || !ribbons.isEmpty || !beams.isEmpty,
              let encoder = pass.encoder(to: light, label: "piano light") else { return }
        encoder.setUniforms(frame, index: 0)
        encoder.setUniforms(Float(1), index: 4, vertex: false)
        let format = light.pixelFormat
        quads(encoder, "piano_wire", format, wireBuffer, wires.count, samples: 1, isTouched: isTouched)
        if let ribbonBuffer { quads(encoder, "piano_ribbon", format, ribbonBuffer, ribbons.count, samples: 1) }
        if let beamBuffer { quads(encoder, "piano_beam", format, beamBuffer, beams.count, samples: 1) }
        if motes > 0 { quads(encoder, "piano_mote", format, field, motes, samples: 1) }
        encoder.endEncoding()
        guard let glow = glowPass.blur(light, commandBuffer: pass.commandBuffer, levels: isLow ? 3 : 5, spread: 0.55) else { return }
        glowPass.composite(glow, over: pass.target, commandBuffer: pass.commandBuffer, intensity: 0.50, haze: 0.95, edge: 16, scale: pass.scale)
    }

    private func pipeline(_ vertex: String, _ fragment: String, _ format: MTLPixelFormat, _ blend: GPUContext.Blend, samples: Int = samples) -> (any MTLRenderPipelineState)? {
        context.renderPipeline(PianoShaders.source, vertex: vertex, fragment: fragment, format: format, blend: blend, samples: samples,
                               depth: samples > 1 ? Self.depthFormat : .invalid)
    }

    private func quads(_ encoder: any MTLRenderCommandEncoder, _ name: String, _ format: MTLPixelFormat, _ buffer: any MTLBuffer, _ count: Int, samples: Int = samples,
                       isTouched: Bool = false) {
        guard count > 0, let pipeline = pipeline(name + "_vertex", isTouched ? name + "_touch" : name, format, samples > 1 ? .premultiplied : .additive, samples: samples) else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(buffer, offset: 0, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
    }

    /// 按著的鍵上方的小字；疊在光暈之後才清楚。爆點時琴鍵都飛走了，字先收起來。
    private mutating func drawNames(_ pass: GPUPass, _ motion: PianoMotion, _ frame: Frame, _ tones: PianoTones) {
        names.removeAll(keepingCapacity: true)
        let unit = frame.view.z, size = PianoMotion.nameSize * unit
        guard size > 6 * pass.scale else { return }
        let root = PianoLayout.screenHeight(y: 0.35, z: 0.05), away = PianoLayout.distance - 0.35 * sin(PianoLayout.pitch) - (0.05 - PianoLayout.target) * cos(PianoLayout.pitch)
        var i = 0
        while i < motion.keys.count {
            let key = motion.keys[i], alpha = key.name * (1 - motion.stage)
            if key.row >= 0, alpha > 0.01, key.tint > 1.5 {
                let tag = tones.hands.tag(isLeft: key.tint < 2.5, lit: 1)
                let center = SIMD2(frame.view.x * 0.5 + PianoLayout.keys[i].x * PianoLayout.distance / away * unit, frame.camera.w - (root + 0.75 + Float(key.row) * 1.12) * unit)
                NoteGlyphs.append(i, to: &names, center: center, size: size, ink: SIMD4(tag.ink, alpha), rim: SIMD4(tag.rim, alpha))
            }
            i += 1
        }
        guard let buffer = nameRing.upload(names),
              let pipeline = context.renderPipeline(PianoShaders.source, vertex: "piano_name_vertex", fragment: "piano_name", format: pass.target.pixelFormat, blend: .premultiplied),
              let encoder = pass.encoder(clear: false, label: "piano names") else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setUniforms(frame, index: 0, fragment: false)
        encoder.setVertexBuffer(buffer, offset: 0, index: 1)
        encoder.setFragmentTexture(glyphs.texture, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: names.count)
        encoder.endEncoding()
    }

    // MARK: - 資料

    private mutating func fill(_ motion: PianoMotion, _ touch: PianoTouch?, drop: BeatPulse) {
        var slot = 0
        while slot < keys.count {
            let i = PianoLayout.drawOrder[slot], key = PianoLayout.keys[i], state = motion.keys[i], pose = motion.poses[i]
            let left = key.left > 0 && i > 0 ? motion.keys[i - 1].press : 0
            let right = key.right > 0 && i + 1 < motion.keys.count ? motion.keys[i + 1].press : 0
            keys[slot] = Key(place: SIMD4(key.x, key.halfWidth, key.isBlack ? 1 : 0, state.tint),
                             pose: SIMD4(pose.y, pose.z, pose.angle, max(-0.12, state.press) * (1 - pose.flight)),
                             light: SIMD4(state.glow, pose.flash, pose.flight, motion.hops[i] * (1 - pose.flight)),
                             near: SIMD4(key.left, key.right, left, right))
            let wire = PianoLayout.wires[i], now = motion.wires[i]
            // 低音弦最後畫，疊在中音弦上面。
            wires[(i + PianoLayout.keyCount - 20) % PianoLayout.keyCount] = Wire(
                ends: SIMD4(wire.start.x, wire.start.y, wire.end.x, wire.end.y), look: SIMD4(wire.radius, wire.isWound ? 1 : 0, state.tint, Float(i)),
                state: SIMD4(now.level, now.swing, now.flash, state.voice))
            if let voice = touch?.voices[i] { add(voice, to: slot, wire: (i + PianoLayout.keyCount - 20) % PianoLayout.keyCount) }
            slot += 1
        }
        ribbons.removeAll(keepingCapacity: true)
        var i = 0
        while i < motion.ribbons.count {
            if motion.ribbons[i].isAlive { append(motion.ribbons[i], seed: Float(i) * 0.618) }
            i += 1
        }
        i = 0
        while let touch, i < touch.ribbons.count {
            append(touch.ribbons[i], seed: Float(touch.ribbons[i].key) * 0.618)
            i += 1
        }
        beams.removeAll(keepingCapacity: true)
        if let touch { strikeHammers(touch) }
        guard drop.strength > 0 else { return }
        i = 0
        while i < keys.count {
            let key = PianoLayout.keys[i], flight = motion.poses[i].flight
            // 每個黑鍵一根細橋讓雙螺旋讀得出來；正在響的音是明亮的光。
            let power = flight * flight * ((key.isBlack ? 0.30 : 0) + 1.5 * motion.keys[i].glow)
            if power > 0.01 {
                let turn = PianoDrop.phase(age: drop.age, along: key.along, isBlack: false, seed: drop.seed)
                let arm = SIMD2(cos(turn), sin(turn)) * (PianoDrop.radius - 0.35), axis = PianoDrop.axis
                let wide = motion.keys[i].glow > 0.05 ? key.halfWidth : 0.10
                let x = key.x * 0.925
                beams.append(Beam(from: SIMD4(x, axis.x + arm.x, axis.y + arm.y, wide), to: SIMD4(x, axis.x - arm.x, axis.y - arm.y, wide),
                                  look: SIMD4(motion.keys[i].tint, power, 0, 0)))
            }
            i += 1
        }
    }

    private mutating func append(_ ribbon: PianoMotion.Ribbon, seed: Float) {
        let key = PianoLayout.keys[ribbon.key]
        let wide: Float = ribbon.strength > PianoTouch.heavy ? 1.9 : (key.isBlack ? 1.25 : 1.0)
        ribbons.append(Ribbon(place: SIMD4(key.x, key.halfWidth * wide, ribbon.gone < 0 ? 0 : ribbon.gone * PianoMotion.speed + 0.35, ribbon.since * PianoMotion.speed),
                              look: SIMD4(ribbon.tint < 0 ? key.tone : ribbon.tint, ribbon.strength, ribbon.gone < 0 ? 1 : 0, seed)))
    }

    /// 手指的那一份疊在音樂上面；在空中的琴鍵（爆點）不受影響。
    private mutating func add(_ voice: PianoTouch.Voice, to slot: Int, wire: Int) {
        let ground = 1 - keys[slot].light.z
        keys[slot].pose.w = max(-0.12, min(1.5, keys[slot].pose.w + voice.press.value * ground))
        keys[slot].light.x = min(1.3, keys[slot].light.x + voice.glow * ground)
        keys[slot].light.w += voice.hop * ground
        let state = wires[wire].state
        wires[wire].state = SIMD4(max(state.x, voice.level), max(state.y, voice.swing), min(1.5, state.z + voice.flash), state.w)
    }

    /// 琴槌往上敲到弦的那一點光。
    private mutating func strikeHammers(_ touch: PianoTouch) {
        var i = 0
        while i < touch.voices.count {
            let power = touch.voices[i].hammer
            if power > 0.02 {
                let wire = PianoLayout.wires[i]
                beams.append(Beam(from: SIMD4(wire.start.x, 1.2, -2.6, 0.13), to: SIMD4(wire.start.x, 2.6, -3.1, 0.13), look: SIMD4(PianoLayout.keys[i].tone, 1.6 * power, 0, 0)))
            }
            i += 1
        }
    }

    private func makeFrame(_ pass: GPUPass, motion: PianoMotion, beat: BeatField, tones: PianoTones, settings: SceneSettings) -> Frame {
        let width = Float(pass.width), height = Float(pass.height), unit = PianoLayout.unit(SIMD2(width, height))
        let line = PianoLayout.line(height, unit: unit)
        let quality: Float = settings.quality == .low ? 0 : (settings.quality == .medium ? 1 : 2), live = motion.live
        func pulse(_ i: Int) -> SIMD4<Float> {
            let slots = beat.snaps.slots
            return i < slots.count ? SIMD4(slots[i].age, slots[i].strength, 0, slots[i].seed) : .zero
        }
        return Frame(
            view: SIMD4(width, height, unit, pass.scale),
            camera: SIMD4(sin(PianoLayout.pitch), cos(PianoLayout.pitch), PianoLayout.distance, line),
            state: SIMD4(live, motion.tension, motion.stage, settings.amount),
            look: SIMD4(quality, pass.isThumbnail ? 1 : 0, beat.kick, beat.snap),
            low: SIMD4(tones.low, 1), mid: SIMD4(tones.mid, 1), high: SIMD4(tones.high, 1), felt: SIMD4(tones.felt, 1), lamp: SIMD4(tones.lamp, 1),
            drift: live > 0 ? live * SIMD4(beat.wave(0.31), beat.wave(0.23, 1.3), beat.wave(0.27, 2.1), beat.wave(0.17, 0.4)) : .zero,
            left: SIMD4(tones.left, 1), right: SIMD4(tones.right, 1),
            snap0: pulse(0), snap1: pulse(1), snap2: pulse(2), snap3: pulse(3), snap4: pulse(4), snap5: pulse(5))
    }

    // MARK: - 貼圖

    private mutating func prepare(_ pass: GPUPass, _ frame: Frame) -> Bool {
        let key = BakeKey(width: pass.width, height: pass.height, scale: pass.scale)
        guard key != bakeKey else { return true }
        if color?.width != pass.width || color?.height != pass.height {
            color = context.texture(width: pass.width, height: pass.height, format: pass.target.pixelFormat, samples: Self.samples, label: "piano color")
            depth = context.texture(width: pass.width, height: pass.height, format: Self.depthFormat, samples: Self.samples, label: "piano depth")
            body = context.texture(width: pass.width, height: pass.height, label: "piano body")
            mask = context.texture(width: pass.width, height: pass.height, format: .rgba8Unorm, label: "piano mask")
        }
        let divisor = frame.look.x == 0 ? 4 : 2
        light = pass.isThumbnail ? nil : context.texture(width: max(1, pass.width / divisor), height: max(1, pass.height / divisor), label: "piano light")
        guard let body, let mask, let pipeline = context.renderPipeline(PianoShaders.source, fragment: "piano_bake", format: body.pixelFormat, extraFormats: [mask.pixelFormat])
        else { return false }
        let descriptor = MTLRenderPassDescriptor()
        for (index, texture) in [body, mask].enumerated() {
            descriptor.colorAttachments[index].texture = texture
            descriptor.colorAttachments[index].loadAction = .dontCare
            descriptor.colorAttachments[index].storeAction = .store
        }
        guard let encoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return false }
        encoder.label = "piano bake"
        encoder.setRenderPipelineState(pipeline)
        encoder.setUniforms(frame, index: 0, vertex: false)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        bakeKey = key
        return true
    }
}
