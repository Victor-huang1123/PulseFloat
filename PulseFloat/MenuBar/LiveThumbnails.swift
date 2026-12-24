import AppKit
import PulseFloatCore
import PulseFloatScene

/// 打開中的那一組主題：每個主題各跑一個小 renderer，縮圖跟著正在播放的音樂動。選單關掉就整個放掉。
@MainActor
final class LiveThumbnails {
    private struct Slot {
        let item: NSMenuItem
        let theme: ThemeID
        var renderer: SceneRenderer?
        /// 開始跑了幾秒；剛建立的頭幾幀還沒有內容，先留著原本的縮圖。
        var age: TimeInterval = 0
        var isRendering = false
    }

    /// 每個主題每秒更新的次數。
    private static let rate = 20.0
    private static let warmUp: TimeInterval = 0.4
    /// 這一組裡有主題要知道彈了哪些音。
    let showsNotes: Bool
    private let look: VisualizerConfig.Look
    private var slots: [Slot]
    private var next = 0
    private var budget = 0.0
    private var ticks = 0

    init(items: [(item: NSMenuItem, theme: ThemeID)], look: VisualizerConfig.Look) {
        self.look = look
        slots = items.filter(\.theme.rendersOnGPU).map { Slot(item: $0.item, theme: $0.theme) }
        showsNotes = slots.contains(where: \.theme.showsNotes)
    }

    /// 每一幀都要呼叫：狀態一幀不漏才接得到鼓點，畫面則輪流畫。
    func update(frame: SpectrumFrame, dt: TimeInterval) {
        guard !slots.isEmpty else { return }
        // 一次只建立一個：第一次繪製要烘焙底圖，擠在同一幀會讓視窗的動畫停頓。
        if ticks % 4 == 0, let index = slots.firstIndex(where: { $0.renderer == nil }), let renderer = SceneRenderer() {
            ThemeThumbnails.prepare(renderer, theme: slots[index].theme, look: look)
            slots[index].renderer = renderer
        }
        ticks += 1
        var index = 0
        while index < slots.count {
            if let renderer = slots[index].renderer {
                renderer.advance(frame: frame, dt: dt)
                slots[index].age += dt
            }
            index += 1
        }
        budget = min(Double(slots.count), budget + dt * Self.rate * Double(slots.count))
        while budget >= 1 {
            budget -= 1
            draw(next)
            next = (next + 1) % slots.count
        }
    }

    private func draw(_ index: Int) {
        guard let renderer = slots[index].renderer, !slots[index].isRendering else { return }
        slots[index].isRendering = true
        // 不留住 self：選單關掉之後，還在路上的這一張就不要了。
        Task { [weak self] in
            let image = await renderer.snapshot(width: ThemeThumbnails.pixels.width, height: ThemeThumbnails.pixels.height)
            guard let self else { return }
            slots[index].isRendering = false
            if slots[index].age >= Self.warmUp, let picture = image.flatMap(ThemeThumbnails.framed) { slots[index].item.image = picture }
        }
    }
}
