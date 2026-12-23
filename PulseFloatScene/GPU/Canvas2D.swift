import Foundation
import Metal
import PulseFloatCore
import simd

/// GPU 向量畫布：以 SDF 畫抗鋸齒的圓角矩形、圓、圓弧、線、四邊形、文字、圖片與漸層網格，
/// 每個圖形可以帶「光暈」強度，結束時一次算出真正的 bloom。
///
/// - 座標為 pt、y 向下、原點左上；角度為弧度，從 +x 往 +y（畫面上順時針）。
/// - 顏色是 sRGB 編碼的直 alpha（`SIMD4(r, g, b, a)`，RGB 可以略大於 1 表示過曝）。
/// - 依呼叫順序由後往前疊。`additive` 0...1：1 是純加法光（不遮住背後，淺色桌布上會消失），0 是一般覆蓋。
/// - `glow` 0...約 3：這個圖形送進 bloom 的亮度倍率；0 不發光，但仍會遮住背後的光。
/// - 用法：`begin(pass)` → 畫 → `end(pass, …)`。圖形總數通常在 5,000 以內。只在主執行緒使用。
@MainActor
public final class Canvas2D {
    private struct Item: BitwiseCopyable {
        var a: SIMD4<Float>
        var b: SIMD4<Float>
        var c0: SIMD4<Float>
        var c1: SIMD4<Float>
        var params: SIMD4<Float>
        /// kind、additive、glow、保留
        var misc: SIMD4<Float>
    }

    /// 漸層網格的頂點。
    public struct MeshVertex: BitwiseCopyable, Sendable {
        var positionGlow: SIMD4<Float>
        var color: SIMD4<Float>

        /// position：pt；color：直 alpha；glow、additive 同畫布說明。
        public init(_ position: SIMD2<Float>, color: SIMD4<Float>, glow: Float = 0, additive: Float = 0) {
            positionGlow = SIMD4(position.x, position.y, glow, additive)
            self.color = color
        }
    }

    private enum Command {
        case items(start: Int, count: Int)
        case mesh(start: Int, count: Int)
    }

    private struct Uniforms: BitwiseCopyable {
        var view: SIMD4<Float>
    }

    public enum Align: Sendable { case left, center, right }
    public enum Weight: Sendable { case light, regular, bold }

    private let context: GPUContext
    private let atlas: TextAtlas
    private let glow: GlowPass
    private let itemRing: GPURing
    private let meshRing: GPURing
    private var items: [Item] = []
    private var vertices: [MeshVertex] = []
    private var commands: [Command] = []
    private var images: [(any MTLTexture)?] = [nil, nil]
    private var scale: Float = 2
    private var hasGlow = false
    private var msaa: (any MTLTexture)?
    private var glowSource: (any MTLTexture)?

    /// 目前這一幀的 pt 尺寸（`begin` 之後有效）。
    public private(set) var size = SIMD2<Float>(1, 1)
    /// 4× MSAA（只影響網格邊緣；SDF 圖形本身已抗鋸齒）。低畫質時關閉。
    public var multisampled = true

    public init(context: GPUContext) {
        self.context = context
        atlas = TextAtlas(context: context)
        glow = GlowPass(context: context)
        itemRing = GPURing(device: context.device, label: "canvas items")
        meshRing = GPURing(device: context.device, label: "canvas mesh")
        items.reserveCapacity(4096)
    }

    /// 開始新的一幀，清掉上一幀的圖形。
    public func begin(_ pass: GPUPass) {
        items.removeAll(keepingCapacity: true)
        vertices.removeAll(keepingCapacity: true)
        commands.removeAll(keepingCapacity: true)
        images = [nil, nil]
        hasGlow = false
        scale = pass.scale
        size = pass.size
        atlas.beginFrame()
    }

    // MARK: - 圖形

