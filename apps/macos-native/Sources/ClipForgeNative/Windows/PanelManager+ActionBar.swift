import AppKit
import SwiftUI

/// 悬浮搜索胶囊接线（提案 floating-prompt-action-bar → ux-polish-action-tags-and-menus U1）：独立玻璃胶囊紧贴 MainPanel 正上方 12pt，
/// 跟随显隐 / 移动 / 尺寸 / 主题；搜索输入在胶囊里（唤起后直接打字即筛选）。⌥1–⌥4 与「更多 ▾」已迁入主面板 Tag 动作条，
/// 这里只托管纯搜索胶囊与回车回贴。
/// 承载窗口已比可见内容四周外扩 `FloatingBarStyle.outset`，这里不再叠加任何偏移。
extension PanelManager {
    /// 创建并预热动作条（幂等）并挂上宿主视图；在 `start()` 的 `setupPanels()` 之后调用一次。
    func setupActionBar() {
        guard actionBar == nil else { return }
        let controller = FloatingActionBarController()
        controller.updateContent(
            ActionBarRootView(onSubmit: { [weak self] in self?.pasteCurrentClipAndHide() })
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

/// 悬浮动作条显隐特性开关：按用户需求先隐藏顶栏右上角 4 颗扩展圆钮，保留完整定义与跳转逻辑以便随时恢复。
enum FloatingBarFlags {
    static let showsTopBarExtensions = false
}

/// 悬浮胶囊宿主：把 `AppModel` 的搜索词与动态顶层应用扩展入口接到 `FloatingActionBarView`。
private struct ActionBarRootView: View {
    @EnvironmentObject private var model: AppModel
    let onSubmit: () -> Void

    var body: some View {
        FloatingActionBarView(
            query: $model.query,
            extensions: FloatingBarFlags.showsTopBarExtensions ? FloatingExtensionSlot.defaults : [],
            onSubmit: onSubmit,
            onOpenExtension: openExtension
        )
    }

    private func openExtension(_ slot: FloatingExtensionSlot) {
        switch slot.id {
        case "prompts":
            PromptEditorLaunch.request(selecting: nil)
            NotificationCenter.default.post(name: .cfOpenSettingsAgents, object: nil)
        case "rules":
            model.prefsTab = .groups
            NotificationCenter.default.post(name: .cfOpenSettings, object: nil)
        case "insights":
            ActionBarInsightsHost.shared.show(
                clips: model.clips,
                selectedClips: model.selectedClipsOrdered,
                onCopyPrompt: { text in
                    model.copyToPasteboardMarked(text)
                    model.showToast("已复制进度总结载荷")
                },
                onSendToAI: { prompt in
                    model.copyToPasteboardMarked(prompt)
                    let spec = PromptTemplateSpec(
                        id: "insights_progress_summary",
                        name: "项目进度总结",
                        subtitle: "聚合多条剪贴板生成进展、决策与待办",
                        icon: "chart.bar.xaxis",
                        group: "洞察",
                        enabled: true,
                        pinnedSlot: nil,
                        acceptedKinds: [],
                        promptTemplate: prompt,
                        systemPrompt: "你是资深技术项目经理。基于用户提供的多条剪贴板摘要，用简洁简体中文输出：本周进展 / 关键决策 / 遗留风险 / 下一步计划。零寒暄。",
                        outputFormat: .markdown,
                        guards: PromptOutputGuards(),
                        execution: .aiStream,
                        delivery: .showInDetail,
                        updatedAt: Date()
                    )
                    ActionBarInsightsHost.shared.close()
                    model.executePromptTemplate(spec, preRenderedInput: prompt)
                },
                onCreatePromptFromSnippet: { text in
                    ActionBarInsightsHost.shared.close()
                    if let clip = model.clips.first(where: { $0.content == text }) {
                        model.saveClipAsPromptTemplate(clip)
                    } else {
                        let synthetic = ClipItem(
                            id: "insight-\(UUID().uuidString.prefix(8))",
                            kind: "TEXT", groupID: nil, app: "洞察", time: "刚刚",
                            isFavorite: false, title: String(text.prefix(40)), content: text,
                            sense: nil, fields: [], diffAfter: ""
                        )
                        model.saveClipAsPromptTemplate(synthetic)
                    }
                },
                onOpenRules: {
                    ActionBarInsightsHost.shared.close()
                    model.prefsTab = .groups
                    NotificationCenter.default.post(name: .cfOpenSettings, object: nil)
                }
            )
        case "gateway":
            model.prefsTab = .gateway
            NotificationCenter.default.post(name: .cfOpenSettings, object: nil)
        default:
            NotificationCenter.default.post(name: .cfOpenSettings, object: nil)
        }
    }
}

/// 独立持有洞察与进度总结窗口控制器，避免向 `PanelManager.swift`（498 行）新增存储属性。
private final class ActionBarInsightsHost {
    static let shared = InsightsWindowController()
}
