import PulseFloatCore

/// 板子與鏡頭：把一塊長方形的板子以固定俯角放進視窗。長度以板深（遠近方向）為 1。
struct CymaticsStage {
    /// 俯角的正弦、餘弦與鏡頭距離；MSL 的 `project`／`unproject` 用同一組。
    static let pitch: SIMD2<Float> = [0.80, 0.60]
    static let distance: Float = 4.2
    static let thickness: Float = 0.036

    /// 板寬／板深。
    let aspect: Float
    /// 焦距（px）：離鏡頭 1 的距離上，單位長度有幾個像素。
    let focal: Float
    /// 板子中心（px）。
    let centre: SIMD2<Float>
    /// 畫幾顆沙、一顆的直徑（px）。
    let grains: Int
    let grain: Float
    /// 沙堆高度圖的寬（格）。
    let heapWidth: Int
    let heapHeight: Int

    @MainActor
    init(pass: GPUPass, quality: RenderQuality) {
        let width = Float(pass.width), height = Float(pass.height), scale = pass.scale
        let near = Self.distance - 0.5 * Self.pitch.y, far = Self.distance + 0.5 * Self.pitch.y
        let side = min(13 * scale, height * 0.085, width * 0.05)
        let above = min(17 * scale, height * 0.10), below = min(19 * scale, height * 0.12)
        let rise = 0.5 * Self.pitch.x / far, fall = 0.5 * Self.pitch.x / near
        var focal = max(1, height - above - below) / (rise + fall)
        let room = max(1, width - 2 * side) * near
        let aspect = min(2.9, max(1.3, room / focal))
        focal = min(focal, room / aspect)
        self.aspect = aspect
        self.focal = focal
        let spare = height - above - below - focal * (rise + fall)
        centre = SIMD2(width / 2, above + spare / 2 + focal * rise)
        let area = width * height
        let density: Float
        switch quality {
        case .low: density = 0.14
        case .medium: density = 0.24
        case .high: density = 0.38
        }
        grains = min(Self.capacity(quality), max(1500, Int(area * density)))
        grain = max(1.5, 0.0043 * focal / Self.distance)
        let columns: Int
        switch quality {
        case .low: columns = 448
        case .medium: columns = 768
        case .high: columns = 1024
        }
        heapWidth = columns
        heapHeight = max(16, Int(Float(columns) / aspect))
    }

    static func capacity(_ quality: RenderQuality) -> Int {
        switch quality {
        case .low: 40_000
        case .medium: 72_000
        case .high: 120_000
        }
    }
}
