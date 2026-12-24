import Metal
import PulseFloatCore

/// 像素冒險：真正的像素畫。約 201×78 個邏輯像素由 CPU 畫成索引畫布，shader 疊上四層背景、
/// 以抖動做光影與換關翻牌，再整數倍放大。地形是頻譜，爆點打倒魔王、翻到下一關。
@MainActor
final class PixelTheme: GPUTheme {
    private let context: GPUContext
    private var settings = SceneSettings()
    private var beat = BeatField()
    private(set) var game = PixelGame()
    private let painter = PixelPainter()
    private var colors: [SIMD4<Float>] = []
    private var pointer = PointerField()
    private var touch: PixelTouch?

    /// 每一關 4 層背景；一幀最多畫一關，第一幀才不會停頓。
    private var strips: (any MTLTexture)?
    private var painted: Set<PixelStage> = []
    private lazy var strip = PixelCanvas(width: PixelBackdrop.span, height: PixelBackdrop.height)
    /// 輪流寫入，GPU 還在讀的那一張不會被改到。
    private var canvases: [(any MTLTexture)?] = [nil, nil, nil, nil]
    private var cursor = 0

    init(context: GPUContext) { self.context = context }

    var isAtRest: Bool { beat.isAtRest && game.isStill && touch == nil }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        colors = PixelColors.tables(Palette(settings.palette))
    }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        game.update(beat, values: frame.values, amount: settings.effects.amount)
        react()
    }

    func setPointer(_ pointer: PointerField) { self.pointer = pointer }

    private func react() {
        if touch == nil {
            guard !pointer.isIdle else { return }
            touch = PixelTouch()
        }
        touch?.update(pointer, game: game, painter: painter, dt: beat.dt, inDrop: beat.drop.strength > 0)
        if let earned = touch?.earned, earned > 0 { game.earn(earned) }
        if pointer.isIdle, touch?.isOver(resting: game.camp > 0) == true { touch = nil }
    }

    /// 邏輯像素的大小：高度盡量接近 78 格（縮圖 48 格，角色才看得清楚），放大倍率一定是整數。
    static func grid(width: Int, height: Int, thumbnail: Bool = false) -> (scale: Int, columns: Int, rows: Int) {
        let scale = max(1, Int((Double(height) / (thumbnail ? 48 : 78)).rounded()), (width + 1023) / 1024)
        return (scale, max(1, (width + scale - 1) / scale), max(1, (height + scale - 1) / scale))
    }

    func encode(_ pass: GPUPass) {
        let grid = Self.grid(width: pass.width, height: pass.height, thumbnail: pass.isThumbnail), fine = settings.quality != .low
        game.reach = Float(grid.columns) * (1 - PixelPainter.heroPlace(grid.rows))
        painter.paint(game, beat, width: grid.columns, height: grid.rows, amount: settings.effects.amount, fine: fine, touch: touch)
        bakeStrips()
        guard let strips, let canvas = uploadCanvas(grid.columns, grid.rows), !colors.isEmpty,
              let pipeline = context.renderPipeline(PixelShaders.source, fragment: "pixel_fragment") else {
            pass.encoder(label: "pixel")?.endEncoding()
            return
        }
        let inDrop = beat.drop.strength > 0
        func scroll(_ rate: Double, _ drift: Double = 0) -> Float {
            Float((game.distance * rate + game.clock * drift).truncatingRemainder(dividingBy: Double(PixelBackdrop.span)).rounded(.down))
        }
        let small = pass.isThumbnail
        let uniforms = PixelUniforms(
            view: SIMD4(Float(grid.columns), Float(grid.rows), Float(grid.scale), fine ? 1 : 0),
            frame: SIMD4(Float((grid.columns * grid.scale - pass.width) / 2), Float((grid.rows * grid.scale - pass.height) / 2), small ? 4 : 13, small ? 3 : 10),
            scroll: SIMD4(scroll(0.05, 1.6), scroll(0.14), scroll(0.42), Float(Int(game.clock * 1.5) % 9)),
            stage: SIMD4(Float((inDrop ? game.previous : game.stage).rawValue), Float(game.stage.rawValue),
                         inDrop && beat.drop.age >= PixelDrop.flipStart ? beat.drop.age - PixelDrop.flipStart : -1, game.dusk),
            beam: painter.beam,
            ground: SIMD4(Float(Int(game.distance.rounded(.down)) & 3), 0, 0, 0),
            lights: (painter.lights[0], painter.lights[1], painter.lights[2], painter.lights[3], painter.lights[4], painter.lights[5]))
        pass.fullscreen(pipeline, label: "pixel") { encoder in
            encoder.setUniforms(uniforms, index: 0, vertex: false)
            colors.withUnsafeBytes { raw in
                if let base = raw.baseAddress { encoder.setFragmentBytes(base, length: raw.count, index: 1) }
            }
            encoder.setFragmentTexture(canvas, index: 0)
            encoder.setFragmentTexture(strips, index: 1)
        }
    }

    // MARK: 貼圖

    private func bakeStrips() {
        if strips == nil {
            let descriptor = MTLTextureDescriptor()
            descriptor.textureType = .type2DArray
            descriptor.pixelFormat = .r8Uint
            (descriptor.width, descriptor.height) = (PixelBackdrop.span, PixelBackdrop.height)
            descriptor.arrayLength = PixelStage.allCases.count * PixelBackdrop.layers
            descriptor.usage = .shaderRead
            descriptor.storageMode = context.uploadStorageMode
            strips = context.device.makeTexture(descriptor: descriptor)
            strips?.label = "pixel backdrops"
        }
        guard painted.count < PixelStage.allCases.count, let strips else { return }
        // 現在要用的先畫；兩關都還沒有時（爆點進行中切換過來）一次畫兩關。
        if beat.drop.strength > 0 { bake(game.previous, into: strips) }
        if !bake(game.stage, into: strips), !bake(game.stage.next, into: strips) {
            for stage in PixelStage.allCases where bake(stage, into: strips) { return }
        }
    }

    /// 已經畫過時回傳 false。
    @discardableResult
    private func bake(_ stage: PixelStage, into texture: any MTLTexture) -> Bool {
        guard painted.insert(stage).inserted else { return false }
        for layer in 0..<PixelBackdrop.layers {
            PixelBackdrop.paint(stage, layer: layer, on: strip)
            texture.replace(region: MTLRegionMake2D(0, 0, PixelBackdrop.span, PixelBackdrop.height), mipmapLevel: 0,
                            slice: stage.rawValue * PixelBackdrop.layers + layer, withBytes: strip.pixels,
                            bytesPerRow: PixelBackdrop.span, bytesPerImage: 0)
        }
        return true
    }

    /// 上半是 world、下半是 actors。
    private func uploadCanvas(_ columns: Int, _ rows: Int) -> (any MTLTexture)? {
        cursor = (cursor + 1) % canvases.count
        if canvases[cursor]?.width != columns || canvases[cursor]?.height != rows * 2 {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Uint, width: columns, height: rows * 2, mipmapped: false)
            descriptor.usage = .shaderRead
            descriptor.storageMode = context.uploadStorageMode
            canvases[cursor] = context.device.makeTexture(descriptor: descriptor)
            canvases[cursor]?.label = "pixel canvas"
        }
        guard let texture = canvases[cursor] else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, columns, rows), mipmapLevel: 0, withBytes: painter.world.pixels, bytesPerRow: columns)
        texture.replace(region: MTLRegionMake2D(0, rows, columns, rows), mipmapLevel: 0, withBytes: painter.actors.pixels, bytesPerRow: columns)
        return texture
    }
}

/// 與 MSL 的 `PixelUniforms` 逐位元相同。
struct PixelUniforms: BitwiseCopyable {
    var view, frame, scroll, stage, beam, ground: SIMD4<Float>
    var lights: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
}