    /// 圓角矩形；endColor 有值時沿 gradient（預設由上到下）漸層。
    public func rect(x: Float, y: Float, width: Float, height: Float, radius: Float = 0, color: SIMD4<Float>, endColor: SIMD4<Float>? = nil,
                     gradientFrom: SIMD2<Float>? = nil, gradientTo: SIMD2<Float>? = nil, glow: Float = 0, additive: Float = 0) {
        guard width > 0, height > 0 else { return }
        let g0 = gradientFrom ?? SIMD2(x, y), g1 = gradientTo ?? SIMD2(x, y + height)
        push(kind: 0, a: SIMD4(x, y, width, height), b: SIMD4(g0.x, g0.y, g1.x, g1.y), c0: color, c1: endColor ?? color,
             params: SIMD4(min(radius, min(width, height) / 2), 0, 0, 0), glow: glow, additive: additive)
    }

    /// 空心圓角矩形（線條在邊界內側）。
    public func strokeRect(x: Float, y: Float, width: Float, height: Float, radius: Float = 0, lineWidth: Float, color: SIMD4<Float>,
                           glow: Float = 0, additive: Float = 0) {
        guard width > 0, height > 0, lineWidth > 0 else { return }
        push(kind: 0, a: SIMD4(x, y, width, height), b: SIMD4(x, y, x, y), c0: color, c1: color,
             params: SIMD4(min(radius, min(width, height) / 2), lineWidth, 0, 0), glow: glow, additive: additive)
    }

    /// 圓；edgeColor 有值時由中心往外漸層。softness（pt）讓邊緣變柔。
    public func circle(center: SIMD2<Float>, radius: Float, color: SIMD4<Float>, edgeColor: SIMD4<Float>? = nil, softness: Float = 0,
                       glow: Float = 0, additive: Float = 0) {
        guard radius > 0 else { return }
        push(kind: 1, a: SIMD4(center.x, center.y, radius, radius), b: .zero, c0: color, c1: edgeColor ?? color,
             params: SIMD4(softness, 0, 0, 0), glow: glow, additive: additive)
    }

    /// 高斯光斑：中心最亮、往 radius 平滑降到 0。
    public func blob(center: SIMD2<Float>, radius: Float, color: SIMD4<Float>, glow: Float = 0, additive: Float = 0) {
        guard radius > 0 else { return }
        push(kind: 7, a: SIMD4(center.x, center.y, radius, radius), b: .zero, c0: color, c1: color, params: .zero, glow: glow, additive: additive)
    }

    /// 圓弧或整圈（start 到 end，圓頭）；顏色沿弧長從 color 漸變到 endColor。radius 是線條中心的半徑。
    public func arc(center: SIMD2<Float>, radius: Float, width: Float, start: Float = 0, end: Float = 2 * .pi, color: SIMD4<Float>,
                    endColor: SIMD4<Float>? = nil, glow: Float = 0, additive: Float = 0) {
        guard radius > 0, width > 0, end > start else { return }
        push(kind: 2, a: SIMD4(center.x, center.y, radius, width), b: .zero, c0: color, c1: endColor ?? color,
             params: SIMD4(start, min(end, start + 2 * .pi), 0, 0), glow: glow, additive: additive)
    }

    /// 橢圓環（長短半徑、旋轉角、線寬）。只畫參數角 start...end 的部分；顏色沿角度漸變。
    public func ellipseArc(center: SIMD2<Float>, radii: SIMD2<Float>, rotation: Float = 0, width: Float, start: Float = 0, end: Float = 2 * .pi,
                           color: SIMD4<Float>, endColor: SIMD4<Float>? = nil, glow: Float = 0, additive: Float = 0) {
        guard radii.x > 0, radii.y > 0, width > 0, end > start else { return }
        push(kind: 8, a: SIMD4(center.x, center.y, radii.x, radii.y), b: SIMD4(cos(rotation), sin(rotation), width, 0),
             c0: color, c1: endColor ?? color, params: SIMD4(start, min(end, start + 2 * .pi), 0, 0), glow: glow, additive: additive)
    }

