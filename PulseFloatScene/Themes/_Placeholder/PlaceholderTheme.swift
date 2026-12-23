import PulseFloatCore
import simd

/// 開發中的暫代主題：簡單直條。各主題完成後刪除。
@MainActor
class PlaceholderTheme: GPUTheme {
    private let canvas: Canvas2D
    private var beat = BeatField()
    private var values: [Float] = []
    private var settings = SceneSettings()

    init(context: GPUContext) { canvas = Canvas2D(context: context) }

    var isAtRest: Bool { beat.isAtRest }
    func apply(_ settings: SceneSettings) { self.settings = settings }
    func update(frame: SpectrumFrame, dt: Double) {
        beat.update(frame: frame, dt: dt)
        values = frame.values
    }

    func encode(_ pass: GPUPass) {
        canvas.begin(pass)
        let palette = Palette(settings.palette)
        let count = max(1, values.count), size = canvas.size, pitch = size.x * 0.9 / Float(count)
        var index = 0
        while index < count {
            let t = Float(index) / Float(max(1, count - 1))
            let height = max(2, BeatField.sample(values, index) * size.y * 0.8)
            canvas.rect(x: size.x * 0.05 + Float(index) * pitch, y: size.y * 0.9 - height, width: pitch * 0.72, height: height, radius: 2,
                        color: SIMD4(lifted(palette.simd(at: t), beat.kick * 0.5), 1), endColor: SIMD4(palette.simd(at: t), 0.6), glow: 0.5)
            index += 1
        }
        canvas.end(pass)
    }
}
