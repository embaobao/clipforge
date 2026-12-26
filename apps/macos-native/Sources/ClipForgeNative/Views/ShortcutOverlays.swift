import SwiftUI

// MARK: - 单列快捷键速查浮层（⌘/）

private struct ShortcutHelpItem: Identifiable {
    let keys: String
    let label: String
    var id: String { "\(keys)|\(label)" }
}

private struct ShortcutHelpGroup: Identifiable {
    let title: String
    let items: [ShortcutHelpItem]
    var id: String { title }
}

/// ⌘/ 快捷键速查：通透毛玻璃浮层、单列清晰分组、整齐键帽与低饱和说明，Esc / ✕ 关闭。
struct ShortcutHelpOverlay: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    private static let groups: [ShortcutHelpGroup] = [
        ShortcutHelpGroup(title: "导航与筛选", items: [
            ShortcutHelpItem(keys: "Click / 双击", label: "单击展开详情 · 双击回贴"),
            ShortcutHelpItem(keys: "↑ ↓", label: "上下切条"),
            ShortcutHelpItem(keys: "⌘Click", label: "多选 / 取消选中"),
            ShortcutHelpItem(keys: "⇧Click / ⇧↑↓", label: "扩展区间多选"),
            ShortcutHelpItem(keys: "⌘A", label: "全选当前页（列表态）"),
            ShortcutHelpItem(keys: "Esc", label: "优先退出多选"),
            ShortcutHelpItem(keys: "PgUp / PgDn", label: "上一页 / 下一页"),
            ShortcutHelpItem(keys: "⌃↑↓ / ⌥↑↓", label: "上一页 / 下一页"),
            ShortcutHelpItem(keys: "⌘↑↓", label: "上一页 / 下一页（对齐老版）"),
            ShortcutHelpItem(keys: "↑↓ 触底", label: "自动翻页并锚定新页第 1 条"),
            ShortcutHelpItem(keys: "← / →", label: "无搜索词时翻页"),
            ShortcutHelpItem(keys: "Tab / ⇧Tab", label: "切换分组"),
            ShortcutHelpItem(keys: "⌃1–9", label: "直达分组（1 全部 / 2 收藏）"),
            ShortcutHelpItem(keys: "#标签", label: "搜索框内高级筛选"),
            ShortcutHelpItem(keys: "F / ⌘F", label: "聚焦搜索"),
            ShortcutHelpItem(keys: "Space", label: "预览开关"),
            ShortcutHelpItem(keys: "⌘[ / ⌘]", label: "预览 · 编辑 · 优化")
        ]),
        ShortcutHelpGroup(title: "剪贴板动作", items: [
            ShortcutHelpItem(keys: "↵", label: "粘贴当前条"),
            ShortcutHelpItem(keys: "⌘1–9", label: "粘贴当前页第 N 条"),
            ShortcutHelpItem(keys: "⌘C", label: "复制当前条"),
            ShortcutHelpItem(keys: "⌘O", label: "打开链接 / 文件（默认应用）"),
            ShortcutHelpItem(keys: "⌘⇧F", label: "收藏 / 取消收藏"),
            ShortcutHelpItem(keys: "⌘G", label: "打标签 / 归组"),
            ShortcutHelpItem(keys: "⌘⌫", label: "删除条目（跳过收藏）"),
            ShortcutHelpItem(keys: "⌥1–4", label: "悬浮条：总结提炼 / 优化 Agent 提示词 / 智能动作")
        ]),
        ShortcutHelpGroup(title: "详情页", items: [
            ShortcutHelpItem(keys: "1 / 2 / 3", label: "预览 · 编辑 · 优化"),
            ShortcutHelpItem(keys: "↑↓ / J K", label: "在字段与快捷动作间移动"),
            ShortcutHelpItem(keys: "↵", label: "执行高亮项（未高亮则粘贴）"),
            ShortcutHelpItem(keys: "T / O / F", label: "翻译 / 图片 OCR / 收藏"),
            ShortcutHelpItem(keys: "G / E / A", label: "归组 · 编辑 · AI 优化"),
            ShortcutHelpItem(keys: "⌘C / ⇧↵", label: "复制全文 / 纯文本回贴"),
            ShortcutHelpItem(keys: "⌘O", label: "打开链接 / 文件 · 打开方式"),
            ShortcutHelpItem(keys: "⌥1–4", label: "直跑前 4 个模板（优化态）"),
            ShortcutHelpItem(keys: "⌘↵ / ⌘C / ⌘R", label: "回贴 / 复制结果 / 撤回重来"),
            ShortcutHelpItem(keys: "⌃← / ⌃→", label: "切换生成草稿版本"),
            ShortcutHelpItem(keys: "Esc", label: "停止 → 清空 → 收起详情")
        ]),
        ShortcutHelpGroup(title: "更多", items: [
            ShortcutHelpItem(keys: "⌘E", label: "编辑正文"),
            ShortcutHelpItem(keys: "⌘S", label: "保存到本地库"),
            ShortcutHelpItem(keys: "⌘K", label: "优化当前内容"),
            ShortcutHelpItem(keys: "⌘↵", label: "回贴优化结果"),
            ShortcutHelpItem(keys: "⌘⇧P", label: "悬浮参考当前条"),
            ShortcutHelpItem(keys: "自定义热键", label: "设置 → 通用与热键 录制并热注册"),
            ShortcutHelpItem(keys: "⌘, / ⌘/", label: "设置 / 速查")
        ])
    ]

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .overlay { CFColor.glassTint(blur: 42).opacity(0.72) }
                .clipShape(RoundedRectangle(cornerRadius: DesignTokens.rWindow, style: .continuous))
                .contentShape(Rectangle())
                .onTapGesture { close() }

            VStack(alignment: .leading, spacing: 10) {
                header
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 13) {
                        ForEach(Self.groups) { group in
                            VStack(alignment: .leading, spacing: 2) {
                                SectionLabel(group.title)
                                    .padding(.bottom, 3)
                                ForEach(group.items) { item in
                                    HStack(spacing: 10) {
                                        Text(item.keys)
                                            .font(.cfMono(9.5, .medium))
                                            .foregroundStyle(CFColor.ink2)
                                            .lineLimit(1)
                                            .frame(width: 88, height: 20)
                                            .background {
                                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                    .fill(CFColor.well)
                                                    .overlay {
                                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                            .strokeBorder(CFColor.hairline, lineWidth: 0.5)
                                                    }
                                            }
                                        Text(item.label)
                                            .font(.cfSans(11.5))
                                            .foregroundStyle(CFColor.ink2)
                                            .lineLimit(1)
                                        Spacer(minLength: 0)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.bottom, 2)
                }
            }
            .padding(16)
            .frame(width: 356)
            .frame(maxHeight: 536)
            .background {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(CFColor.elevated.opacity(0.74))
                    }
                    .shadow(color: CFColor.shadowWinAmbient, radius: 22, x: 0, y: 12)
                    .shadow(color: CFColor.shadowWinNear, radius: 5, x: 0, y: 2)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(CFColor.topHighlight.opacity(0.75), lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .scaleEffect(appeared ? 1 : 0.97)
            .opacity(appeared ? 1 : 0)
        }
        .onAppear {
            if reduceMotion {
                appeared = true
            } else {
                withAnimation(DesignTokens.ease) { appeared = true }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("快捷键速查")
                    .font(.cfSans(15, .semibold))
                    .tracking(-0.2)
                    .foregroundStyle(CFColor.ink)
                Text("克制高频动作 · 全程键盘可达")
                    .font(.cfSans(10.5))
                    .foregroundStyle(CFColor.ink3)
            }
            Spacer(minLength: 4)
            KeyCap("Esc")
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(CFColor.ink2)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(CFColor.well))
            }
            .buttonStyle(PressScaleStyle(scale: 0.92))
            .help("关闭 Esc")
        }
    }

    private func close() {
        model.showShortcutHelp = false
    }
}

