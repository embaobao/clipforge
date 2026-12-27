import SwiftUI
import AppKit

// MARK: - 浮层共用质感（速查 / 归组）

/// 浮层背板：细腻毛玻璃 + 轻暗遮罩（浅色 0.12 / 深色 0.30），铺满宿主面板圆角区域；点击任意处关闭。
private struct OverlayScrim: View {
    let onDismiss: () -> Void

    /// 背板轻暗遮罩：把底下列表柔化退后，卡片得以浮起。
    private static let tint = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor.black.withAlphaComponent(0.30)
            : NSColor.black.withAlphaComponent(0.12)
    })

    var body: some View {
        Rectangle()
            .fill(.ultraThinMaterial)
            .overlay { Self.tint }
            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.rWindow, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture(perform: onDismiss)
    }
}

/// 浮层卡片质感：毛玻璃 + `elevated 0.96` 背板、圆角 18、顶边 0.5pt 渐隐高光、极轻浮层投影；绝无硬边框。
private struct OverlayCardChrome: ViewModifier {
    static let radius: CGFloat = 18

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay {
                        RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                            .fill(CFColor.elevated.opacity(0.96))
                    }
                    .shadow(color: CFColor.shadowFloating, radius: 16, x: 0, y: 10)
            }
            .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(colors: [CFColor.topHighlight, Color.clear], startPoint: .top, endPoint: .bottom),
                        lineWidth: 0.5
                    )
                    .allowsHitTesting(false)
            }
            .contentShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
    }
}

/// 入场动效：`scaleEffect(appeared ? 1 : 0.96)` + `opacity` 配合 `spring(duration: 0.24, bounce: 0)`，严格尊重 reduceMotion；
/// 退场由宿主（MainPanelView / CompanionView）的 transition 统一处理，背景 / ✕ / Esc 三条路径一致。
private struct OverlayEntrance: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(appeared ? 1 : 0.96)
            .opacity(appeared ? 1 : 0)
            .onAppear {
                if reduceMotion {
                    appeared = true
                } else {
                    withAnimation(.spring(duration: 0.24, bounce: 0)) { appeared = true }
                }
            }
    }
}

private extension View {
    /// 套上浮层卡片质感。
    func overlayCardChrome() -> some View { modifier(OverlayCardChrome()) }

    /// 套上浮层入场动效。
    func overlayEntrance() -> some View { modifier(OverlayEntrance()) }
}

/// 浮层右上角关闭圆钮：悬停加深、按下轻缩。
private struct OverlayCloseButton: View {
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(hovering ? CFColor.ink : CFColor.ink2)
                .frame(width: 20, height: 20)
                .background(Circle().fill(hovering ? CFColor.wellStrong : CFColor.well))
        }
        .buttonStyle(PressScaleStyle(scale: 0.9))
        .onHover { hovering = $0 }
        .animation(DesignTokens.easeFast, value: hovering)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// 速查键帽行：每颗键帽独立成帽（如 `["⌘", "⇧", "F"]`），统一 5pt 圆角 + 等宽字 + 柔和底色，
/// 顶边 0.5pt 高光与 0.5pt 落影给出克制的立体感；整行左对齐保证各列键帽整齐成栏。
private struct ShortcutKeyRow: View {
    let keys: [String]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                Text(key)
                    .font(.cfMono(9, .medium))
                    .foregroundStyle(CFColor.ink)
                    .lineLimit(1)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 18, minHeight: 18)
                    .background {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(CFColor.wellStrong)
                            .shadow(color: CFColor.shadowKey, radius: 0.5, x: 0, y: 0.5)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(
                                LinearGradient(colors: [CFColor.keyHighlight, Color.clear], startPoint: .top, endPoint: .bottom),
                                lineWidth: 0.5
                            )
                            .allowsHitTesting(false)
                    }
            }
        }
    }
}

// MARK: - 快捷键速查（⌘/）

/// 一行速查项：`keys` 为依次排列的独立键帽，`label` 为简洁中文说明。
private struct ShortcutHelpItem {
    let keys: [String]
    let label: String
}

/// 一组速查项；组标题走 `SectionLabel` 大写小标。
private struct ShortcutHelpGroup {
    let title: String
    let items: [ShortcutHelpItem]
}

/// ⌘/ 快捷键速查：轻暗遮罩上的双列分组卡片——左列「导航与筛选 / 剪贴板动作」、右列「详情页 / 快捷模板与系统」，
/// 立体键帽整齐左对齐、说明克制一行；Esc / ✕ / 点击背板丝滑收起。
struct ShortcutHelpOverlay: View {
    @EnvironmentObject private var model: AppModel