    /// 圓頭線段；寬度與顏色都可以沿長度漸變。
    public func line(from: SIMD2<Float>, to: SIMD2<Float>, width: Float, endWidth: Float? = nil, color: SIMD4<Float>, endColor: SIMD4<Float>? = nil,
                     glow: Float = 0, additive: Float = 0) {
        let last = endWidth ?? width
        guard max(width, last) > 0 else { return }
        push(kind: 3, a: SIMD4(from.x, from.y, to.x, to.y), b: .zero, c0: color, c1: endColor ?? color,
             params: SIMD4(max(0, width) / 2, max(0, last) / 2, 0, 0), glow: glow, additive: additive)
    }

    /// 凸四邊形（依序環繞）；顏色從 p0–p1 邊漸變到 p3–p2 邊。
    public func quad(_ p0: SIMD2<Float>, _ p1: SIMD2<Float>, _ p2: SIMD2<Float>, _ p3: SIMD2<Float>, color: SIMD4<Float>,
                     endColor: SIMD4<Float>? = nil, glow: Float = 0, additive: Float = 0) {
        push(kind: 4, a: SIMD4(p0.x, p0.y, p1.x, p1.y), b: SIMD4(p2.x, p2.y, p3.x, p3.y), c0: color, c1: endColor ?? color,
             params: .zero, glow: glow, additive: additive)
    }

    /// 三角形網格（每三個頂點一個三角形），顏色在頂點間內插；適合大面積漸層填色、曲線下方的面。
    public func mesh(_ triangles: [MeshVertex]) {
        let count = triangles.count - triangles.count % 3
        guard count > 0 else { return }
        let start = vertices.count
        vertices.append(contentsOf: count == triangles.count ? triangles[...] : triangles[..<count])
        var index = start
        while index < vertices.count && !hasGlow {
            if vertices[index].positionGlow.z > 0 { hasGlow = true }
            index += 1
        }
        if case let .mesh(from, previous)? = commands.last {
            commands[commands.count - 1] = .mesh(start: from, count: previous + count)
        } else {
            commands.append(.mesh(start: start, count: count))
        }
    }

    /// 兩條折線之間的帶狀填色（top[i] 與 bottom[i] 同 x 順序），上緣 topColor、下緣 bottomColor。
    public func band(top: [SIMD2<Float>], bottom: [SIMD2<Float>], topColor: (Int) -> SIMD4<Float>, bottomColor: (Int) -> SIMD4<Float>,
                     glow: Float = 0, additive: Float = 0) {
        let count = min(top.count, bottom.count)
        guard count > 1 else { return }
        var made: [MeshVertex] = []
        made.reserveCapacity((count - 1) * 6)
        var t0 = topColor(0), b0 = bottomColor(0)
        var i = 0
        while i < count - 1 {
            let t1 = topColor(i + 1), b1 = bottomColor(i + 1)
            let a = MeshVertex(top[i], color: t0, glow: glow, additive: additive)
            let b = MeshVertex(top[i + 1], color: t1, glow: glow, additive: additive)
            let c = MeshVertex(bottom[i + 1], color: b1, glow: glow, additive: additive)
            let d = MeshVertex(bottom[i], color: b0, glow: glow, additive: additive)
            made.append(a); made.append(b); made.append(c)
            made.append(a); made.append(c); made.append(d)
            t0 = t1; b0 = b1
            i += 1
        }
        mesh(made)
    }

    /// 圖片（premultiplied 貼圖）；cornerRadius 為邊長一半就是圓形。一幀最多使用兩張不同的貼圖。
    public func image(_ texture: any MTLTexture, x: Float, y: Float, width: Float, height: Float, cornerRadius: Float = 0, alpha: Float = 1,
                      glow: Float = 0) {
        guard width > 0, height > 0, alpha > 0 else { return }
        let slot: Int
        if images[0] == nil || images[0] === texture { slot = 0 } else if images[1] == nil || images[1] === texture { slot = 1 } else { return }
        images[slot] = texture
        push(kind: 6, a: SIMD4(x, y, width, height), b: SIMD4(Float(slot), 0, 0, 0), c0: SIMD4(1, 1, 1, alpha), c1: SIMD4(1, 1, 1, alpha),
             params: SIMD4(min(cornerRadius, min(width, height) / 2), 0, 0, 0), glow: glow, additive: 0)
    }

