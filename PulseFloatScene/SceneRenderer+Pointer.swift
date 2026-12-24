import Foundation
import simd

/// 滑鼠的入口：宿主把事件原樣交進來，每一幀整理成一份 `PointerField` 給目前的主題。
/// 座標是畫面的 pt（左上原點、y 向下）。沒有人碰的時候主題完全不會被呼叫，也沒有任何成本。
extension SceneRenderer {
    /// 主題目前拿到的滑鼠。
    public var pointer: PointerField { pointerTracker.field }

    /// 滑鼠移動到 `point`；第一次呼叫就是碰到了。走到畫面外等於離開。
    public func pointerMoved(to point: SIMD2<Float>) { pointerTracker.move(to: point) }

    /// 滑鼠離開畫面，或視窗不再接受滑鼠：反應原地淡出。
    public func pointerExited() { pointerTracker.exit() }

    /// 在 `point` 按下。
    public func pointerPressed(at point: SIMD2<Float>) { pointerTracker.press(at: point) }

    /// 使用者把視窗拖動了 `delta`（pt，y 向下）。App 自己移動或縮放視窗時不要呼叫。
    public func windowMoved(by delta: SIMD2<Float>) { pointerTracker.moveWindow(by: delta) }

    /// 視窗隱藏：立刻忘掉滑鼠，下一幀主題拿到的就是中性狀態。
    public func resetPointer() { pointerTracker.reset() }

    /// 沒有事件而且主題已經看過中性狀態時不做事；主題一定會看到最後那個中性狀態。
    func advancePointer(dt: Double, size: (width: Int, height: Int)?) {
        guard themeHoldsPointer || !pointerTracker.isDormant else { return }
        let points = size.map { SIMD2(Float($0.width), Float($0.height)) / max(0.1, contentScale) } ?? SIMD2(155 * Float(settings.aspect), 155)
        pointerTracker.advance(dt: dt, size: points, calm: prefersReducedMotion)
        theme?.setPointer(pointerTracker.field)
        gpuTheme?.setPointer(pointerTracker.field)
        themeHoldsPointer = !pointerTracker.field.isIdle
    }
}
