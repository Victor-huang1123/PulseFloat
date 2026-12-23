import AppKit

/// 選單列圖示的快速路徑：直接換 layer 的內容。
/// 每次都設定 `button.image` 的話，AppKit 要重畫按鈕、重排狀態列，還要替其他螢幕的選單列做快照；
/// 30 fps 下這些工作比整個視覺化（分析＋繪圖）還貴好幾倍。只在主執行緒使用。
@MainActor
final class StatusIconView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
    }

    required init?(coder: NSCoder) { nil }

    /// 點擊一律交給狀態列按鈕。
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// 把 image 顯示在 button 正中央；size 是 pt，scale 是每 pt 的像素數。
    func show(_ image: CGImage, size: CGSize, scale: CGFloat, in button: NSStatusBarButton) {
        if superview !== button {
            button.image = nil
            frame = NSRect(x: ((button.bounds.width - size.width) / 2).rounded(), y: ((button.bounds.height - size.height) / 2).rounded(),
                           width: size.width, height: size.height)
            button.addSubview(self)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contentsScale = scale
        layer?.contents = image
        CATransaction.commit()
    }
}
