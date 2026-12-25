import SwiftUI
import AppKit

/// 剪贴板单行：数字角标 + 类型微章 + 标题 / 极简元数据 + 应用图标（hover 显示完整应用名）。
struct ClipRowView: View {
    let clip: ClipItem
    let isActive: Bool
    /// 当前页前 9 行的 ⌘1–9 数字角标；其余行为 nil。
    let shortcutNumber: Int?
    /// 全局搜索且存在当前分组优先级时，非当前分组结果展示极淡提示。
    let showsPriorityHint: Bool
    let onTap: () -> Void
    let onPreview: () -> Void
    let onToggleFavorite: () -> Void
    let onCopy: () -> Void
    let onDelete: () -> Void
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 与内置筛选重复的标签名：元数据行只展示真正额外的自定义标签。
    private static let builtinTagAliases: Set<String> = [
        "收藏", "fav", "favorite", "star",
        "代码", "code",
        "链接", "link", "url",
        "文本", "text"
    ]

    var body: some View {
        HStack(spacing: 8) {
            shortcutBadge
            Text(clip.kindBadge)
                .font(.cfMono(8.5, .semibold))
                .tracking(0.5)
                .foregroundStyle(isActive ? CFColor.blueInk : CFColor.ink2)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(width: 40, height: 20)
                .background {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(isActive ? CFColor.blueSoft : CFColor.well)
                }

            VStack(alignment: .leading, spacing: 2) {
                Text(clip.title)
                    .font(.cfSans(13, .medium))
                    .tracking(-0.12)
                    .foregroundStyle(CFColor.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                metaLine
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            trailingAccessory
                .frame(width: 46, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .frame(height: DesignTokens.rowHeight)
        .background {
            RoundedRectangle(cornerRadius: DesignTokens.rRow, style: .continuous)
                .fill(isActive ? CFColor.wellStrong : (isHovered ? CFColor.hover : Color.clear))
        }
        .contentShape(RoundedRectangle(cornerRadius: DesignTokens.rRow, style: .continuous))
        .onHover { isHovered = $0 }
        .onTapGesture(count: 2, perform: onPreview)
        .onTapGesture(perform: onTap)
        .help(clip.app)
        .contextMenu {
            Button("预览") { onPreview() }
            Button(clip.isFavorite ? "取消收藏" : "收藏") { onToggleFavorite() }
            Button("复制") { onCopy() }
            Divider()
            Button("删除", role: .destructive) { onDelete() }
                .disabled(clip.isFavorite)
        }
        .onDrag {
            NSItemProvider(object: "clip:\(clip.id)" as NSString)
        }
        .animation(reduceMotion ? nil : DesignTokens.easeFast, value: isHovered)
        .animation(reduceMotion ? nil : DesignTokens.easeFast, value: isActive)
    }

    /// 当前页前 9 行显示等宽低饱和数字角标，空位保持对齐稳定。
    @ViewBuilder
    private var shortcutBadge: some View {
        if let shortcutNumber {
            Text("\(shortcutNumber)")
                .font(.cfMono(10, .medium))
                .foregroundStyle(isActive ? CFColor.ink2 : CFColor.ink3)
                .frame(width: 12, alignment: .center)
        } else {
            Color.clear
                .frame(width: 12, height: 1)
        }
    }

    /// 极简元数据行：16pt 应用图标 + 时间 + 敏感点 + 自定义标签 + 非当前分组提示。
    private var metaLine: some View {
        HStack(spacing: 5) {
            Image(nsImage: AppIconCache.shared.icon(for: clip.app))
                .resizable()
                .interpolation(.high)
                .frame(width: 16, height: 16)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .help(clip.app)
            Text(clip.time)
                .font(.cfSans(11))
                .foregroundStyle(CFColor.ink3)
                .lineLimit(1)
                .truncationMode(.tail)
            if clip.isSensitive {
                HStack(spacing: 3) {
                    Circle()
                        .fill(CFColor.amber)
                        .frame(width: 4, height: 4)
                    Text("敏感")
                        .font(.cfSans(10.5, .medium))
                        .foregroundStyle(CFColor.amber)
                }
                .fixedSize()
            }
            if let tag = customTag {
                Text("#\(tag)")
                    .font(.cfSans(11))
                    .foregroundStyle(CFColor.ink2)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            if showsPriorityHint {
                Text("其他分组")
                    .font(.cfSans(10))
                    .foregroundStyle(CFColor.ink3)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
    }

    private var customTag: String? {
        clip.tags.first { !Self.builtinTagAliases.contains($0.lowercased()) }
    }

    @ViewBuilder
    private var trailingAccessory: some View {
        if isHovered {
            HStack(spacing: 2) {
                RowActionButton(systemName: "eye", help: "预览") { onPreview() }
                RowActionButton(
                    systemName: clip.isFavorite ? "star.fill" : "star",
                    tint: clip.isFavorite ? CFColor.star : CFColor.ink2,
                    help: clip.isFavorite ? "取消收藏 ⌘⇧F" : "收藏 ⌘⇧F"
                ) { onToggleFavorite() }
            }
        } else if clip.isFavorite {
            Text("★")
                .font(.system(size: 11))
                .foregroundStyle(CFColor.star)
        }
    }
}

/// 行内 hover 图标按钮（预览 / 收藏）。
private struct RowActionButton: View {
    let systemName: String
    var tint: Color = CFColor.ink2
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(hovering ? CFColor.ink : tint)
                .frame(width: 22, height: 22)
                .background(Circle().fill(hovering ? CFColor.wellStrong : Color.clear))
        }
        .buttonStyle(NoChromeButtonStyle())
        .onHover { hovering = $0 }
        .animation(DesignTokens.easeFast, value: hovering)
        .help(help)
    }
}
