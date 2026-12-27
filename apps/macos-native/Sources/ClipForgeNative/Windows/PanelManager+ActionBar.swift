import AppKit
import SwiftUI

/// 悬浮动作条接线（提案 floating-prompt-action-bar）：独立玻璃条紧贴 MainPanel 正上方 12pt，跟随显隐 / 移动 / 尺寸 / 主题；
/// 搜索输入上移到胶囊（唤起后直接打字即筛选），⌥1–⌥4 与圆钮共用 `AppModel.triggerSpotlightSlot` 一套路由。
/// 承载窗口已比可见内容四周外扩 `FloatingBarStyle.outset`，这里不再叠加任何偏移。
extension PanelManager {
    /// 创建并预热动作条（幂等）并挂上宿主视图；在 `start()` 的 `setupPanels()` 之后调用一次。
    func setupActionBar() {
        guard actionBar == nil else { return }
        let controller = FloatingActionBarController()
        controller.updateContent(
            ActionBarRootView(
                onTriggerSlot: { [weak self] slot in self?.model.triggerSpotlightSlot(slot) },
                // 路由已把动作条窗口视同主面板，⌥ 快捷键无需让位，焦点回调无需处理。
                onFocusChanged: { _ in },
                onSubmit: { [weak self] in self?.pasteCurrentClipAndHide() },
                onOpenPromptPalette: { [weak self] in self?.openPromptPalette() }
            )
            .environmentObject(model)
        )
        actionBar = controller
        // 快捷提示词 `.autoPaste` 落点：模型已把文本写入剪贴板，这里只走统一回贴通道（激活原应用并 ⌘V；无权限 / 无目标时如实提示）。
        focusObservers.append(NotificationCenter.default.addObserver(
            forName: .cfPasteTextBack, object: nil, queue: .main
        ) { [weak self] _ in
            self?.pasteBackOrPrompt(copiedToast: "已按快捷提示词写入剪贴板")
        })
    }

    /// 悬浮条「更多快捷提示词」入口：等价于在胶囊键入 `/`——主面板顶部覆盖下钻面板（见 `PromptPaletteOverlay`），不新增全局热键；
    /// 同时把 key 交给主面板，让面板自带的搜索框直接接管 ↑↓ / ↵ / Esc。
    func openPromptPalette() {
        guard mainPanel?.isVisible == true else { return }
        model.query = "/"
        mainPanel?.makeKeyAndOrderFront(nil)
    }

    /// 即时收起主面板与动作条（不等淡出）并作废进行中的收起动画：失活、失焦、打开辅助窗口共用。
    func orderOutMainPanelNow() {
        model.dismissPromptPalette()
        mainHideGeneration += 1
        mainPanel?.orderOut(nil)
        mainPanel?.alphaValue = 1
        actionBar?.panel.orderOut(nil)
        actionBar?.panel.alphaValue = 1
    }

    /// 唤起主面板后贴边同步：以主面板的最终 `target` frame 定位（绝不读入场动画中的瞬态 frame），
    /// 动作条与主面板同向轻滑淡入、同步入场，绝不互相压叠。
    func syncActionBarAfterEntrance(anchorFrame: NSRect) {
        syncActionBar(animated: true, anchorFrame: anchorFrame)
    }

    /// 把动作条贴到主面板正上方（顶部放不下自动翻到下方）；主面板不可见时收起。`anchorFrame` 为主面板最终 frame，缺省读当前 frame。
    func syncActionBar(animated: Bool, anchorFrame: NSRect? = nil) {
        guard let controller = actionBar else { return }
        guard let main = mainPanel, main.isVisible else {
            controller.hide()
            return
        }
        controller.sync(with: main, anchorFrame: anchorFrame, visible: true, animated: animated)
    }

    /// 主面板（或动作条自身）为 key 却没有文本焦点时直接打字：字符先落入搜索词，再把键盘焦点交给悬浮胶囊
    /// （沿用优化态输入框「先落字再聚焦」的约定）；⌘ / ⌥ / ⌃ 组合键与非打印键不转发。
    func forwardTypedKeyToSearch(_ event: NSEvent) -> Bool {
        guard let window = event.window, window === mainPanel || window === actionBar?.panel,
              actionBar != nil, resolveFocus(for: window) == .none else { return false }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard !mods.contains(.command), !mods.contains(.option), !mods.contains(.control),
              let text = event.characters, isTypeableSearchKey(text) else { return false }
        model.query += text
        focusSearchField(selectAll: false)
        return true
    }

    /// 主面板尺寸变化时动作条保持同宽贴边。
    func windowDidResize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === mainPanel else { return }
        syncActionBar(animated: false)
    }
}

/// 可直接落入搜索词的单个可打印字符（排除回车 / 制表 / 删除 / 功能键，与优化态输入框同规则）。
private func isTypeableSearchKey(_ text: String) -> Bool {
    text.count == 1 && text.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F && $0.value < 0xF700 }
}

/// 动作条宿主：把 `AppModel` 的搜索词、槽位与运行态接到 `FloatingActionBarView`（自身不持有状态，随模型刷新）。
private struct ActionBarRootView: View {
    @EnvironmentObject private var model: AppModel
    let onTriggerSlot: (SpotlightActionSlot) -> Void
    let onFocusChanged: (Bool) -> Void
    let onSubmit: () -> Void
    let onOpenPromptPalette: () -> Void

    var body: some View {
        FloatingActionBarView(
            query: $model.query,
            slots: model.spotlightSlots,
            runningActionID: model.spotlightRunningActionID,
            onOpenPromptPalette: onOpenPromptPalette,
            onTriggerSlot: onTriggerSlot,
            onFocusChanged: onFocusChanged,
            onSubmit: onSubmit
        )
    }
}
