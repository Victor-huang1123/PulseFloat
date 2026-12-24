import AppKit

/// 選單裡的一列滑桿：標題、滑桿、百分比。拖曳時即時套用，選單保持開啟。
@MainActor
final class SliderRow: NSView {
    private let title = NSTextField(labelWithString: "")
    private let slider: NSSlider
    private let number = NSTextField(labelWithString: "")
    private let detent: Double?
    private let onChange: (Double) -> Void

    /// 標題欄同寬，上下幾列的滑桿才會對齊。
    private static let titleWidth: CGFloat = 62

    /// detent 是標準值：滑到附近會吸住，滑桿上也有刻度。
    init(title text: String, range: ClosedRange<Double>, detent: Double? = nil, help: String, onChange: @escaping (Double) -> Void) {
        slider = NSSlider(value: range.upperBound, minValue: range.lowerBound, maxValue: range.upperBound, target: nil, action: nil)
        self.detent = detent
        self.onChange = onChange
        super.init(frame: NSRect(x: 0, y: 0, width: 236, height: 28))
        autoresizingMask = [.width]
        toolTip = help
        title.font = NSFont.menuFont(ofSize: 0)
        title.stringValue = text
        title.frame = NSRect(x: 14, y: 5, width: Self.titleWidth, height: 18)
        number.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        number.textColor = .secondaryLabelColor
        number.alignment = .right
        number.frame = NSRect(x: bounds.width - 52, y: 6, width: 38, height: 16)
        number.autoresizingMask = [.minXMargin]
        slider.controlSize = .small
        slider.isContinuous = true
        slider.autoresizingMask = [.width]
        if detent != nil { slider.numberOfTickMarks = 3 }
        slider.target = self
        slider.action = #selector(changed)
        slider.setAccessibilityLabel(text)
        slider.setAccessibilityHelp(help)
        [title, slider, number].forEach(addSubview)
        align(indented: false)
        show()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// 目前的值；由外部設定時不會觸發 onChange。
    var value: Double {
        get { slider.doubleValue }
        set {
            slider.doubleValue = newValue
            show()
        }
    }

    /// 對齊其他項目的標題：選單裡有打勾的項目時，系統會在左邊多留一欄。
    func align(indented: Bool) {
        title.frame.origin.x = indented ? 28 : 14
        slider.frame = NSRect(x: title.frame.maxX + 2, y: 4, width: number.frame.minX - 4 - title.frame.maxX, height: 20)
    }

    private func show() {
        let percent = Int((slider.doubleValue * 100).rounded())
        number.stringValue = percent == 0 ? "關" : "\(percent)%"
        slider.setAccessibilityValueDescription(number.stringValue)
    }

    @objc private func changed() {
        if let detent, abs(slider.doubleValue - detent) < 0.04 * (slider.maxValue - slider.minValue) { slider.doubleValue = detent }
        show()
        onChange(slider.doubleValue)
    }
}
