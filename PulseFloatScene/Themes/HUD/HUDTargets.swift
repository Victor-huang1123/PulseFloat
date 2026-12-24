import Metal
import PulseFloatCore

/// 儀表的 pipeline、深度狀態與每個尺寸的貼圖。瀑布先畫進自己的一張（用深度做隱藏線消除），前景玻璃才折射得到它。
@MainActor
final class HUDTargets {
    private static let hdr = MTLPixelFormat.rgba16Float, depth = MTLPixelFormat.depth32Float

    let curtain, ridge, rail, pane, glass, overlay, live, item, brighten, finish: any MTLRenderPipelineState
    let nearest, behind, always: any MTLDepthStencilState
    private(set) var back, scene, bright: (any MTLTexture)?
    private var backDepth, sceneDepth: (any MTLTexture)?
    private let context: GPUContext

    init?(context: GPUContext) {
        func pipeline(_ vertex: String, _ fragment: String, blend: GPUContext.Blend = .premultiplied) -> (any MTLRenderPipelineState)? {
            context.renderPipeline(HUDShaders.source, vertex: vertex, fragment: fragment, format: Self.hdr, blend: blend, depth: Self.depth)
        }
        func state(_ compare: MTLCompareFunction, write: Bool) -> (any MTLDepthStencilState)? {
            let descriptor = MTLDepthStencilDescriptor()
            descriptor.depthCompareFunction = compare
            descriptor.isDepthWriteEnabled = write
            return context.device.makeDepthStencilState(descriptor: descriptor)
        }
        guard let curtain = pipeline("hud_curtain_vertex", "hud_curtain_fragment", blend: .none), let ridge = pipeline("hud_ridge_vertex", "hud_ridge_fragment"),
              let rail = pipeline("hud_rail_vertex", "hud_rail_fragment"), let pane = pipeline("hud_pane_vertex", "hud_pane_fragment"),
              let glass = pipeline("hud_glass_vertex", "hud_glass_fragment"), let overlay = pipeline("fullscreen_vertex", "hud_back_fragment"),
              let live = pipeline("hud_live_vertex", "hud_live_fragment"), let item = pipeline("hud_item_vertex", "hud_item_fragment"),
              let brighten = context.renderPipeline(HUDShaders.source, fragment: "hud_bright_fragment", format: Self.hdr),
              let finish = context.renderPipeline(HUDShaders.source, fragment: "hud_finish_fragment"),
              let nearest = state(.less, write: true), let behind = state(.less, write: false), let always = state(.always, write: false) else { return nil }
        self.context = context
        (self.curtain, self.ridge, self.rail, self.pane, self.glass) = (curtain, ridge, rail, pane, glass)
        (self.overlay, self.live, self.item, self.brighten, self.finish) = (overlay, live, item, brighten, finish)
        (self.nearest, self.behind, self.always) = (nearest, behind, always)
    }

    /// 尺寸或畫質改變時重建；平常只比對大小。
    func prepare(_ pass: GPUPass, quality: RenderQuality) -> Bool {
        if scene?.width != pass.width || scene?.height != pass.height {
            scene = context.texture(width: pass.width, height: pass.height, format: Self.hdr, label: "hud scene")
            sceneDepth = context.texture(width: pass.width, height: pass.height, format: Self.depth, usage: .renderTarget, label: "hud scene depth")
            bright = context.texture(width: max(1, pass.width / 2), height: max(1, pass.height / 2), format: Self.hdr, label: "hud bright")
        }
        let detail: Float = quality == .low ? 0.6 : 1, width = max(1, Int(Float(pass.width) * detail)), height = max(1, Int(Float(pass.height) * detail))
        if back?.width != width || back?.height != height {
            back = context.texture(width: width, height: height, format: Self.hdr, label: "hud waterfall")
            backDepth = context.texture(width: width, height: height, format: Self.depth, usage: .renderTarget, label: "hud waterfall depth")
        }
        return scene != nil && sceneDepth != nil && bright != nil && back != nil && backDepth != nil
    }

    func waterfall(_ pass: GPUPass) -> (any MTLRenderCommandEncoder)? { encoder(pass, back, backDepth, "hud waterfall") }
    func front(_ pass: GPUPass) -> (any MTLRenderCommandEncoder)? { encoder(pass, scene, sceneDepth, "hud front") }

    private func encoder(_ pass: GPUPass, _ color: (any MTLTexture)?, _ depth: (any MTLTexture)?, _ label: String) -> (any MTLRenderCommandEncoder)? {
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = color
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].storeAction = .store
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        descriptor.depthAttachment.texture = depth
        descriptor.depthAttachment.loadAction = .clear
        descriptor.depthAttachment.storeAction = .dontCare
        descriptor.depthAttachment.clearDepth = 1
        let encoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor)
        encoder?.label = label
        return encoder
    }
}
