import Metal
import PulseFloatCore
import simd

/// 「極簡點陣」：一塊真的 LED 點陣板，每顆燈是一個小透鏡。沒有框，也沒有多餘的裝飾；
/// 爆點時整面牆拆成小板飛起來，見 `LedShow`。
@MainActor
final class LedTheme: GPUTheme {
    /// 與 MSL 的 `LedU` 逐位元相同。
    private struct Uniforms: BitwiseCopyable {
        var view, grid, cells, look, sun, deep: SIMD4<Float>
        var color0, color1, color2, color3, color4: SIMD4<Float>
    }

    private let context: GPUContext
    private let glow: GlowPass
    private let lampRing, tileRing, itemRing: GPURing
    private var spill, scene, bright: (any MTLTexture)?
    private var beat = BeatField()
    private var panel = LedPanel()
    private var show = LedShow()
    private var touch = LedTouch()
    private var pointer = PointerField()
    private var settings = SceneSettings()
    private var palette = VividPalette(.aurora)
    /// 還沒畫過、不知道尺寸之前先用常見視窗（402×155 pt）的格數前進狀態。
    private var layout = LedLayout(width: 804, height: 310, scale: 2)
    private var scale: Float = 2
    /// 那盞燈離開原位多少：沒有聲音時走回固定的地方，靜止的畫面才每次都一樣。
    private var wander: Float = 0
    /// 這一幀要畫的東西，由遠到近：種類（0 面板、1 燈）、第幾塊小板、欄、列。
    private var items: [SIMD4<Float>] = []

    init(context: GPUContext) {
        self.context = context
        glow = GlowPass(context: context)
        lampRing = GPURing(device: context.device, label: "led lamps")
        tileRing = GPURing(device: context.device, label: "led tiles")
        itemRing = GPURing(device: context.device, label: "led items")
        panel.resize(columns: layout.columns, rows: layout.rows)
    }

    var isAtRest: Bool { beat.isAtRest && wander == 0 && panel.isSettled && !show.isActive && touch.isStill }

    func apply(_ settings: SceneSettings) {
        self.settings = settings
        palette = VividPalette(settings.palette)
    }

