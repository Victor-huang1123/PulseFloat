import Metal
import PulseFloatCore
import simd

/// 浮世繪：會動的木版畫，浪脊的起伏是頻譜（Metal）。
///
/// CPU 只移動每道浪的 16 個控制點（`UkiyoSea`），浪身、墨線與浪爪由頂點著色器展開，以 4x MSAA 平塗；
/// 最後一道 pass 把這張「印好的顏色」壓進預先烘焙的和紙紋理。
@MainActor
final class UkiyoTheme: GPUTheme {
    private let context: GPUContext
    private let bake: UkiyoBake
    private let mesh: UkiyoMesh?
    private let hornRing: GPURing, dropRing: GPURing, boatRing: GPURing
    private var settings = SceneSettings()
    private var inks = UkiyoInks(.glacier)
    private var beat = BeatField()
    private(set) var motion = UkiyoMotion()
    private(set) var sea = UkiyoSea()
    /// 船在前、海鳥在後：位置、俯仰、大小。
    private var boatPlaces: [SIMD4<Float>] = []
    private var print: (any MTLTexture)?, canvas: (any MTLTexture)?

    init(context: GPUContext) {
        self.context = context
        bake = UkiyoBake(context: context)
        mesh = UkiyoMesh(device: context.device)
        hornRing = GPURing(device: context.device, label: "ukiyo horns")
        dropRing = GPURing(device: context.device, label: "ukiyo drops")
        boatRing = GPURing(device: context.device, label: "ukiyo boats")
    }

