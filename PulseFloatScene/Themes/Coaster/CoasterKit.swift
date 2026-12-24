import Metal
import simd

/// 同一組場景 pipeline：主畫面（4× MSAA）與倒影（單一取樣）各一份。
struct CoasterStage {
    let rails, beams, solids, bulbs, fireworks, snares: any MTLRenderPipelineState
}

/// 樂園的 pipeline、深度狀態與固定的幾何；每個 `GPUContext` 只建立一次，縮圖與主視窗共用。
@MainActor
final class CoasterKit {
    static let format = MTLPixelFormat.rgba16Float
    static let depth = MTLPixelFormat.depth32Float
    static let samples = 4
    static let dropCount = 1500

    let scene, mirror: CoasterStage
    let backdrop, motion, bright, finish, spray: any MTLRenderPipelineState
    let solid, veil, ignore: any MTLDepthStencilState
    let path, beams, bulbs, mesh, drops: any MTLBuffer
    /// 快取以 context 的位址為鍵：留住它，位址才不會被另一個 context 重複使用。
    private let context: GPUContext

    private static var cache: [ObjectIdentifier: CoasterKit] = [:]

    static func shared(_ context: GPUContext) -> CoasterKit? {
        let key = ObjectIdentifier(context)
        if let hit = cache[key] { return hit }
        let made = CoasterKit(context)
        cache[key] = made
        return made
    }

    private init?(_ context: GPUContext) {
        let device = context.device
        func pipeline(_ vertex: String, _ fragment: String, samples: Int) -> (any MTLRenderPipelineState)? {
            context.renderPipeline(CoasterShaders.source, vertex: vertex, fragment: fragment, format: Self.format, blend: .premultiplied,
                                   samples: samples, depth: Self.depth)
        }
        func stage(_ samples: Int) -> CoasterStage? {
            guard let rails = pipeline("coaster_rail_vertex", "coaster_tube_fragment", samples: samples),
                  let beams = pipeline("coaster_beam_vertex", "coaster_tube_fragment", samples: samples),
                  let solids = pipeline("coaster_solid_vertex", "coaster_solid_fragment", samples: samples),
                  let bulbs = pipeline("coaster_bulb_vertex", "coaster_bulb_fragment", samples: samples),
                  let fireworks = pipeline("coaster_firework_vertex", "coaster_spark_fragment", samples: samples),
                  let snares = pipeline("coaster_snare_vertex", "coaster_spark_fragment", samples: samples) else { return nil }
            return CoasterStage(rails: rails, beams: beams, solids: solids, bulbs: bulbs, fireworks: fireworks, snares: snares)
        }
        // 反向深度：越近值越大。
        func state(_ compare: MTLCompareFunction, write: Bool) -> (any MTLDepthStencilState)? {
            let descriptor = MTLDepthStencilDescriptor()
            descriptor.depthCompareFunction = compare
            descriptor.isDepthWriteEnabled = write
            return device.makeDepthStencilState(descriptor: descriptor)
        }
        func buffer<T: BitwiseCopyable>(_ values: [T], _ label: String) -> (any MTLBuffer)? {
            let made = values.withUnsafeBytes { raw in raw.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: raw.count, options: .storageModeShared) } }
            made?.label = label
            return made
        }
        let track = CoasterTrack.shared, park = CoasterPark.shared
        var points: [SIMD4<Float>] = []
        for frame in track.frames { points += [SIMD4(frame.position, 0), SIMD4(frame.right, 0), SIMD4(frame.up, 0)] }
        guard let scene = stage(Self.samples), let mirror = stage(1),
              let backdrop = pipeline("fullscreen_vertex", "coaster_backdrop_fragment", samples: Self.samples),
              let spray = pipeline("coaster_spray_vertex", "coaster_spark_fragment", samples: Self.samples),
              let motion = context.renderPipeline(CoasterShaders.source, fragment: "coaster_motion_fragment", format: Self.format),
              let bright = context.renderPipeline(CoasterShaders.source, fragment: "coaster_bright_fragment", format: Self.format),
              let finish = context.renderPipeline(CoasterShaders.source, fragment: "coaster_finish_fragment"),
              let solid = state(.greaterEqual, write: true), let veil = state(.greaterEqual, write: false), let ignore = state(.always, write: false),
              let path = buffer(points, "coaster path"), let beams = buffer(park.beams, "coaster beams"), let bulbs = buffer(park.bulbs, "coaster bulbs"),
              let mesh = buffer(CoasterMesh.shared.vertices, "coaster mesh"), let drops = buffer(Self.spray(track), "coaster spray") else { return nil }
        self.context = context
        self.scene = scene
        self.mirror = mirror
        self.backdrop = backdrop
        self.motion = motion
        self.bright = bright
        self.finish = finish
        self.spray = spray
        self.solid = solid
        self.veil = veil
        self.ignore = ignore
        self.path = path
        self.beams = beams
        self.bulbs = bulbs
        self.mesh = mesh
        self.drops = drops
    }

    /// 車貼著水面甩尾時由車頭兩側噴出的水珠：位置與噴出的時刻、初速與壽命。
    private static func spray(_ track: CoasterTrack) -> [SIMD4<Float>] {
        var list: [SIMD4<Float>] = []
        for i in 0..<dropCount {
            func random(_ salt: Float) -> Float {
                let v = sin(Float(i) * 12.9898 + salt * 78.233) * 43_758.547
                return v - v.rounded(.down)
            }
            let age = 1.44 + 0.50 * (Float(i) + random(1)) / Float(dropCount), side: Float = i % 2 == 0 ? -1 : 1
            let f = track.at(CoasterRide.distance(age, track) + (i % 3 == 0 ? 0.35 : 0.9 + 0.8 * random(7)))
            let speed = (CoasterRide.distance(age + 0.01, track) - CoasterRide.distance(age - 0.01, track)) / 0.02
            let flat = simd_normalize(simd_cross(f.forward, SIMD3(0, 1, 0)))
            let place = SIMD3(f.position.x, 0.04, f.position.z) + flat * side * (0.16 + 0.16 * random(2))
            // 三分之二跟著車往前飛（坐在車上看得到），其餘留在後面成為尾波。
            let follow: Float = i % 3 == 0 ? 0.12 + 0.2 * random(3) : 0.72 + 0.3 * random(3)
            let push = f.forward * speed * follow + flat * side * (0.8 + 3.0 * random(4)) + SIMD3(0, 1.6 + 2.8 * random(5), 0)
            list += [SIMD4(place, age), SIMD4(push, 0.28 + 0.16 * random(6))]
        }
        return list
    }
}