    /// 一行文字，(x, y) 是基線上的對齊點。halo 有值時先畫外框，讓字在任何桌布上都讀得到。回傳寬度（pt）。
    @discardableResult
    public func text(_ string: String, x: Float, y: Float, size fontSize: Float, mono: Bool = true, weight: Weight = .regular,
                     color: SIMD4<Float>, align: Align = .left, halo: SIMD4<Float>? = nil, tracking: Float = 0, glow: Float = 0) -> Float {
        guard !string.isEmpty, fontSize > 0, color.w > 0.002 else { return 0 }
        let font = Self.font(size: fontSize, mono: mono, weight: weight)
        let (parts, glyphs, width) = layOut(string, font: font, tracking: tracking)
        let origin: Float = switch align {
        case .left: x
        case .center: x - width / 2
        case .right: x - width
        }
        if let halo, halo.w > 0.002 {
            var pen = origin
            var index = 0
            while index < parts.count {
                if let outline = atlas.glyph(parts[index], font: font, halo: true, scale: scale) { push(glyph: outline, pen: pen, y: y, color: halo, glow: 0) }
                pen += glyphs[index].advance + tracking
                index += 1
            }
        }
        var pen = origin
        var index = 0
        while index < parts.count {
            push(glyph: glyphs[index], pen: pen, y: y, color: color, glow: glow)
            pen += glyphs[index].advance + tracking
            index += 1
        }
        return width
    }

    /// 一行文字的寬度（pt），參數同 `text`；`begin` 之後才能呼叫。
    public func measure(_ string: String, size fontSize: Float, mono: Bool = true, weight: Weight = .regular, tracking: Float = 0) -> Float {
        guard !string.isEmpty, fontSize > 0 else { return 0 }
        return layOut(string, font: Self.font(size: fontSize, mono: mono, weight: weight), tracking: tracking).width
    }

    private static func font(size: Float, mono: Bool, weight: Weight) -> TextAtlas.Font {
        let fontWeight: TextAtlas.Font.Weight = switch weight {
        case .light: .light
        case .regular: .regular
        case .bold: .bold
        }
        return TextAtlas.Font(size: size, mono: mono, weight: fontWeight)
    }

    private func layOut(_ string: String, font: TextAtlas.Font, tracking: Float) -> (parts: [String], glyphs: [TextAtlas.Glyph], width: Float) {
        // 等寬字或有字距時逐字排；其他整行一次，保留字距調整。
        let parts = font.mono || tracking != 0 ? string.map(String.init) : [string]
        var glyphs: [TextAtlas.Glyph] = []
        glyphs.reserveCapacity(parts.count)
        var width: Float = 0
        for part in parts {
            let glyph = atlas.glyph(part, font: font, halo: false, scale: scale) ?? TextAtlas.Glyph()
            glyphs.append(glyph)
            width += glyph.advance + tracking
        }
        return (parts, glyphs, width - tracking)
    }

    private func push(glyph: TextAtlas.Glyph, pen: Float, y: Float, color: SIMD4<Float>, glow: Float) {
        guard glyph.size.x > 0 else { return }
        // 對齊像素，小字才不會糊。
        let left = ((pen + glyph.origin.x) * scale).rounded() / scale
        let top = ((y + glyph.origin.y) * scale).rounded() / scale
        push(kind: 5, a: SIMD4(left, top, glyph.size.x, glyph.size.y), b: glyph.uv, c0: color, c1: color, params: .zero, glow: glow, additive: 0)
    }

