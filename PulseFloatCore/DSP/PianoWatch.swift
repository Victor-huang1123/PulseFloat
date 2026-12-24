/// 決定琴譜什麼時候自己浮出來、什麼時候收回去。
///
/// 辨認鋼琴要用到聽音網路，是分析裡最費力的一步，所以平常只聽一小段、停一會；聽起來像鋼琴才一直聽下去。
/// 要連續確定一陣子才浮出來，彈的人停下來好幾秒、或換成別的音樂才收回去。值型別，不配置記憶體。
public struct PianoWatch: Sendable, Equatable {
    /// 琴譜現在該不該在畫面上。
    public private(set) var isShowing = false
    /// 接下來要不要聽。安靜時一直是 true：那時候聽不花力氣，聲音一來就能馬上認。
    public private(set) var isListening = true

    /// 一次先聽多久、不像的話停多久（秒）。
    private static let listen = 0.9, rest = 2.1
    /// 確定到這裡算是鋼琴、低到這裡算不是。
    private static let sure: Float = 0.6, unsure: Float = 0.35
    /// 連續確定多久才浮出來（秒）：聲音剛開始時很快；這段音樂已經有不像鋼琴的地方，就要確定得更久。
    private static let enter = 0.9, enterLater = 2.0
    /// 停下來多久、或別的音樂響了多久才收回去（秒）。
    private static let quiet = 7.0, other = 4.0

    /// 這一次聽了多久、還要停多久。
    private var heard = 0.0, pause = 0.0
    /// 連續確定了多久，停下來不聽就重新算起；多久沒有鋼琴了（1 就該收回去）。
    private var evidence = 0.0, absence = 0.0
    /// 上次安靜之後聽到過不像鋼琴的聲音。
    private var isDoubtful = false
    /// 使用者自己換掉了琴譜：這次彈完之前不再浮出來。
    private var isDismissed = false

    /// 還沒有聽到任何聲音的狀態。
    public init() {}

    /// 視窗看得到時每一幀呼叫一次。piano：`SpectrumFrame.piano`；isSilent：現在沒有聲音；dt：真正經過的秒數。
    public mutating func update(piano: Float, isSilent: Bool, dt: Double) {
        guard dt.isFinite, dt > 0 else { return }
        if isSilent {
            (heard, pause, isListening) = (0, 0, true)
            evidence = max(0, evidence - dt)
            if evidence == 0 { isDoubtful = false }
            leave(dt / Self.quiet)
            return
        }
        guard isListening else {
            pause -= dt
            isListening = pause <= 0
            leave(dt / Self.other)
            return
        }
        heard += dt
        if piano >= Self.sure {
            evidence = min(Self.enterLater, evidence + dt)
            absence = 0
        } else if piano < Self.unsure, heard >= Self.listen {
            evidence = max(0, evidence - 2 * dt)
            isDoubtful = true
            leave(dt / Self.other)
        }
        if evidence >= (isDoubtful ? Self.enterLater : Self.enter), !isDismissed { isShowing = true }
        if !isShowing, heard >= Self.listen, piano < Self.unsure { (heard, evidence, pause, isListening) = (0, 0, Self.rest, false) }
    }

    /// 視窗看不到時每一幀改呼叫這個：不聽，浮出來的琴譜過一會自己收起來；使用者換掉過的事仍然記得。
    public mutating func wait(dt: Double) {
        guard dt.isFinite, dt > 0 else { return }
        (heard, evidence, pause, isListening) = (0, 0, 0, true)
        if isShowing { leave(dt / Self.quiet) }
    }

    private mutating func leave(_ share: Double) {
        absence += share
        guard absence >= 1 else { return }
        (absence, isShowing, isDismissed) = (0, false, false)
    }

    /// 使用者選了別的主題：琴譜正在畫面上的話，這次彈完之前不再浮出來。
    public mutating func dismiss() {
        isDismissed = isDismissed || isShowing
        (isShowing, absence) = (false, 0)
    }
}
