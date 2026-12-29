// 主面板内的可读小 Tag 动作条（⌥1–⌥4 槽位 + 「更多 ▾」原生菜单）与分组筛选行：纯回调驱动，不依赖 `AppModel`。
import Foundation
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 主面板内可读小 Tag 动作条

/// 「更多 ▾」原生菜单的一个分组：标题 + 该组模板（已按推荐排序）。
struct PromptMenuSection: Identifiable {
    let title: String
    let items: [PromptTemplateSpec]
    var id: String { title }
}

/// 主面板搜索下方的 28pt 可读小 Tag 动作条：⌥1–⌥4 槽位各一枚「快捷键 + 短中文预期」小胶囊（主打位 ⌥2 柔和苹果蓝；
/// 运行中显示微光进度点且再点即取消），右侧紧跟原生 macOS `Menu`「更多 ▾」（快捷提示词按 常用 / AI 模板 / 本地直填 分组）。
/// 不依赖 `AppModel`：槽位、菜单数据与回调全部由宿主注入。
struct SpotlightTagBar: View {
    /// 固定 4 颗槽位（`resolveSlots` 的结果）。
    let slots: [SpotlightActionSlot]
    /// 正在运行的动作 / 模板标识；等于某槽位 `actionID` 时该 Tag 进入运行态。
    let runningActionID: String?
    /// 懒加载「更多 ▾」菜单分组：仅在菜单出现 / 鼠标靠近时调用，面板每次重绘不解码模板 JSON。
    let loadSections: () -> [PromptMenuSection]
    let onTriggerSlot: (SpotlightActionSlot) -> Void
    let onSelectTemplate: (PromptTemplateSpec) -> Void
    /// 打开设置页快捷提示词编排器。
    let onOpenManager: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(slots) { slot in
                SpotlightSlotTag(slot: slot, isRunning: runningActionID == slot.actionID) { onTriggerSlot(slot) }
            }
            MoreTemplatesMenu(loadSections: loadSections, onSelect: onSelectTemplate, onOpenManager: onOpenManager)
            Spacer(minLength: 0)
        }
        .frame(height: 28)
    }

    /// 槽位 Tag 的短中文预期标签：一眼看懂点完会发生什么；完整动作名仍用于 tooltip / 无障碍，未登记的动作回退完整标题。
    static func tagLabel(for slot: SpotlightActionSlot) -> String {
        switch slot.actionID {
        case SpotlightPromptTemplates.summarizeSlotID: return "总结"
        case SpotlightPromptTemplates.agentPromptSlotID: return "优化提示词"
        case SpotlightPromptTemplates.openDefaultSlotID, SmartActionKind.openLink.rawValue: return "打开"
        case SmartActionKind.redactCopy.rawValue: return "脱敏"
        case SmartActionKind.tagSensitive.rawValue: return "标敏感"
        case SmartActionKind.diagnose.rawValue: return "诊断"
        case SmartActionKind.compressKeyLines.rawValue: return "压缩"
        case SmartActionKind.stripTracking.rawValue: return "去跟踪"
        case SmartActionKind.copyFilePaths.rawValue: return "复制路径"
        case SmartActionKind.ocr.rawValue: return "OCR"
        case SmartActionKind.translate.rawValue: return "翻译"
        case SmartActionKind.explainCode.rawValue: return "解释"
        case SmartActionKind.formatJSON.rawValue: return "格式化"
        case SmartActionKind.extractTodos.rawValue: return "提炼待办"
        default: return slot.title
        }
    }

    /// 「更多 ▾」菜单分组：仅启用且适用当前内容类型的模板；本地直填（零模型）单独成组，其余 AI 模板里固定槽位或明确适用
    /// 当前类型的进「常用 / 推荐」、通用的进「AI 模板」。空组不显示。
    static func menuSections(templates: [PromptTemplateSpec], contentKind: SmartContentKind) -> [PromptMenuSection] {
        let usable = PromptTemplateEngine.recommendedTemplates(for: contentKind, from: templates)
        let ai = usable.filter { $0.execution == .aiStream }
        return [
            PromptMenuSection(title: "常用 / 推荐", items: ai.filter { $0.pinnedSlot != nil || !$0.acceptedKinds.isEmpty }),
            PromptMenuSection(title: "AI 模板", items: ai.filter { $0.pinnedSlot == nil && $0.acceptedKinds.isEmpty }),
            PromptMenuSection(title: "本地直填", items: usable.filter { $0.execution == .localRender }),
        ].filter { !$0.items.isEmpty }
    }
}

