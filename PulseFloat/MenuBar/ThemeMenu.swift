import AppKit
import PulseFloatCore

/// 狀態選單裡的主題：每一組一個子選單，每個主題配一張縮圖；打開時縮圖跟著正在播放的音樂動。
@MainActor
final class ThemeMenu {
    /// 每一組一項，依序放進狀態選單。
    let groupItems: [NSMenuItem]
    /// 每個主題一項，`representedObject` 是 `ThemeID.rawValue`。
    let items: [NSMenuItem]
    private let entries: [(item: NSMenuItem, theme: ThemeID)]
    private var stills: [ThemeID: NSImage] = [:]
    private var look: VisualizerConfig.Look?
    /// 還沒產生的靜態縮圖，照順序做。
    private var pending: [ThemeID] = []
    private var task: Task<Void, Never>?
    private var openMenu: NSMenu?
    private var live: LiveThumbnails?
    /// 正在動的縮圖裡，有主題要知道彈了哪些音。
    var showsNotes: Bool { live?.showsNotes ?? false }

    init(delegate: any NSMenuDelegate, makeItem: (ThemeID) -> NSMenuItem) {
        var groupItems: [NSMenuItem] = [], entries: [(NSMenuItem, ThemeID)] = []
        for group in ThemeID.groups {
            let menu = NSMenu()
            menu.autoenablesItems = false
            menu.delegate = delegate
            for theme in group.themes {
                let item = makeItem(theme)
                item.image = ThemeThumbnails.placeholder
                menu.addItem(item)
                entries.append((item, theme))
            }
            let item = NSMenuItem(title: group.title, action: nil, keyEquivalent: "")
            item.submenu = menu
            groupItems.append(item)
        }
        self.groupItems = groupItems
        self.entries = entries
        items = entries.map(\.0)
    }

    /// 打勾，並在那一組的名稱後面寫出目前的主題（`badge` 會壓到子選單的箭頭）。
    func select(_ current: ThemeID) {
        let note = Occasion.note(at: Date(), calendar: .autoupdatingCurrent)
        for entry in entries {
            entry.item.state = entry.theme == current ? .on : .off
            // 節日的主題在名稱後面寫一行小字。
            entry.item.attributedTitle = note?.theme == entry.theme ? Self.title(entry.theme.title, note: note?.text ?? "") : nil
        }
        for (item, group) in zip(groupItems, ThemeID.groups) {
            guard group.themes.contains(current) else { item.attributedTitle = nil; continue }
            item.attributedTitle = Self.title(group.title, note: current.title)
        }
    }

    private static func title(_ text: String, note: String) -> NSAttributedString {
        let title = NSMutableAttributedString(string: text, attributes: [.font: NSFont.menuFont(ofSize: 0)])
        title.append(NSAttributedString(string: "  " + note, attributes: [
            .font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.secondaryLabelColor,
        ]))
        return title
    }

    /// 縮圖跟著配色與雕塑色彩；設定沒變就沿用。
    func refresh(look: VisualizerConfig.Look) {
        guard self.look?.palette != look.palette || self.look?.sculptureStyle != look.sculptureStyle
                || self.look?.terrainSurface != look.terrainSurface else { return }
        self.look = look
        task?.cancel()
        pending = entries.map(\.theme)
        task = Task { [weak self] in
            let thumbnails = ThemeThumbnails(look: look)
            while let theme = self?.takePending() {
                let image = await thumbnails.image(for: theme)
                if Task.isCancelled { return }
                self?.keep(image, for: theme)
            }
        }
    }

    private func takePending() -> ThemeID? { pending.isEmpty ? nil : pending.removeFirst() }

    private func keep(_ image: NSImage?, for theme: ThemeID) {
        guard let image else { return }
        stills[theme] = image
        guard let item = entries.first(where: { $0.theme == theme })?.item, live == nil || item.menu !== openMenu else { return }
        item.image = image
    }

    // MARK: - 即時縮圖

    /// 打開某一組：先補這一組還沒有的縮圖；有音樂時換成即時的。
    func willOpen(_ menu: NSMenu) {
        guard groupItems.contains(where: { $0.submenu === menu }) else { return }
        openMenu = menu
        let themes = entries.filter { $0.item.menu === menu }.map(\.theme)
        pending = themes.filter(pending.contains) + pending.filter { !themes.contains($0) }
    }

    func didClose(_ menu: NSMenu) {
        guard menu === openMenu else { return }
        stopLive()
        openMenu = nil
    }

    /// 每一幀都呼叫；沒有打開的子選單時不做事。音樂停下來就換回靜態縮圖：副歌的畫面比靜止的好挑。
    func update(frame: SpectrumFrame, dt: TimeInterval, isSilent: Bool) {
        guard let openMenu, let look else { return }
        guard !isSilent, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return stopLive() }
        if live == nil { live = LiveThumbnails(items: entries.filter { $0.item.menu === openMenu }, look: look) }
        live?.update(frame: frame, dt: dt)
    }

    private func stopLive() {
        guard live != nil, let openMenu else { return }
        live = nil
        for entry in entries where entry.item.menu === openMenu { entry.item.image = stills[entry.theme] ?? ThemeThumbnails.placeholder }
    }
}
