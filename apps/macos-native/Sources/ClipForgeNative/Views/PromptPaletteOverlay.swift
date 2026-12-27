import SwiftUI

/// 主面板快捷提示词下钻覆盖层：可见性由 `model.query` 的 `/` 前缀决定（悬浮胶囊键入 `/`，或点悬浮条「更多」——后者等价于
/// 键入 `/`，不新增全局热键），面板收起时由 PanelManager 清掉 `/`。选中模板先清空 `/` 再按协议执行；含运行时变量的模板先弹
/// `TemplateVarFillView` 填值。填值用 popover（独立窗口），不经过主面板键盘路由，↵ / Space / Tab 原生可用。
struct PromptPaletteOverlay: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 待填写运行时变量的模板；非 nil 时以 popover 展示填值表单。
    @State private var filling: PromptTemplateSpec?

    /// `/` 之后的过滤词；非 `/` 前缀时为 nil（不显示面板）。
    private var filter: String? { model.query.hasPrefix("/") ? String(model.query.dropFirst()) : nil }

    var body: some View {
        ZStack {
            Color.clear
                .frame(width: 1, height: 1)
                .popover(isPresented: fillingBinding, arrowEdge: .top) { fillPopover }
                .padding(.top, 10)
                .frame(maxHeight: .infinity, alignment: .top)
            if let filter {
                PromptDrilldownPaletteView(
                    templates: model.promptTemplates,
                    activeKind: model.activeClipboardContext.kind,
                    initialQuery: filter,
                    externalQuery: filter,
                    onSelect: select,
                    onOpenManager: {
                        model.query = ""
                        PromptEditorLaunch.request(selecting: nil)
                        NotificationCenter.default.post(name: .cfOpenSettingsAgents, object: nil)
                    },
                    onDismiss: { model.query = "" }
                )
                .padding(.top, 10)
                .frame(maxHeight: .infinity, alignment: .top)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(reduceMotion ? nil : DesignTokens.easeFast, value: filter != nil)
    }

    private var fillingBinding: Binding<Bool> {
        Binding(get: { filling != nil }, set: { if !$0 { filling = nil } })
    }

    /// 填值表单：内置变量先按当前剪贴板渲染，只剩运行时变量待填；确认后以完整输入直接按协议执行。
    @ViewBuilder
    private var fillPopover: some View {
        if let filling {
            TemplateVarFillView(
                templateText: PromptTemplateEngine.renderInput(filling, context: model.activeClipboardContext),
                onConfirm: { text in
                    self.filling = nil
                    model.executePromptTemplate(filling, preRenderedInput: text)
                },
                onCancel: { self.filling = nil }
            )
            .id(filling.id)
        }
    }

    /// 选中模板：先清空 `/`（列表口径与当前条目始终未变），无运行时变量立即按协议执行，否则先填值。
    private func select(_ spec: PromptTemplateSpec) {
        model.query = ""
        if PromptTemplateEngine.runtimeVariables(in: spec).isEmpty {
            model.executePromptTemplate(spec)
        } else {
            filling = spec
        }
    }
}