    var isAtRest: Bool { beat.isAtRest && motion.isAtRest }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        inks = UkiyoInks(settings.palette)
    }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        motion.update(frame: frame, beat: beat, amount: settings.effects.amount)
    }

    func encode(_ pass: GPUPass) {
        // 接近方形的視窗以寬度決定大小，多出來的高度是天空。
        let unit = max(0.01, min(Float(pass.height) / UkiyoSea.height, Float(pass.width) / (UkiyoSea.height * 1.5)))
        let width = Float(pass.width) / unit, height = Float(pass.height) / unit, lift = height - UkiyoSea.height
        motion.width = width
        sea.build(width: width, height: height, motion: motion, drop: (beat.drop.age, beat.drop.strength))
        motion.layDrops(lift: lift)
        layBoats(width: width, lift: lift)
        let quality = pass.isThumbnail || settings.quality == .low ? 0 : settings.quality == .medium ? 1 : 2
        // 低畫質：色版用較低的解析度印，紙紋仍是原尺寸。
        let share: Float = settings.quality == .low && !pass.isThumbnail ? 0.68 : 1
        let paper = makeView(width: width, height: height, unit: unit, lift: lift, quality: quality, thumbnail: pass.isThumbnail)
        var view = paper
        view.frame.z = unit * share
        bake.prepare(pass, view: paper)
        prepareTextures(width: max(1, Int(Float(pass.width) * share)), height: max(1, Int(Float(pass.height) * share)))
        guard let mesh, let print, let canvas, let horns = hornRing.upload(sea.horns), let boats = boatRing.upload(boatPlaces) else {
            pass.encoder()?.endEncoding()
            return
        }
        let drops = dropRing.upload(motion.drops)
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = canvas
        descriptor.colorAttachments[0].resolveTexture = print
        descriptor.colorAttachments[0].loadAction = .dontCare
        descriptor.colorAttachments[0].storeAction = .multisampleResolve
        guard let encoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = "ukiyo print"
        drawPrint(encoder, view: view, mesh: mesh, horns: horns, boats: boats, drops: drops, thumbnail: pass.isThumbnail)
        encoder.endEncoding()

        pass.fullscreen(context.renderPipeline(UkiyoShaders.source, fragment: "ukiyo_paper_fragment"), label: "ukiyo paper") { encoder in
            encoder.setUniforms(paper, index: 0)
            encoder.setFragmentTexture(print, index: 0)
            encoder.setFragmentTexture(bake.paper, index: 1)
        }
    }

    // MARK: - 印色

    private func pipeline(_ vertex: String, _ fragment: String) -> (any MTLRenderPipelineState)? {
        context.renderPipeline(UkiyoShaders.source, vertex: vertex, fragment: fragment, blend: .premultiplied, samples: 4)
    }

    private func drawPrint(_ encoder: any MTLRenderCommandEncoder, view: UkiyoView, mesh: UkiyoMesh, horns: any MTLBuffer, boats: any MTLBuffer,
                           drops: (any MTLBuffer)?, thumbnail: Bool) {
        // 爆點才用到的 pipeline 也在第一次繪製就建立。
        guard let backdrop = pipeline("fullscreen_vertex", "ukiyo_backdrop_fragment"), let wave = pipeline("ukiyo_horn_vertex", "ukiyo_horn_fragment"),
              let stroke = pipeline("ukiyo_stroke_vertex", "ukiyo_stroke_fragment"), let dot = pipeline("ukiyo_dot_vertex", "ukiyo_dot_fragment"),
              let foam = pipeline("fullscreen_vertex", "ukiyo_foam_fragment") else { return }
        encoder.setUniforms(view, index: 0)
        encoder.setRenderPipelineState(backdrop)
        encoder.setFragmentTexture(bake.title, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        encoder.setVertexBuffer(mesh.vertices, offset: 0, index: 1)
        encoder.setVertexBuffer(horns, offset: 0, index: 2)
        encoder.setVertexBuffer(mesh.fingers, offset: 0, index: 3)
        encoder.setVertexBuffer(mesh.strokes, offset: 0, index: 4)
        encoder.setVertexBuffer(boats, offset: 0, index: 5)
        func waves(_ range: Range<Int>, _ part: Range<Int>) {
            guard !range.isEmpty else { return }
            encoder.setRenderPipelineState(wave)
            encoder.drawPrimitives(type: .triangle, vertexStart: part.lowerBound, vertexCount: part.count, instanceCount: range.count, baseInstance: range.lowerBound)
        }
        func figures(_ count: Int, from first: Int, places: Range<Int>) {
            encoder.setRenderPipelineState(stroke)
            encoder.setVertexBufferOffset(first * MemoryLayout<UkiyoStroke>.stride, index: 4)
            encoder.setVertexBufferOffset(places.lowerBound * MemoryLayout<SIMD4<Float>>.stride, index: 5)
            encoder.setUniforms(Int32(count), index: 6, fragment: false)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 26, instanceCount: count * places.count)
        }
        if !thumbnail { figures(mesh.gullStrokes, from: mesh.boatStrokes, places: motion.boats.count..<boatPlaces.count) }
        let swell = thumbnail ? mesh.thumbnail : mesh.swell, ranges = sea.ranges, end = ranges[3].upperBound
        waves(ranges[0].lowerBound..<ranges[UkiyoSea.main].upperBound, swell)
        waves(end..<sea.horns.count, mesh.great)
        figures(mesh.boatStrokes, from: 0, places: 0..<motion.boats.count)
        waves(ranges[3], swell)
        if let drops, !motion.drops.isEmpty {
            encoder.setRenderPipelineState(dot)
            encoder.setVertexBuffer(drops, offset: 0, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: motion.drops.count)
        }
        if beat.drop.strength > 0, beat.drop.age > 1.0 {
            encoder.setRenderPipelineState(foam)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
    }

    // MARK: - 每幀

    private func layBoats(width: Float, lift: Float) {
        boatPlaces.removeAll(keepingCapacity: true)
        let age = beat.drop.age, ride = beat.drop.strength > 0 ? UkiyoSea.smooth(0.12, 0.6, age) * (1 - UkiyoSea.smooth(1.3, 1.75, age)) : 0
        var i = 0
        while i < motion.boats.count {
            let place = UkiyoMotion.boats[i], boat = motion.boats[i]
            // 最左邊的船被巨浪捲上去，船頭朝天；其餘的滑進浪谷。
            let climb = i == 0 ? ride : 0
            boatPlaces.append(SIMD4(place.x * width - 5 * climb, place.y - boat.lift + lift - 10 * climb, boat.pitch - 0.5 * climb, place.scale))
            i += 1
        }
        // 三隻千鳥：盤旋的弧線在靜止時收回原點，巨浪立起來時往右上避開。
        i = 0
        while i < 3 {
            let n = Float(i), life = motion.life, scatter = ride * (20 + 9 * n)
            let sway = SIMD2(beat.wave(0.43 - 0.05 * Double(i), Double(i) * 1.7) * 11, beat.wave(0.71, Double(i) * 2.3) * 3.4) * life
            boatPlaces.append(SIMD4(width * 0.17 + n * 14 + sway.x + scatter * 9, 58 + 7 * abs(n - 1) + n * 2 + lift * 0.8 + sway.y - scatter * 0.9, 0.08 * n - 0.1, 0.95 - 0.13 * n))
            i += 1
        }
    }

    private func makeView(width: Float, height: Float, unit: Float, lift: Float, quality: Int, thumbnail: Bool) -> UkiyoView {
        let drop = beat.drop, storm = drop.strength > 0 ? 0.75 * UkiyoSea.smooth(0, 0.35, drop.age) * (1 - UkiyoSea.smooth(1.5, 2.35, drop.age)) : 0
        let line = motion.life > 0 ? Float((beat.time * 12).rounded(.down).truncatingRemainder(dividingBy: 720)) : 0
        func ink(_ c: SIMD3<Float>) -> SIMD4<Float> { SIMD4(c, 1) }
        return UkiyoView(
            frame: SIMD4(width, height, unit, Float(quality)),
            sea: SIMD4(98 + lift + 13 * motion.draw, line, motion.life, beat.snap),
            mood: SIMD4(motion.draw, settings.effects.amount, max(motion.draw * 0.8, storm), min(0.6, 0.8 / unit)),
            drop: SIMD4(drop.age, drop.strength, drop.seed, thumbnail ? 1 : 0),
            paper: ink(inks.paper), key: ink(inks.key), deep: ink(inks.deep), mid: ink(inks.mid), pale: ink(inks.pale),
            earth: ink(inks.earth), accent: ink(inks.accent), foam: ink(inks.foam), skyTop: ink(inks.skyTop), skyLow: ink(inks.skyLow))
    }

    private func prepareTextures(width: Int, height: Int) {
        guard print?.width != width || print?.height != height else { return }
        print = context.texture(width: width, height: height, format: .bgra8Unorm, label: "ukiyo print")
        canvas = context.texture(width: width, height: height, format: .bgra8Unorm, samples: 4, label: "ukiyo canvas")
    }
}
