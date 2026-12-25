import AppKit

/// 翻页快捷键路由：PgUp / PgDn、⌃↑↓、⌥↑↓、⌘↑↓（对齐老版分组翻页）与无搜索词 ← / →。
extension PanelManager {
    /// 处理翻页键；命中返回 true（调用方直接吞掉事件）。
    func handlePagingKey(keyCode: UInt16, window: NSWindow, command: Bool, shift: Bool, option: Bool, control: Bool) -> Bool {
        // PgUp / PgDn：上一页 / 下一页
        if !command && !option && !control && !shift && (keyCode == 116 || keyCode == 121) {
            if keyCode == 116 { model.prevPage() } else { model.nextPage() }
            return true
        }
        // ⌃↑↓ / ⌥↑↓ / ⌘↑↓：上一页 / 下一页
        if !shift && (keyCode == 125 || keyCode == 126) {
            let ctrlOnly = control && !command && !option
            let optOnly = option && !command && !control
            let cmdOnly = command && !option && !control
            if ctrlOnly || optOnly || cmdOnly {
                if keyCode == 126 { model.prevPage() } else { model.nextPage() }
                return true
            }
        }
        // ⌃← / ⌃→：上一页 / 下一页
        if control && !command && !option && !shift && (keyCode == 123 || keyCode == 124) {
            if keyCode == 123 { model.prevPage() } else { model.nextPage() }
            return true
        }
        // ← / →：Companion 内三态切换；主面板无 Companion 且无搜索词时翻页
        if !command && !option && !control && (keyCode == 123 || keyCode == 124) {
            if window === companionPanel {
                model.cycleCompanionMode(keyCode == 124 ? 1 : -1)
                return true
            }
            if window === mainPanel && !model.companionOpen && model.query.isEmpty {
                if keyCode == 123 { model.prevPage() } else { model.nextPage() }
                return true
            }
        }
        return false
    }
}