    /// 键帽栏固定宽度：最宽一行（`PgUp` `PgDn` 双帽）约 66pt，留 4pt 余量。
    private static let keyColumnWidth: CGFloat = 70

    private static let leftColumn: [ShortcutHelpGroup] = [
        ShortcutHelpGroup(title: "导航与筛选", items: [
            ShortcutHelpItem(keys: ["↑", "↓"], label: "上下切换条目"),
            ShortcutHelpItem(keys: ["⌘", "点按"], label: "多选 / 取消多选"),
            ShortcutHelpItem(keys: ["⇧", "点按"], label: "连续区间多选"),
            ShortcutHelpItem(keys: ["⌘", "A"], label: "全选当前页"),
            ShortcutHelpItem(keys: ["Esc"], label: "优先退出多选"),
            ShortcutHelpItem(keys: ["PgUp", "PgDn"], label: "上一页 / 下一页"),
            ShortcutHelpItem(keys: ["Tab"], label: "切换分组"),
            ShortcutHelpItem(keys: ["⌃", "1–9"], label: "直达分组"),
            ShortcutHelpItem(keys: ["F"], label: "聚焦搜索"),
            ShortcutHelpItem(keys: ["#"], label: "#标签 高级筛选")
        ]),
        ShortcutHelpGroup(title: "剪贴板动作", items: [
            ShortcutHelpItem(keys: ["↵"], label: "回贴当前条"),
            ShortcutHelpItem(keys: ["⌘", "1–9"], label: "粘贴第 N 条"),
            ShortcutHelpItem(keys: ["⌘", "C"], label: "复制当前条"),
            ShortcutHelpItem(keys: ["⌘", "O"], label: "打开链接 / 文件"),
            ShortcutHelpItem(keys: ["⌘", "⇧", "F"], label: "收藏 / 取消收藏"),
            ShortcutHelpItem(keys: ["⌘", "G"], label: "打标签 / 归组"),
            ShortcutHelpItem(keys: ["⌘", "⌫"], label: "删除条目"),
            ShortcutHelpItem(keys: ["⌥", "1–4"], label: "搜索下方动作标签")
        ])
    ]

    private static let rightColumn: [ShortcutHelpGroup] = [
        ShortcutHelpGroup(title: "详情页", items: [
            ShortcutHelpItem(keys: ["1", "2", "3"], label: "预览 / 编辑 / 优化"),
            ShortcutHelpItem(keys: ["Space"], label: "开关详情预览"),
            ShortcutHelpItem(keys: ["↑", "↓"], label: "移动焦点"),
            ShortcutHelpItem(keys: ["↵"], label: "执行高亮项"),
            ShortcutHelpItem(keys: ["T", "O", "F"], label: "翻译 / OCR / 收藏"),
            ShortcutHelpItem(keys: ["G", "E", "A"], label: "归组 / 编辑 / 优化"),
            ShortcutHelpItem(keys: ["⇧", "↵"], label: "纯文本回贴"),
            ShortcutHelpItem(keys: ["⌘", "R"], label: "重来一版"),
            ShortcutHelpItem(keys: ["⌃←", "⌃→"], label: "切换生成版本"),
            ShortcutHelpItem(keys: ["Esc"], label: "停止 / 清空 / 收起")
        ]),
        ShortcutHelpGroup(title: "快捷模板与系统", items: [
            ShortcutHelpItem(keys: ["更多 ▾"], label: "模板下拉菜单"),
            ShortcutHelpItem(keys: ["★"], label: "右上角收藏筛选"),
            ShortcutHelpItem(keys: ["⌘", "E"], label: "编辑正文"),
            ShortcutHelpItem(keys: ["⌘", "S"], label: "保存到本地库"),
            ShortcutHelpItem(keys: ["⌘", "K"], label: "优化当前内容"),
            ShortcutHelpItem(keys: ["⌘", "↵"], label: "回贴优化结果"),
            ShortcutHelpItem(keys: ["⌘", "⇧", "P"], label: "悬浮参考当前条"),
            ShortcutHelpItem(keys: ["⌘,", "⌘/"], label: "设置 / 速查")
        ])
    ]