    private func push(kind: Float, a: SIMD4<Float>, b: SIMD4<Float>, c0: SIMD4<Float>, c1: SIMD4<Float>, params: SIMD4<Float>,
                      glow: Float, additive: Float) {
        guard c0.w > 0 || c1.w > 0 else { return }
        if glow > 0 { hasGlow = true }
        items.append(Item(a: a, b: b, c0: c0, c1: c1, params: params, misc: SIMD4(kind, additive, glow, 0)))
        if case let .items(start, count)? = commands.last {
            commands[commands.count - 1] = .items(start: start, count: count + 1)
        } else {
            commands.append(.items(start: items.count - 1, count: 1))
        }
    }

    // MARK: - 輸出

    /// 畫到 target（預設 `pass.target`）並疊上光暈。
    /// - Parameters:
    ///   - clear: false 時疊在 target 現有內容上（自動改用單取樣）。
    ///   - bloom: 光暈強度，0 不算光暈。
    ///   - haze: 光暈自帶的 alpha（見 `GlowPass.composite`）。
    ///   - spread: 光暈寬度 0...1。
    ///   - edge: 光暈在視窗邊緣內側幾 pt 內淡出（見 `GlowPass.composite`）。
    public func end(_ pass: GPUPass, to texture: (any MTLTexture)? = nil, clear: Bool = true, bloom: Float = 1, haze: Float = 0.45, spread: Float = 0.6,
                    edge: Float = 0) {
        let target = texture ?? pass.target
        let samples = multisampled && clear && !vertices.isEmpty ? 4 : 1
        let descriptor = MTLRenderPassDescriptor()
        if samples > 1, let msaa = multisampleTexture(for: target) {
            descriptor.colorAttachments[0].texture = msaa
            descriptor.colorAttachments[0].resolveTexture = target
            descriptor.colorAttachments[0].storeAction = .multisampleResolve
        } else {
            descriptor.colorAttachments[0].texture = target
            descriptor.colorAttachments[0].storeAction = .store
        }
        descriptor.colorAttachments[0].loadAction = clear ? .clear : .load
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        let actualSamples = descriptor.colorAttachments[0].resolveTexture == nil ? 1 : samples
        guard let encoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        encoder.label = "canvas"
        let itemBuffer = itemRing.upload(items), meshBuffer = meshRing.upload(vertices)
        encode(encoder, itemBuffer: itemBuffer, meshBuffer: meshBuffer, format: target.pixelFormat, samples: actualSamples, glowing: false)
        encoder.endEncoding()

        guard bloom > 0, hasGlow, let source = glowTexture(for: target) else { return }
        let glowDescriptor = MTLRenderPassDescriptor()
        glowDescriptor.colorAttachments[0].texture = source
        glowDescriptor.colorAttachments[0].loadAction = .clear
        glowDescriptor.colorAttachments[0].storeAction = .store
        glowDescriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        guard let glowEncoder = pass.commandBuffer.makeRenderCommandEncoder(descriptor: glowDescriptor) else { return }
        glowEncoder.label = "canvas glow source"
        encode(glowEncoder, itemBuffer: itemBuffer, meshBuffer: meshBuffer, format: source.pixelFormat, samples: 1, glowing: true)
        glowEncoder.endEncoding()
        guard let result = glow.blur(source, commandBuffer: pass.commandBuffer, levels: pass.isThumbnail ? 3 : 5, spread: spread) else { return }
        glow.composite(result, over: target, commandBuffer: pass.commandBuffer, intensity: bloom, haze: haze, edge: edge, scale: scale)
    }

