import SwiftUI

/// 主面板快捷提示词覆盖层，只做两件事：
/// 1. 填值 popover 宿主——`/` 紧凑列表与 Tag 动作条「更多 ▾」原生菜单选中含运行时变量的模板时，都经 `run(_:in:filling:)`
///    写入宿主持有的 `filling`，由这里弹出 `TemplateVarFillView`（独立窗口，不走主面板键盘路由，↵ / Space / Tab 原生可用）；
/// 2. `/` 下钻紧凑列表——可见性由 `model.query` 的 `/` 前缀决定（悬浮胶囊键入 `/`），面板收起时由 PanelManager 清掉 `/`。
/// 进退场统一 easeSnappy，尊重 reduceMotion。
struct PromptPaletteOverlay: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 待填写运行时变量的模板；非 nil 时以 popover 展示填值表单。
    @Binding var filling: PromptTemplateSpec?

    /// `/` 之后的过滤词；非 `/` 前缀时为 nil（不显示面板）。
    private var filter: String? { model.query.hasPrefix("/") ? String(model.query.dropFirst()) : nil }

    var body: some View {
        ZStack {
            Color.clear
                .frame(width: 1, height: 1)
                .popover(isPresented: fillingBinding, arrowEdge: .top) { fillPopover }
                .padding(.top, Self.anchorTop)
                .frame(maxHeight: .infinity, alignment: .top)
            if let filter {
                PromptDrilldownPaletteView(
                    templates: model.promptTemplates,
                    activeKind: model.activeClipboardContext.kind,
                    initialQuery: filter,
                    externalQuery: filter,
                    onSelect: { spec in
                        model.query = ""
                        Self.run(spec, in: model, filling: $filling)
                    },
                    onOpenManager: { Self.openTemplateManager(in: model) },
                    onDismiss: { model.query = "" }
                )
                .padding(.top, Self.anchorTop)
                .frame(maxHeight: .infinity, alignment: .top)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(reduceMotion ? nil : DesignTokens.easeSnappy, value: filter != nil)
    }

    /// 锚点：悬浮在筛选条 + Tag 动作条之下（12 拖拽区 + 38 筛选条 + 34 Tag 条），像从搜索区自然垂下，不盖住分组与动作。
    private static let anchorTop: CGFloat = 84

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

    // MARK: - 共享入口（`/` 列表与「更多 ▾」菜单共用）

    /// 执行一条模板：无运行时变量立即按协议执行；否则写入 `filling`，由本覆盖层弹出填值 popover，填完再执行。
    static func run(_ spec: PromptTemplateSpec, in model: AppModel, filling: Binding<PromptTemplateSpec?>) {
        if PromptTemplateEngine.runtimeVariables(in: spec).isEmpty {
            model.executePromptTemplate(spec)
        } else {
            filling.wrappedValue = spec
        }
    }

    /// 打开设置页「AI 助手与模板」并展开快捷提示词编排器。
    static func openTemplateManager(in model: AppModel) {
        PromptEditorLaunch.request(selecting: nil)
        NotificationCenter.default.post(name: .cfOpenSettingsAgents, object: nil)
    }
}
