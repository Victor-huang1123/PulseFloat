import AppKit

/// 「爆點筆記」的選項：選單列的子選單，以及在浮動視窗上按右鍵的選單。只在主執行緒使用。
@MainActor
final class DropNotesMenu: NSObject {
    /// 放在選單列選單裡的一項。
    let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    /// 浮動視窗的右鍵選單：聽歌的當下最快按得到。
    let context: NSMenu
    private let notebook: DropNotebook

    init(notebook: DropNotebook) {
        self.notebook = notebook
        context = NSMenu()
        super.init()
        let menu = NSMenu()
        for list in [menu, context] {
            list.addItem(makeItem("剛才漏了爆點", #selector(noteMissed), help: "音樂明明爆了，畫面卻沒有大場面。"))
            list.addItem(makeItem("剛才不該爆", #selector(noteWrong), help: "畫面演了大場面，音樂卻沒有爆點。"))
        }
        menu.addItem(.separator())
        menu.addItem(makeItem("在 Finder 顯示", #selector(showInFinder), help: "每筆一個檔案；刪掉就不算數。"))
        item.submenu = menu
        item.toolTip = "按下時只記剛才兩三分鐘音量的起伏與歌名，不錄聲音，也不會上傳；之後用來把爆點調得更準。"
        refresh()
    }

    /// 打開選單前更新筆數。
    func refresh() {
        let count = notebook.count
        item.title = count == 0 ? "爆點筆記" : "爆點筆記（\(count) 筆）"
    }

    private func makeItem(_ title: String, _ action: Selector, help: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.toolTip = help
        return item
    }

    @objc private func noteMissed() { notebook.add(.missed) }
    @objc private func noteWrong() { notebook.add(.wrong) }
    @objc private func showInFinder() { notebook.showInFinder() }
}