    private func encode(_ encoder: any MTLRenderCommandEncoder, itemBuffer: (any MTLBuffer)?, meshBuffer: (any MTLBuffer)?,
                        format: MTLPixelFormat, samples: Int, glowing: Bool) {
        let suffix = glowing ? "_glow" : ""
        let uniforms = Uniforms(view: SIMD4(size.x, size.y, glowing ? scale / 2 : scale, 0))
        encoder.setUniforms(uniforms, index: 1)
        encoder.setFragmentTexture(atlas.texture, index: 0)
        // 沒用到的圖片槽也要綁東西：shader 不會取樣，但驗證層要求有貼圖。
        encoder.setFragmentTexture(images[0] ?? atlas.texture, index: 1)
        encoder.setFragmentTexture(images[1] ?? images[0] ?? atlas.texture, index: 2)
        let itemPipeline = context.renderPipeline(Self.source, vertex: "canvas_vertex", fragment: "canvas_fragment" + suffix,
                                                  format: format, blend: .premultiplied, samples: samples)
        let meshPipeline = vertices.isEmpty ? nil : context.renderPipeline(Self.source, vertex: "mesh_vertex", fragment: "mesh_fragment" + suffix,
                                                                          format: format, blend: .premultiplied, samples: samples)
        for command in commands {
            switch command {
            case let .items(start, count):
                guard let itemPipeline, let itemBuffer else { continue }
                encoder.setRenderPipelineState(itemPipeline)
                encoder.setVertexBuffer(itemBuffer, offset: 0, index: 0)
                encoder.setFragmentBuffer(itemBuffer, offset: 0, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count, baseInstance: start)
            case let .mesh(start, count):
                guard let meshPipeline, let meshBuffer else { continue }
                encoder.setRenderPipelineState(meshPipeline)
                encoder.setVertexBuffer(meshBuffer, offset: 0, index: 0)
                encoder.drawPrimitives(type: .triangle, vertexStart: start, vertexCount: count)
            }
        }
    }

    private func multisampleTexture(for target: any MTLTexture) -> (any MTLTexture)? {
        if msaa?.width != target.width || msaa?.height != target.height || msaa?.pixelFormat != target.pixelFormat {
            msaa = context.texture(width: target.width, height: target.height, format: target.pixelFormat, samples: 4, label: "canvas msaa")
        }
        return msaa
    }

    private func glowTexture(for target: any MTLTexture) -> (any MTLTexture)? {
        let width = max(1, target.width / 2), height = max(1, target.height / 2)
        if glowSource?.width != width || glowSource?.height != height {
            glowSource = context.texture(width: width, height: height, format: .rgba16Float, label: "canvas glow source")
        }
        return glowSource
    }

