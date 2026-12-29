import SwiftUI
import AppKit

/// 剪贴板单行：克制数字角标 + 图标位（真实应用图标 / 图片缩略图 / 真实文件图标）+ 标题 / 极简元数据（类型 SF Symbol + 时间）。
/// 单击零延迟立即选中并展开详情预览；双击（`RowTapTracker` 0.28s 时间窗手动判定，不叠用 `.onTapGesture(count: 2)`）直接回贴该条。
/// 右键「移入分组…」子菜单直接列出用户分组，1 次点击即归组。
struct ClipRowView: View {
    let clip: ClipItem
    let isActive: Bool
    /// 当前页前 9 行的 ⌘1–9 数字角标；其余行为 nil。
    let shortcutNumber: Int?
    /// 全局搜索且存在当前分组优先级时，非当前分组结果展示极淡提示。
    let showsPriorityHint: Bool
    let onTap: () -> Void
    /// 双击同一行（0.28s 内再次点击）：直接回贴该条目。
    let onDoubleTap: () -> Void
    let onPreview: () -> Void
    let onToggleFavorite: () -> Void
    let onCopy: () -> Void
    let onDelete: () -> Void
    /// 右键「粘贴为纯文本」回调（由 MainPanelView 注入）。
    var onPastePlainText: (() -> Void)? = nil
    /// 右键「复制文件路径」回调（文件条目）。
    var onCopyFilePaths: (() -> Void)? = nil
    /// 右键「复制图片」回调（单张图片文件条目：在真文件之外另存为真图片）。
    var onCopyImage: (() -> Void)? = nil
    /// 右键「在 Finder 显示」回调（图片 / 文件条目）。
    var onRevealInFinder: (() -> Void)? = nil
    /// 右键「存为快捷提示词」回调（由 MainPanelView 注入：预填草稿并打开设置页编排器）。
    var onSaveAsPrompt: (() -> Void)? = nil
    /// hover「打开」小圆钮回调：链接 → 默认浏览器、文件 / 文件夹 → 默认应用（与 ⌘O 同语义，宿主负责失败提示）。
    var onOpenDefault: ((OpenSubject) -> Void)? = nil
    /// hover「OCR」小圆钮回调（图片条目）。
    var onOCR: (() -> Void)? = nil
    /// 是否位于多选集合（浅蓝高亮 + 细描边）。
    var isMultiSelected: Bool = false
    /// 列表密度：舒适 54pt / 紧凑 42pt，实时生效。
    var density: ListDensity = .comfortable
    @State private var isHovered = false
    /// 单击 / 双击节律状态（按行独立）。
    @State private var taps = RowTapTracker()

    /// 与内置筛选重复的标签名：元数据行只展示真正额外的自定义标签。
    private static let builtinTagAliases: Set<String> = [
        "收藏", "fav", "favorite", "star",
        "代码", "code",
        "链接", "link", "url",
        "文本", "text"
    ]