    var body: some View {
        ZStack {
            OverlayScrim { close() }
            VStack(alignment: .leading, spacing: 12) {
                header
                // 双列按设计一屏放得下；更窄宿主 / 极端字号下退化为纵向滚动，绝不裁切。
                ViewThatFits(in: .vertical) {
                    grid
                    ScrollView(.vertical, showsIndicators: false) { grid }
                }
                footer
            }
            .padding(14)
            .overlayCardChrome()
            .overlayEntrance()
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
    }

    private var grid: some View {
        HStack(alignment: .top, spacing: 14) {
            column(Self.leftColumn)
            column(Self.rightColumn)
        }
    }

    private func column(_ groups: [ShortcutHelpGroup]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(groups, id: \.title) { group in
                VStack(alignment: .leading, spacing: 4) {
                    SectionLabel(group.title)
                        .padding(.bottom, 2)
                    ForEach(Array(group.items.enumerated()), id: \.offset) { _, item in
                        HStack(spacing: 8) {
                            ShortcutKeyRow(keys: item.keys)
                                .frame(width: Self.keyColumnWidth, alignment: .leading)
                            Text(item.label)
                                .font(.cfSans(10.5))
                                .foregroundStyle(CFColor.ink2)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("快捷键速查")
                .font(.cfSans(14, .semibold))
                .tracking(-0.2)
                .foregroundStyle(CFColor.ink)
            Text("⌘/")
                .font(.cfMono(10, .medium))
                .foregroundStyle(CFColor.ink3)
            Spacer(minLength: 4)
            ShortcutKeyRow(keys: ["Esc"])
            OverlayCloseButton(help: "关闭 Esc") { close() }
        }
    }

    private var footer: some View {
        Text("自定义热键：设置 › 通用与热键")
            .font(.cfSans(10))
            .foregroundStyle(CFColor.ink3)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func close() {
        model.showShortcutHelp = false
    }
}

// MARK: - 快速归组浮层（⌘G）

/// 打标签 / 归组浮层：与速查同款卡片质感；按 1–9 直达、↑↓ 选择、↵ 打标 / 归组，底部「+ 新建分组」复用主面板内联新建。
struct GroupPickerOverlay: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            OverlayScrim { model.showGroupPicker = false }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("打标签 / 归组")
                        .font(.cfSans(14, .semibold))
                        .tracking(-0.2)
                        .foregroundStyle(CFColor.ink)
                    Spacer(minLength: 4)
                    ShortcutKeyRow(keys: ["Esc"])
                    OverlayCloseButton(help: "关闭 Esc") { model.showGroupPicker = false }
                }
                list
                footer
            }
            .padding(14)
            .frame(width: 308)
            .overlayCardChrome()
            .overlayEntrance()
        }
    }

    /// 选项列表：一屏放得下就贴内容高度；超出才在 256pt 内滚动并跟随键盘选中项。
    private var list: some View {
        ViewThatFits(in: .vertical) {
            VStack(spacing: 4) { optionRows }
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 4) { optionRows }
                }
                .onChange(of: model.groupPickerIndex) { _, newIndex in
                    let options = model.pickerOptions
                    guard options.indices.contains(newIndex) else { return }
                    withAnimation(reduceMotion ? nil : DesignTokens.easeFast) {
                        proxy.scrollTo(options[newIndex].id, anchor: .center)
                    }
                }
            }
        }
        .frame(maxHeight: 256)
    }

    @ViewBuilder
    private var optionRows: some View {
        ForEach(Array(model.pickerOptions.enumerated()), id: \.element.id) { index, option in
            groupRow(index: index, option: option)
                .id(option.id)
        }
    }

    /// 底部：新建分组入口 + 键位说明（按 1–9 直达 / ↑↓ 选择 / ↵ 打标 / 归组）。
    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Rectangle()
                .fill(CFColor.hairline)
                .frame(height: 0.5)
            HStack(spacing: 8) {
                Button(action: startCreatingGroup) {
                    HStack(spacing: 3) {
                        Image(systemName: "plus")
                            .font(.system(size: 9, weight: .semibold))
                        Text("新建分组")
                            .font(.cfSans(11, .semibold))
                    }
                    .foregroundStyle(CFColor.blueInk)
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background(Capsule(style: .continuous).fill(CFColor.blueSoft))
                }
                .buttonStyle(PressScaleStyle(scale: 0.95))
                .help("收起浮层，在主面板分组条里新建分组")
                Spacer(minLength: 4)
                Text("按 1–9 直达 · ↑↓ 选择 · ↵ 打标 / 归组")
                    .font(.cfSans(10))
                    .foregroundStyle(CFColor.ink3)
                    .lineLimit(1)
            }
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
                    ShortcutKeyRow(keys: ["\(index + 1)"])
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

    /// 新建分组：复用主面板分组条的内联新建（`isCreatingGroup`），先收起浮层避免两层输入抢键。
    private func startCreatingGroup() {
        model.showGroupPicker = false
        model.isCreatingGroup = true
    }
}