    func setPointer(_ pointer: PointerField) { self.pointer = pointer }

    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        wander = approach(wander, beat.activity, dt: beat.dt, attack: 0.8, release: 0.35, snap: 2e-3)
        panel.update(frame: frame, beat: beat, amount: settings.effects.amount)
        show.update(beat)
        show.arrange(layout, distance: distance)
        show.paint(&panel, amount: settings.effects.amount)
        guard !pointer.isIdle || !touch.isStill else { return }
        touch.update(pointer, layout: layout, scale: scale, dt: beat.dt)
        touch.paint(&panel, strength: show.isActive ? 0.4 : 1)
    }

    private var distance: Float { layout.size.y * 2.7 }

    // MARK: - 繪製

    func encode(_ pass: GPUPass) {
        let wanted = LedLayout(width: pass.width, height: pass.height, scale: pass.scale)
        if wanted != layout {
            layout = wanted
            panel.resize(columns: layout.columns, rows: layout.rows)
            show.arrange(layout, distance: distance)
        }
        scale = pass.scale
        guard prepare(pass), let spill, let scene, let bright else { return }
        listItems()
        guard let lamps = lampRing.upload(panel.lamps), let tiles = tileRing.upload(show.isApart ? show.tiles : [resting]), let list = itemRing.upload(items),
              let pipeline = context.renderPipeline(LedShaders.source, vertex: "led_vertex", fragment: "led_fragment", format: .rgba16Float, blend: .premultiplied) else { return }
        let uniforms = makeUniforms(pass)
        pass.fullscreen(context.renderPipeline(LedShaders.source, fragment: "led_spill_fragment", format: .rgba16Float), to: spill, label: "led spill") { encoder in
            encoder.setUniforms(uniforms, index: 0, vertex: false)
            encoder.setFragmentBuffer(lamps, offset: 0, index: 1)
        }
        if let encoder = pass.encoder(to: scene, label: "led panel") {
            encoder.setRenderPipelineState(pipeline)
            encoder.setUniforms(uniforms, index: 0)
            encoder.setVertexBuffer(lamps, offset: 0, index: 1)
            encoder.setVertexBuffer(tiles, offset: 0, index: 2)
            encoder.setVertexBuffer(list, offset: 0, index: 3)
            encoder.setFragmentTexture(spill, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: items.count)
            encoder.endEncoding()
        }
        pass.fullscreen(context.renderPipeline(LedShaders.source, fragment: "led_bright_fragment", format: .rgba16Float), to: bright, label: "led bright") { encoder in
            encoder.setFragmentTexture(scene, index: 0)
        }
        let light = glow.blur(bright, commandBuffer: pass.commandBuffer, levels: settings.quality == .low || pass.isThumbnail ? 3 : 5, spread: 0.55)
        pass.fullscreen(context.renderPipeline(LedShaders.source, fragment: "led_finish_fragment"), label: "led finish") { encoder in
            encoder.setUniforms(uniforms, index: 0, vertex: false)
            encoder.setFragmentTexture(scene, index: 0)
            encoder.setFragmentTexture(light, index: 1)
        }
    }

    /// 整面牆平常的姿勢：正對觀眾；視窗被拖動時像掛著的板子一樣微微轉開。
    private var resting: LedTile {
        let yaw = touch.sway.x * 0.10 * show.steady, tilt = touch.sway.y * 0.07 * show.steady
        return LedTile(x: SIMD4(cos(yaw), 0, -sin(yaw), 1), y: SIMD4(sin(yaw) * sin(tilt), cos(tilt), cos(yaw) * sin(tilt), 0),
                       z: SIMD4(sin(yaw) * cos(tilt), -sin(tilt), cos(yaw) * cos(tilt), 0), at: .zero)
    }

    private func listItems() {
        items.removeAll(keepingCapacity: true)
        func lamps(_ tile: Int, _ columns: Range<Int>, _ rows: Range<Int>) {
            var row = rows.lowerBound
            while row < rows.upperBound {
                var column = columns.lowerBound
                while column < columns.upperBound { items.append(SIMD4(1, Float(tile), Float(column), Float(row))); column += 1 }
                row += 1
            }
        }
        guard show.isApart else {
            items.append(.zero)
            return lamps(0, 0..<layout.columns, 0..<layout.rows)
        }
        let grid = layout.tiles, size = LedLayout.tile
        var i = 0
        while i < show.order.count {
            let tile = show.order[i], home = tile % (grid.x * grid.y), left = home % grid.x * size.x, low = home / grid.x * size.y
            i += 1
            guard show.tiles[tile].x.w > 0.004, tile == home || show.away[home] > 0 else { continue }
            items.append(SIMD4(0, Float(tile), Float(left), Float(low)))
            lamps(tile, left..<min(layout.columns, left + size.x), low..<min(layout.rows, low + size.y))
        }
    }

    private func makeUniforms(_ pass: GPUPass) -> Uniforms {
        let size = layout.size, unit = size.y / 155, stops = palette.stops
        // 面板外緣離視窗邊緣留一點，圓角才完整。
        let spare = min((size - SIMD2(Float(layout.columns), Float(layout.rows)) * layout.pitch).min() / 2 - 1, layout.pitch * 0.4)
        let shade = palette.color(at: 0.7)
        return Uniforms(
            view: SIMD4(size.x, size.y, pass.scale, distance),
            grid: SIMD4(layout.origin.x, layout.origin.y, layout.pitch, layout.pitch * (pass.isThumbnail ? 0.45 : 0.415)),
            cells: SIMD4(Float(layout.columns), Float(layout.rows), show.vignette, 0),
            look: SIMD4(show.isApart ? 1 : 0, max(0, spare), pass.isThumbnail ? 2 : min(9 * pass.scale, layout.pitch * 0.7), 0.09 + (0.07 + show.glare) * settings.effects.amount),
            // 光慢慢走過整面牆：每顆圓頂的高光各自朝著它。
            sun: SIMD4((0.18 + 0.36 * wander * beat.wave(0.13, 0.9)) * size.x, (-0.62 + 0.16 * wander * beat.wave(0.19)) * size.y, 95 * unit, 0),
            deep: SIMD4(shade * shade * 0.035 + SIMD3(0.018, 0.020, 0.026), 1),
            color0: stops.0, color1: stops.1, color2: stops.2, color3: stops.3, color4: stops.4)
    }

    private func prepare(_ pass: GPUPass) -> Bool {
        if spill?.width != layout.columns * 2 || spill?.height != layout.rows * 2 {
            spill = context.texture(width: layout.columns * 2, height: layout.rows * 2, label: "led spill")
        }
        if scene?.width != pass.width || scene?.height != pass.height {
            scene = context.texture(width: pass.width, height: pass.height, label: "led scene")
        }
        let divisor = settings.quality == .low ? 4 : 2
        if bright?.width != max(1, pass.width / divisor) || bright?.height != max(1, pass.height / divisor) {
            bright = context.texture(width: max(1, pass.width / divisor), height: max(1, pass.height / divisor), label: "led bright")
        }
        return spill != nil && scene != nil && bright != nil
    }
}