    var body: some View {
        HStack(spacing: 9) {
            shortcutBadge
            leadingIcon
            VStack(alignment: .leading, spacing: 2) {
                Text(clip.title)
                    .font(.cfSans(13, isActive ? .semibold : .medium))
                    .tracking(-0.12)
                    .foregroundStyle(CFColor.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                metaLine
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // hover 小圆钮按条目类型与数量自然伸展；标题在左侧弹性区内自行截断，绝不被挤歪。
            trailingAccessory
        }
        .padding(.horizontal, 12)
        .frame(height: density.rowHeight)
        .background {
            // 空闲行（未选中 / 未 hover / 未多选）不铺透明圆角底：省掉一层无意义的形状绘制。
            if let fill = rowBackground {
                RoundedRectangle(cornerRadius: DesignTokens.rRow, style: .continuous)
                    .fill(fill)
            }
        }
        .overlay {
            if isMultiSelected {
                RoundedRectangle(cornerRadius: DesignTokens.rRow, style: .continuous)
                    .strokeBorder(CFColor.blue.opacity(0.35), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: DesignTokens.rRow, style: .continuous))
        .onHover { isHovered = $0 }
        // 只挂单击手势：零延迟立即选中；双击由 RowTapTracker 以 0.28s 时间窗手动判定。
        .onTapGesture(perform: handleTap)
        .contextMenu {
            Button("预览") { onPreview() }
            Button(clip.isFavorite ? "取消收藏" : "收藏") { onToggleFavorite() }
            RowGroupSubmenu(clip: clip)
            Button(copyTitle) { onCopy() }
            if clip.imageFile != nil, !clip.filePaths.isEmpty {
                Button("复制图片") { onCopyImage?() }
            }
            if !clip.filePaths.isEmpty {
                Button("复制文件路径") { onCopyFilePaths?() }
            }
            if clip.imageFile != nil || !clip.filePaths.isEmpty {
                Button("在 Finder 显示") { onRevealInFinder?() }
            }
            Button("粘贴为纯文本") { onPastePlainText?() }
            Divider()
            Button("存为快捷提示词") { onSaveAsPrompt?() }
            // O(1) 快速特征预筛：`OpenTargets.subject` 的三条分支（附件路径 / 正文首行 `~`·`/` 路径 / http 链接）全部依赖下列特征之一，
            // 纯文本行直接走 Agent 子段；SwiftUI 构建每行视图时都会求值本闭包，省掉逐行的首行拆解与 http 正则。
            if mayHaveOpenSubject, OpenTargets.subject(for: clip) != nil {
                Divider()
                OpenWithMenuItems(clip: clip)
            } else {
                AgentSessionMenuItems(clip: clip)
            }
            Divider()
            Button("删除", role: .destructive) { onDelete() }
                .disabled(clip.isFavorite)
        }
        .onDrag {
            NSItemProvider(object: "clip:\(clip.id)" as NSString)
        }
        // hover 高亮 / 选中 / 多选全部直切不挂动画（如 Alfred / Raycast / Spotlight 零延迟）：键盘连按 ↑/↓ 每按一次只改两行背景，
        // 鼠标快速扫过 10 行也不会同时启动 10 个 CoreAnimation 事务。
    }

    /// 是否可能存在可打开对象（与 `OpenTargets.subject` 的判定特征严格同源的超集）：供右键菜单 O(1) 预筛。
    private var mayHaveOpenSubject: Bool {
        !clip.filePaths.isEmpty || clip.imageFile != nil || clip.url != nil
            || clip.content.contains("http") || clip.content.contains("/") || clip.content.contains("~")
    }

    /// 行背景优先级：多选浅蓝 > 当前行 > hover > 无（空闲行返回 nil，不建图层）。
    private var rowBackground: Color? {
        if isMultiSelected { return CFColor.blueSoft }
        if isActive { return CFColor.wellStrong }
        if isHovered { return CFColor.hover }
        return nil
    }

    /// 当前页前 9 行显示 14pt 极轻等宽数字角标，空位保持对齐稳定。
    @ViewBuilder
    private var shortcutBadge: some View {
        if let shortcutNumber {
            Text("\(shortcutNumber)")
                .font(.cfMono(9.5, .medium))
                .foregroundStyle(isActive ? CFColor.ink2 : CFColor.ink3.opacity(0.85))
                .frame(width: 14, alignment: .center)
        } else {
            Color.clear
                .frame(width: 14, height: 1)
        }
    }

    /// 图标位：图片 / 文件条目渲染缩略图或真实文件图标，其余保持 18pt 真实应用图标。
    @ViewBuilder
    private var leadingIcon: some View {
        if clip.imageFile != nil || !clip.filePaths.isEmpty {
            ClipAttachmentIcon(clip: clip)
        } else {
            RowAppIcon(app: clip.app)
        }
    }

    /// 零延迟单击：立即选中并展开详情预览；同一行 0.28s 内再次点击判定为双击并直接回贴。⌘ / ⇧ 多选点击恒为单击。
    private func handleTap() {
        let modified = !NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty
        if taps.register(now: ProcessInfo.processInfo.systemUptime, modified: modified) {
            onDoubleTap()
        } else {
            onTap()
        }
    }

    /// 右键「复制」文案与实际写入形态一致（文件优先于图片）：文件 → 复制文件，图片 → 复制图片。
    private var copyTitle: String {
        if !clip.filePaths.isEmpty { return "复制文件" }
        return clip.imageFile != nil ? "复制图片" : "复制"
    }

    /// 极简元数据行：类型 SF Symbol + 文件存在性 / 父目录 + 时间 + 敏感标记 + 自定义标签 + 非当前分组提示。
    private var metaLine: some View {
        HStack(spacing: 5) {
            ClipTypeGlyph(kind: clip.kindBadge)
            if !clip.filePaths.isEmpty {
                ClipFileStatusLabel(paths: clip.filePaths)
                    .layoutPriority(-1)
            }
            Text(clip.time)
                .font(.cfSans(11))
                .foregroundStyle(CFColor.ink3)
                .lineLimit(1)
                .truncationMode(.tail)
            if clip.isSensitive {
                HStack(spacing: 3) {
                    Image(systemName: "lock.shield")
                        .font(.system(size: 9.5, weight: .medium))
                    Text("敏感")
                        .font(.cfSans(10.5, .medium))
                }
                .foregroundStyle(CFColor.amber)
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
                // 类型感知直达钮：有链接 → 浏览器打开；有文件 / 本地路径 → 默认应用打开；图片 → OCR。一眼知道这条能做什么。
                if let url = linkURL {
                    RowActionButton(systemName: "safari", help: "浏览器打开 ⌘O") { openDefault(.url(url)) }
                }
                if let path = localPath {
                    RowActionButton(systemName: "folder", help: "默认应用 / Finder 打开 ⌘O") { openDefault(.path(path)) }
                }
                if clip.imageFile != nil {
                    RowActionButton(systemName: "text.viewfinder", help: "OCR 识别 · 详情 O") { onOCR?() }
                }
                RowActionButton(systemName: "eye", help: "详情预览 Space") { onPreview() }
                RowActionButton(
                    systemName: clip.isFavorite ? "star.fill" : "star",
                    tint: clip.isFavorite ? CFColor.star : CFColor.ink2,
                    help: clip.isFavorite ? "取消收藏 ⌘⇧F" : "收藏 ⌘⇧F"
                ) { onToggleFavorite() }
            }
        } else if clip.isFavorite {
            // 非 hover 态只留一枚柔和低饱和小星表明收藏态，不与标题争视线。
            Image(systemName: "star.fill")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(CFColor.star.opacity(0.85))
                .frame(width: 22, height: 22)
        }
    }

    /// 链接条目的可打开 URL：元数据 URL 或正文首个 http(s) 链接（与右键「打开」同一判定）。
    private var linkURL: URL? {
        guard let link = clip.url ?? AppModel.firstURL(in: clip.content) else { return nil }
        return URL(string: link)
    }

    /// 文件条目的可打开路径：附件路径（文件 → 图片）或正文中的本地路径（形态判定；不存在时由打开流程明确提示）。
    private var localPath: String? {
        clip.filePaths.first ?? clip.imageFile ?? ClipAttachments.localPath(in: clip.content, mustExist: false)
    }

    /// 打开小圆钮：宿主注入 `onOpenDefault`（可提示失败原因）；未注入时直接走系统默认打开，失败以系统提示音反馈。
    private func openDefault(_ subject: OpenSubject) {
        if let onOpenDefault {
            onOpenDefault(subject)
        } else if OpenTargets.openDefault(subject) != nil {
            NSSound.beep()
        }
    }
}

/// 剪贴类型微标：极轻 SF Symbol + 短中文替代英文缩写块；普通纯文本不渲染，保留留白。
struct ClipTypeGlyph: View {
    let kind: String
    var showsLabel: Bool = true

    var body: some View {
        if let meta = Self.meta(for: kind) {
            HStack(spacing: 3) {
                Image(systemName: meta.symbol)
                    .font(.system(size: 9.5, weight: .medium))
                if showsLabel {
                    Text(meta.label)
                        .font(.cfSans(10.5, .regular))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(CFColor.ink3)
            .fixedSize()
        }
    }

    /// 类型 → SF Symbol 与短中文标签；普通纯文本返回 nil（列表不留多余图标）。
    static func meta(for kind: String) -> (symbol: String, label: String)? {
        switch kind.uppercased() {
        case "CODE": return ("chevron.left.forwardslash.chevron.right", "代码")
        case "LINK": return ("link", "链接")
        case "IMG", "IMAGE": return ("photo", "图片")
        case "FILE": return ("doc", "文件")
        case "JSON": return ("curlybraces", "JSON")
        case "MD", "MARKDOWN": return ("number", "Markdown")
        default: return nil
        }
    }
}

/// 右键「移入分组…」子菜单：直接列出用户分组，1 次点击即归组（当前分组带勾，已归组条目可一键移出）。
/// 只在菜单弹出时才创建并订阅模型（与 `OpenWithMenuItems` 同款），列表行本身零额外订阅、零重绘。
private struct RowGroupSubmenu: View {
    let clip: ClipItem
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let groups = model.groups
        if !groups.isEmpty {
            Menu("移入分组…") {
                ForEach(groups) { group in
                    Button {
                        model.assignGroup(clipID: clip.id, groupID: group.id)
                    } label: {
                        if clip.groupID == group.id {
                            Label(group.name, systemImage: "checkmark")
                        } else {
                            Text(group.name)
                        }
                    }
                }
                if clip.groupID != nil {
                    Divider()
                    Button("移出分组") { model.assignGroup(clipID: clip.id, groupID: nil) }
                }
            }
        }
    }
}

/// 行内 hover 图标按钮（打开 / OCR / 预览 / 收藏）。
private struct RowActionButton: View {
    let systemName: String
    var tint: Color = CFColor.ink2
    let help: String
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
        .animation(reduceMotion ? nil : DesignTokens.easeFast, value: hovering)
        .help(help)
    }
}

/// 行首应用图标：构造时同步读一次内存缓存（命中零 I/O、首帧直出），未命中经 `AppIconCache.loadIconAsync`
/// 后台解析后只更新一次 `@State`；行 body 内绝不同步扫盘或遍历运行中应用。
private struct RowAppIcon: View {
    let app: String
    @State private var icon: NSImage?

    init(app: String) {
        self.app = app
        _icon = State(initialValue: AppIconCache.shared.cachedIcon(for: app))
    }

    var body: some View {
        Group {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 18, height: 18)
                    .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
            } else {
                Color.clear.frame(width: 18, height: 18)
            }
        }
        .task(id: app) {
            guard icon == nil else { return }
            icon = await AppIconCache.shared.loadIconAsync(for: app)
        }
        .help(app)
    }
}
