import AppKit
import PulseFloatScene
import simd

/// 把滑鼠與視窗的移動交給 `SceneRenderer`。事件只用來得知「滑鼠在動」，位置在畫每一幀之前才讀，不會用到過時的事件。
/// 漏掉離開事件也不會卡住：沒有新的事件就不再讀位置，滑鼠等於停在原地，2.5 秒後反應自己收回。只在主執行緒使用。
@MainActor
final class PointerInput {
    /// 滑鼠的位置（螢幕座標）與左鍵；實機檢查換成固定的手勢，不必動到真的滑鼠。
    struct Source {
        var location: @MainActor () -> NSPoint
        var isPressed: @MainActor () -> Bool

        static let mouse = Source(location: { NSEvent.mouseLocation }, isPressed: { NSEvent.pressedMouseButtons & 1 != 0 })
    }

    var source = Source.mouse
    /// 滑鼠一有動作就呼叫：靜止時畫面時鐘每秒只跳 10 次，要立刻回到全速。
    var onInput: (() -> Void)?
    /// 沒有 Metal 裝置時沒有東西可以碰。
    var isAvailable: Bool { renderer != nil }

    /// 事件停了之後還要再讀幾幀位置；螢幕更新比滑鼠事件快的時候，中間才不會斷。
    private static let linger = 6
    private weak var renderer: SceneRenderer?
    private var isInside = false
    private var reads = 0
    /// 上一幀左鍵還按著；已經收到離開事件，只剩最後一段要讀。
    private var wasHeld = false, isLeaving = false
    /// 上一幀視窗左上角的位置（y 向下）與尺寸；滑鼠不在畫面上時不記。
    private var corner: SIMD2<Float>?
    private var windowSize = NSSize.zero

    init(renderer: SceneRenderer?) { self.renderer = renderer }

    /// 滑鼠進入視窗。上一次的離開可能漏掉了，所以一律當成新的一次觸碰，痕跡才不會從上次的地方拉過來。
    func entered() {
        if isInside, !source.isPressed() { renderer?.pointerExited() }
        moved()
    }

    /// 滑鼠在視窗裡移動。
    func moved() {
        guard isAvailable else { return }
        (isInside, isLeaving, reads) = (true, false, Self.linger)
        onInput?()
    }

    /// 滑鼠離開視窗；下一次 `update` 讀完劃到邊緣的最後一段才放手。
    /// 按著的時候不算：拖動視窗時滑鼠可能短暫落在外面，放開後 `update` 會用真正的位置再判斷。
    func exited() {
        guard isInside, !source.isPressed() else { return }
        (isLeaving, reads) = (true, 1)
        onInput?()
    }

    /// 左鍵按在畫面的 `point`（view 座標，左上原點）。
    func pressed(at point: NSPoint) {
        guard isAvailable else { return }
        (isInside, isLeaving, reads) = (true, false, Self.linger)
        renderer?.pointerPressed(at: SIMD2(Float(point.x), Float(point.y)))
        onInput?()
    }

    /// 放手，反應原地淡出：滑鼠離開、視窗鎖定或使用者關掉滑鼠互動。
    func release() {
        guard isInside else { return }
        (isInside, wasHeld, isLeaving, corner) = (false, false, false, nil)
        renderer?.pointerExited()
        onInput?()
    }

    /// 立刻忘掉滑鼠：視窗隱藏或完全被遮住，沒有人看得到淡出。
    func reset() {
        (isInside, wasHeld, isLeaving, corner) = (false, false, false, nil)
        renderer?.resetPointer()
    }

    /// 每一幀畫之前呼叫。按著的時候滑鼠不是手指，是在拖動視窗、縮放或轉鏡頭：位置停在按下的地方，只看視窗移動了多少。
    func update(in view: NSView) {
        guard isInside, let window = view.window else { return }
        let frame = window.frame, now = SIMD2(Float(frame.minX), -Float(frame.maxY))
        if source.isPressed() {
            if let corner, now != corner, frame.size == windowSize { renderer?.windowMoved(by: now - corner) }
            (reads, wasHeld) = (Self.linger, true)
        } else if reads > 0 {
            reads -= 1
            let place = view.convert(window.convertPoint(fromScreen: source.location()), from: nil), point = SIMD2(Float(place.x), Float(place.y))
            // 按著的時候滑鼠走遠了（轉鏡頭、縮放、視窗頂到螢幕邊緣）：放開後從現在的地方重新碰，中間那一段沒有劃過。
            if wasHeld, let renderer, simd_distance(point, renderer.pointer.position) > 4 { renderer.pointerExited() }
            wasHeld = false
            renderer?.pointerMoved(to: point)
            // 在外面的位置也先交出去，筆觸才會一路劃到邊緣。
            guard view.bounds.contains(place), !isLeaving else { return release() }
        }
        (corner, windowSize) = (now, frame.size)
    }
}