    static let source = GPUShader("""
    struct CanvasItem { float4 a, b, c0, c1, params, misc; };
    struct CanvasUniforms { float4 view; }; // 寬高 pt、每 pt 像素數
    struct CanvasOut {
        float4 position [[position]];
        float2 p;
        uint id [[flat]];
    };

    vertex CanvasOut canvas_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                   const device CanvasItem *items [[buffer(0)]], constant CanvasUniforms &u [[buffer(1)]]) {
        const device CanvasItem &it = items[iid];
        int kind = int(it.misc.x + 0.5);
        float2 corner = float2(vid & 1, vid >> 1);
        float pad = 1.5 / u.view.z;
        float2 p;
        if (kind == 3) {
            float2 a = it.a.xy, b = it.a.zw, d = b - a;
            float len = length(d);
            float2 dir = len > 1e-4 ? d / len : float2(1, 0), n = float2(-dir.y, dir.x);
            float h = max(it.params.x, it.params.y) + pad;
            p = mix(a - dir * h, b + dir * h, corner.x) + n * h * (corner.y * 2 - 1);
        } else {
            float2 lo, hi;
            if (kind == 1 || kind == 7) { float r = it.a.z + pad; lo = it.a.xy - r; hi = it.a.xy + r; }
            else if (kind == 2) { float r = it.a.z + it.a.w * 0.5 + pad; lo = it.a.xy - r; hi = it.a.xy + r; }
            else if (kind == 8) {
                float2 cs = it.b.xy; float2 r = it.a.zw;
                float2 e = float2(length(r * cs), length(r * cs.yx)) + it.b.z * 0.5 + pad;
                lo = it.a.xy - e; hi = it.a.xy + e;
            }
            else if (kind == 4) { lo = min(min(it.a.xy, it.a.zw), min(it.b.xy, it.b.zw)) - pad; hi = max(max(it.a.xy, it.a.zw), max(it.b.xy, it.b.zw)) + pad; }
            else if (kind == 5) { lo = it.a.xy; hi = it.a.xy + it.a.zw; }
            else { lo = it.a.xy - pad; hi = it.a.xy + it.a.zw + pad; }
            p = mix(lo, hi, corner);
        }
        CanvasOut out;
        out.position = float4(p / u.view.xy * float2(2, -2) + float2(-1, 1), 0, 1);
        out.p = p;
        out.id = iid;
        return out;
    }

    inline float4 premix(float4 a, float4 b, float t) { return mix(float4(a.rgb * a.a, a.a), float4(b.rgb * b.a, b.a), t); }

    // premultiplied 顏色與覆蓋率。
    inline float4 canvas_shade(CanvasOut in, const device CanvasItem &it, float scale,
                               texture2d<float> atlas, texture2d<float> image0, texture2d<float> image1) {
        int kind = int(it.misc.x + 0.5);
        float2 p = in.p;
        float d = 0, t = 0, coverage = 1;
        if (kind == 0) {
            float2 half_ = it.a.zw * 0.5;
            d = sdBox(p - it.a.xy - half_, half_, it.params.x);
            if (it.params.y > 0) d = abs(d + it.params.y * 0.5) - it.params.y * 0.5;
            float2 g = it.b.zw - it.b.xy;
            t = saturate(dot(p - it.b.xy, g) / max(dot(g, g), 1e-6));
        } else if (kind == 1) {
            float r = length(p - it.a.xy);
            d = r - it.a.z;
            t = saturate(r / it.a.z);
            if (it.params.x > 0) { coverage = 1 - smoothstep(-it.params.x, 0.0, d); d = -1e3; }
        } else if (kind == 7) {
            float r = saturate(length(p - it.a.xy) / it.a.z);
            coverage = (exp(-4.5 * r * r) - 0.0111) / 0.9889;
            coverage = max(coverage, 0.0);
            d = -1e3;
        } else if (kind == 2 || kind == 8) {
            float2 q = p - it.a.xy;
            float start = it.params.x, span = it.params.y - it.params.x, w;
            float2 r2;
            if (kind == 8) { q = float2(dot(q, it.b.xy), dot(q, float2(-it.b.y, it.b.x))); r2 = it.a.zw; w = it.b.z; }
            else { r2 = it.a.zz; w = it.a.w; }
            float angle = atan2(q.y / r2.y, q.x / r2.x);
            if (kind == 2) { d = abs(length(q) - r2.x) - w * 0.5; }
            else {
                // 橢圓的一階距離近似：隱函數值除以梯度長度。
                float2 k = q / r2; float f = length(k);
                float2 g = q / (r2 * r2) / max(f, 1e-5);
                d = abs((f - 1) / max(length(g), 1e-5)) - w * 0.5;
            }
            float rel = angle - start; rel -= TAU * floor(rel / TAU);
            t = saturate(rel / max(span, 1e-4));
            if (span < TAU - 1e-3 && rel > span) {
                float2 e0 = r2 * float2(cos(start), sin(start)), e1 = r2 * float2(cos(start + span), sin(start + span));
                float d0 = length(q - e0), d1 = length(q - e1);
                d = min(d0, d1) - w * 0.5;
                t = d0 < d1 ? 0 : 1;
            }
        } else if (kind == 3) {
            float2 ba = it.a.zw - it.a.xy, pa = p - it.a.xy;
            t = saturate(dot(pa, ba) / max(dot(ba, ba), 1e-6));
            float r = mix(it.params.x, it.params.y, t);
            d = length(pa - ba * t) - r;
            // 細於一個像素的線改用透明度表現，不會閃爍。
            float px = r * 2 * scale;
            if (px < 1) { d += r - 0.5 / scale; coverage = px; }
        } else if (kind == 4) {
            float2 v[4] = { it.a.xy, it.a.zw, it.b.xy, it.b.zw };
            float dd = dot(p - v[0], p - v[0]), s = 1;
            for (int i = 0, j = 3; i < 4; j = i, i++) {
                float2 e = v[j] - v[i], w = p - v[i];
                float2 b = w - e * saturate(dot(w, e) / max(dot(e, e), 1e-6));
                dd = min(dd, dot(b, b));
                bool3 c = bool3(p.y >= v[i].y, p.y < v[j].y, e.x * w.y > e.y * w.x);
                if (all(c) || all(!c)) s = -s;
            }
            d = s * sqrt(dd);
            float2 m0 = (v[0] + v[1]) * 0.5, g = (v[2] + v[3]) * 0.5 - m0;
            t = saturate(dot(p - m0, g) / max(dot(g, g), 1e-6));
        } else if (kind == 5) {
            float2 uv = mix(it.b.xy, it.b.zw, (p - it.a.xy) / it.a.zw) / float2(atlas.get_width(), atlas.get_height());
            return float4(it.c0.rgb * it.c0.a, it.c0.a) * atlas.sample(linearClamp, uv).r;
        } else {
            float2 half_ = it.a.zw * 0.5;
            d = sdBox(p - it.a.xy - half_, half_, it.params.x);
            float2 uv = (p - it.a.xy) / it.a.zw;
            float4 c = it.b.x < 0.5 ? image0.sample(mipClamp, uv) : image1.sample(mipClamp, uv);
            return c * it.c0.a * saturate(0.5 - d * scale);
        }
        return premix(it.c0, it.c1, t) * coverage * saturate(0.5 - d * scale);
    }

    fragment float4 canvas_fragment(CanvasOut in [[stage_in]], const device CanvasItem *items [[buffer(0)]], constant CanvasUniforms &u [[buffer(1)]],
                                    texture2d<float> atlas [[texture(0)]], texture2d<float> image0 [[texture(1)]], texture2d<float> image1 [[texture(2)]]) {
        const device CanvasItem &it = items[in.id];
        float4 c = canvas_shade(in, it, u.view.z, atlas, image0, image1);
        return float4(c.rgb, c.a * (1 - it.misc.y));
    }
    fragment float4 canvas_fragment_glow(CanvasOut in [[stage_in]], const device CanvasItem *items [[buffer(0)]], constant CanvasUniforms &u [[buffer(1)]],
                                         texture2d<float> atlas [[texture(0)]], texture2d<float> image0 [[texture(1)]], texture2d<float> image1 [[texture(2)]]) {
        const device CanvasItem &it = items[in.id];
        float4 c = canvas_shade(in, it, u.view.z, atlas, image0, image1);
        return float4(c.rgb * it.misc.z, c.a * (1 - it.misc.y));
    }

    struct MeshIn { float4 positionGlow; float4 color; };
    struct MeshOut { float4 position [[position]]; float4 color; float2 glowAdd; };
    vertex MeshOut mesh_vertex(uint vid [[vertex_id]], const device MeshIn *v [[buffer(0)]], constant CanvasUniforms &u [[buffer(1)]]) {
        MeshOut out;
        out.position = float4(v[vid].positionGlow.xy / u.view.xy * float2(2, -2) + float2(-1, 1), 0, 1);
        out.color = float4(v[vid].color.rgb * v[vid].color.a, v[vid].color.a);
        out.glowAdd = v[vid].positionGlow.zw;
        return out;
    }
    fragment float4 mesh_fragment(MeshOut in [[stage_in]]) {
        return dither(float4(in.color.rgb, in.color.a * (1 - in.glowAdd.y)), in.position.xy);
    }
    fragment float4 mesh_fragment_glow(MeshOut in [[stage_in]]) {
        return float4(in.color.rgb * in.glowAdd.x, in.color.a * (1 - in.glowAdd.y));
    }
    """)
}