/// 单枚槽位 Tag：`⌥N` + 短中文预期标签。主打位柔和苹果蓝底 + 蓝字；运行中苹果蓝实底 + 白字 + 呼吸微光点（reduceMotion 静态），再点即取消。
private struct SpotlightSlotTag: View {
    let slot: SpotlightActionSlot
    let isRunning: Bool
    let action: () -> Void

    @State private var hovering = false
    @State private var glowing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var label: String { SpotlightTagBar.tagLabel(for: slot) }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if isRunning {
                    // 运行态微光进度点：苹果蓝呼吸（reduceMotion 时静态），替代键位提示。
                    Circle()
                        .fill(CFColor.onAccent)
                        .frame(width: 5, height: 5)
                        .opacity(reduceMotion || !glowing ? 0.9 : 0.35)
                        .animation(
                            reduceMotion || !isRunning ? nil : .easeInOut(duration: 0.7).repeatForever(autoreverses: true),
                            value: glowing
                        )
                } else {
                    Text(slot.shortcut)
                        .font(.cfMono(9.5, .medium))
                        .foregroundStyle(slot.isPrimary ? CFColor.blueInk : CFColor.ink3)
                }
                Text(label)
                    .font(.cfSans(11, isRunning || slot.isPrimary ? .semibold : .medium))
                    .foregroundStyle(textColor)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, 9)
            .frame(height: 22)
            .contentShape(Capsule())
            .background {
                // 运行态微光：苹果蓝柔光晕在胶囊之后。
                if isRunning { Capsule(style: .continuous).fill(CFColor.blue.opacity(0.4)).blur(radius: 5) }
                Capsule(style: .continuous).fill(fill)
                if hovering && !isRunning { Capsule(style: .continuous).fill(CFColor.hover) }
            }
        }
        .buttonStyle(PressScaleStyle(scale: 0.95))
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel("\(label)，快捷键 \(slot.shortcut)" + (isRunning ? "，生成中，再点取消" : ""))
        .onChange(of: isRunning) { _, running in glowing = running }
        .animation(reduceMotion ? nil : .spring(duration: 0.24, bounce: 0), value: isRunning)
        // hover 提亮直切（零 SwiftUI 动画事务）：鼠标扫过 4 枚 Tag 不会同时启动 4 个 CoreAnimation 事务。
    }

    private var textColor: Color {
        if isRunning { return CFColor.onAccent }
        if slot.isPrimary { return CFColor.blueInk }
        return hovering ? CFColor.ink : CFColor.ink2
    }

    /// 底色：运行态苹果蓝实底；主打位柔和苹果蓝；其余 well。
    private var fill: Color {
        if isRunning { return CFColor.blue }
        return slot.isPrimary ? CFColor.blueSoft : CFColor.well
    }

    /// 副提示：AI 槽位写明结果去向，本地动作用完整动作名。
    private var help: String {
        if isRunning { return "\(slot.title) · 正在生成，再点取消" }
        switch slot.actionID {
        case SpotlightPromptTemplates.summarizeSlotID, SpotlightPromptTemplates.agentPromptSlotID:
            return "\(slot.title) · 生成后置顶并复制，可直接 ⌘V 键入"
        default:
            return "\(slot.title) · \(slot.shortcut)"
        }
    }
}

