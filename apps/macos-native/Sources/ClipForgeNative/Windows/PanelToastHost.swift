import AppKit

/// 吐司单面板路由：`AppModel.toastOnCompanion` 由窗口 key 状态实时同步，
/// 保证任意时刻同一个吐司只渲染在一个面板上（MainPanelView / CompanionView 各自按该标记互斥门控）。
extension PanelManager {
    /// 同步吐司宿主：Companion 已打开且为 key 窗口 → 落 Companion；否则落主面板。值未变化时不触发刷新。
    func syncToastHost() {
        let onCompanion = KeyboardSemantics.toastHostsOnCompanion(
            companionOpen: model.companionOpen,
            companionIsKey: companionPanel?.isKeyWindow == true
        )
        if model.toastOnCompanion != onCompanion { model.toastOnCompanion = onCompanion }
    }

    /// 任意面板成为 key 窗口（点击 / ⌘E / ⌘K 寻焦 / 收起详情后交还主面板）即重新判定吐司宿主。
    func windowDidBecomeKey(_ notification: Notification) {
        syncToastHost()
    }
}