// MARK: - 快速归组浮层（⌘G）

/// 打标签 / 归组浮层：通透毛玻璃单卡片，数字 1–9 直达或 ↑/↓ + ↵ 打标 / 归组。
struct GroupPickerOverlay: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .overlay { CFColor.glassTint(blur: 42).opacity(0.55) }
                .clipShape(RoundedRectangle(cornerRadius: DesignTokens.rWindow, style: .continuous))
                .contentShape(Rectangle())
                .onTapGesture { model.showGroupPicker = false }

            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    Text("打标签 / 归组")
                        .font(.cfSans(12.5, .semibold))
                        .foregroundStyle(CFColor.ink)
                    Spacer(minLength: 4)
                    KeyCap("Esc")
                }
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 4) {
                            ForEach(Array(model.pickerOptions.enumerated()), id: \.element.id) { index, option in
                                groupRow(index: index, option: option)
                                    .id(option.id)
                            }
                        }
                    }
                    .frame(maxHeight: 240)
                    .onChange(of: model.groupPickerIndex) { _, newIndex in
                        let options = model.pickerOptions
                        guard options.indices.contains(newIndex) else { return }
                        withAnimation(reduceMotion ? nil : DesignTokens.easeFast) {
                            proxy.scrollTo(options[newIndex].id, anchor: .center)
                        }
                    }
                }
                Text("1–9 直达 · ↑↓ 选择 · ↵ 打标 / 归组")
                    .font(.cfSans(10.5))
                    .foregroundStyle(CFColor.ink3)
            }
            .padding(14)
            .frame(width: 280)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(CFColor.elevated.opacity(0.72))
                    }
                    .shadow(color: CFColor.shadowWinAmbient, radius: 18, x: 0, y: 10)
                    .shadow(color: CFColor.shadowWinNear, radius: 4, x: 0, y: 2)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(CFColor.topHighlight.opacity(0.7), lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private func groupRow(index: Int, option: ClipPickerOption) -> some View {
        let isSelected = index == model.groupPickerIndex
        let isCurrent: Bool = {
            guard let clip = model.currentClip else { return false }
            return option.isTag
                ? clip.tags.contains { $0.caseInsensitiveCompare(option.title) == .orderedSame }
                : clip.groupID == option.id
        }()
        return Button {
            _ = model.assignCurrentClipToPickerIndex(index)
        } label: {
            HStack(spacing: 8) {
                if index < 9 {
                    KeyCap("\(index + 1)")
                } else {
                    Text("·")
                        .font(.cfMono(10))
                        .foregroundStyle(CFColor.ink3)
                        .frame(width: 19)
                }
                Text(option.isTag ? "#\(option.title)" : option.title)
                    .font(.cfSans(12, isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? CFColor.blueInk : CFColor.ink)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if isCurrent {
                    Text("当前")
                        .font(.cfMono(9, .medium))
                        .foregroundStyle(CFColor.blue)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 31)
            .background {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isSelected ? CFColor.blueSoft : CFColor.well.opacity(0.65))
            }
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(NoChromeButtonStyle())
        .onHover { hovering in
            if hovering { model.groupPickerIndex = index }
        }
        .animation(reduceMotion ? nil : DesignTokens.easeFast, value: isSelected)
    }
}