/// 「更多 ▾」：真正的 SwiftUI `Menu`（系统原生弹出菜单，告别压在列表上的悬浮黑盒）。label 是与 Tag 同高的小胶囊，hover 轻提亮。
private struct MoreTemplatesMenu: View {
    let loadSections: () -> [PromptMenuSection]
    let onSelect: (PromptTemplateSpec) -> Void
    let onOpenManager: () -> Void

    @State private var sections: [PromptMenuSection] = []
    @State private var hovering = false
    /// 上次重算分组的时间（`ProcessInfo.systemUptime`）：hover 节流用，避免鼠标掠过即重跑筛选排序。
    @State private var sectionsComputedAt: TimeInterval = -.infinity

    /// 刷新菜单分组：1.0s 内重复触发（鼠标掠过 / 反复进出）直接复用缓存，不重跑模板筛选排序。
    private func refreshSections() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - sectionsComputedAt >= 1.0 else { return }
        sectionsComputedAt = now
        sections = loadSections()
    }

    var body: some View {
        Menu {
            ForEach(sections) { section in
                Section(section.title) {
                    ForEach(section.items) { spec in
                        Button { onSelect(spec) } label: { Label(Self.itemTitle(spec), systemImage: spec.icon) }
                    }
                }
            }
            Divider()
            Button(action: onOpenManager) { Label("管理快捷提示词…", systemImage: "slider.horizontal.3") }
        } label: {
            HStack(spacing: 3) {
                Text("更多").font(.cfSans(11, .medium))
                Image(systemName: "chevron.down").font(.system(size: 7.5, weight: .semibold))
            }
            .foregroundStyle(hovering ? CFColor.ink : CFColor.ink2)
            .padding(.horizontal, 9)
            .frame(height: 22)
            .background(Capsule(style: .continuous).fill(hovering ? CFColor.wellStrong : CFColor.well))
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onAppear(perform: refreshSections)
        // 鼠标靠近即刷新分组（1.0s 节流）：菜单内容不随面板每次重绘重算，选中条目变化后最多 1.0s 内跟上一份最新分组。
        .onHover { hovering = $0; if $0 { refreshSections() } }
        // hover 提亮直切（零动画事务）。
        .help("更多快捷提示词 · 也可在搜索框键入 /")
        .accessibilityLabel("更多快捷提示词")
    }

    /// 菜单项文案：名称 · 落点（预览 / 置顶 / 键入 / 复制）；含运行时变量的模板按 HIG 惯例以「…」结尾，提示还需填值。
    static func itemTitle(_ spec: PromptTemplateSpec) -> String {
        spec.name + " · " + spec.delivery.badge + (PromptTemplateEngine.runtimeVariables(in: spec).isEmpty ? "" : "…")
    }
}

// MARK: - 分组筛选行（全部 + 用户自定义分组）

/// 分组筛选行：横向滚动的「全部」+ 用户分组胶囊。选中高亮（easeSnappy）、双击原地改名、拖入条目归组，
/// 右键快速「重命名 / 删除 / 管理分组与规则…」。系统内置的「全部」不可改名、不可删、不可拖入。
/// 不依赖 `AppModel`：全部经回调交由宿主接线。
struct GroupFilterTrack: View {
    let items: [SegmentItem]
    @Binding var selection: String
    /// 正在原地改名的分组 id。
    var editingID: String?
    /// 刚归入条目的分组 id：计数轻跳。
    var bumpID: String?
    let onSelect: (String) -> Void
    let onRename: (String) -> Void
    let onDelete: (String) -> Void
    let onManage: () -> Void
    let onDropClip: (String, String) -> Void
    let onCommitEdit: (String) -> Void
    let onCancelEdit: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(items) { item in
                        if item.id == editingID {
                            InlinePillEditor(
                                initialText: item.title, placeholder: "分组名…", width: 86, height: 24,
                                onCommit: onCommitEdit, onCancel: onCancelEdit
                            )
                            .padding(.horizontal, 2)
                        } else {
                            GroupFilterPill(
                                item: item, isActive: item.id == selection, isBump: item.id == bumpID,
                                onSelect: { onSelect(item.id) }, onRename: { onRename(item.id) },
                                onDelete: { onDelete(item.id) }, onManage: onManage,
                                onDrop: item.isBuiltin ? nil : { onDropClip($0, item.id) }
                            )
                            .id(item.id)
                        }
                    }
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 3)
            }
            .frame(height: 30)
            .background(Capsule(style: .continuous).fill(CFColor.well))
            .onChange(of: selection) { _, id in
                withAnimation(reduceMotion ? nil : DesignTokens.easeSnappy) { proxy.scrollTo(id) }
            }
        }
        .animation(reduceMotion ? nil : DesignTokens.ease, value: bumpID)
    }
}

/// 单枚分组胶囊：标题 + 计数；右键菜单按「系统内置 / 用户分组」区分可做的事。
private struct GroupFilterPill: View {
    let item: SegmentItem
    let isActive: Bool
    let isBump: Bool
    let onSelect: () -> Void
    let onRename: () -> Void
    let onDelete: () -> Void
    let onManage: () -> Void
    let onDrop: ((String) -> Void)?

    @State private var isTargeted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 4) {
                Text(item.title)
                    .font(.cfSans(11.5, isActive ? .semibold : .medium))
                    .foregroundStyle(isTargeted ? CFColor.blueInk : (isActive ? CFColor.ink : CFColor.ink2))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                if let count = item.count {
                    Text("\(count)")
                        .font(.cfMono(9.5, .medium))
                        .foregroundStyle(isBump ? CFColor.blue : (isTargeted ? CFColor.blueInk : CFColor.ink3))
                        .scaleEffect(isBump ? 1.3 : 1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(.horizontal, 11)
            .frame(height: 24)
            .contentShape(Capsule())
            .background {
                if isTargeted {
                    Capsule(style: .continuous).fill(CFColor.blueSoft)
                } else if isActive {
                    Capsule(style: .continuous).fill(CFColor.elevated)
                }
            }
        }
        .buttonStyle(NoChromeButtonStyle())
        .contextMenu { contextMenu }
        .simultaneousGesture(TapGesture(count: 2).onEnded { if !item.isBuiltin { onRename() } })
        .fixedSize(horizontal: true, vertical: false)
        .scaleEffect(isTargeted ? 1.04 : 1)
        .animation(reduceMotion ? nil : DesignTokens.easeSnappy, value: isTargeted)
        .animation(reduceMotion ? nil : DesignTokens.easeSnappy, value: isActive)
        .animation(reduceMotion ? nil : DesignTokens.ease, value: isBump)
        .help(item.isBuiltin ? "系统内置视图 · 不可删除" : "双击改名 · 拖入条目归组 · 右键更多")
        .onDrop(of: [UTType.plainText.identifier, UTType.utf8PlainText.identifier], isTargeted: $isTargeted) { providers in
            guard let provider = providers.first else { return false }
            provider.loadObject(ofClass: NSString.self) { object, _ in
                guard let raw = object as? String, raw.hasPrefix("clip:") else { return }
                DispatchQueue.main.async { onDrop?(String(raw.dropFirst(5))) }
            }
            return true
        }
    }

    /// 右键菜单：用户分组可重命名 / 删除（解散，条目保留且可撤销）；「全部」为系统内置，只给管理入口。
    @ViewBuilder
    private var contextMenu: some View {
        if !item.isBuiltin {
            Button("重命名「\(item.title)」") { onRename() }
            Button("删除「\(item.title)」", role: .destructive) { onDelete() }
            Divider()
        }
        Button("管理分组与规则…") { onManage() }
    }
}
