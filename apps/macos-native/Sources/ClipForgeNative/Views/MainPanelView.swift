import SwiftUI
import Foundation
import AppKit

/// 主面板（468×560）：搜索槽 + 自适应标签筛选条 + 54pt 双行列表（LazyVStack）+ 极简底栏。
struct MainPanelView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searchFocused: Bool

    var body: some View {
        let items = model.filteredClips
        GlassWindowShell(blurRadius: model.blurPx) {
            VStack(spacing: 0) {
                WindowDragHandle()
                    .frame(height: 12)
                searchArea
                filterBar
                senseBar
                clipList(items)
                footer(count: items.count)
            }
        }
        .overlay(alignment: .bottom) {
            UndoToastBanner()
                .padding(.horizontal, 16)
                .padding(.bottom, DesignTokens.footHeight + 10)
        }
        .overlay {
            if model.showGroupPicker && !model.overlayHostOnCompanion {
                GroupPickerOverlay()
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
                    .zIndex(30)
            }
        }
        .overlay {
            if model.showShortcutHelp && !model.overlayHostOnCompanion {
                ShortcutHelpOverlay()
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
                    .zIndex(31)
            }
        }
        .animation(reduceMotion ? nil : DesignTokens.ease, value: model.showShortcutHelp)
        .animation(reduceMotion ? nil : DesignTokens.ease, value: model.showGroupPicker)
        .onAppear {
            DispatchQueue.main.async { searchFocused = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: .cfFocusSearchRequest)) { note in
            let selectAll = note.userInfo?[FocusSearchRequest.selectAllKey] as? Bool ?? false
            searchFocused = false
            DispatchQueue.main.async {
                searchFocused = true
                guard selectAll else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
                    (NSApp.keyWindow?.firstResponder as? NSTextView)?.selectAll(nil)
                }
            }
        }
    }

    // MARK: - 搜索槽（放大镜 + 搜索框 + 设置 / 速查）

    private var searchArea: some View {
        HStack(spacing: 7) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(CFColor.ink3)
                TextField(
                    "",
                    text: $model.query,
                    prompt: Text("搜索剪贴板，或输入 #标签 / #收藏 / #代码…").foregroundColor(CFColor.ink3)
                )
                .textFieldStyle(.plain)
                .font(.cfSans(13.5, .regular))
                .tracking(-0.13)
                .foregroundStyle(CFColor.ink)
                .focused($searchFocused)
            }
            .padding(.horizontal, 12)
            .frame(height: DesignTokens.searchHeight)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(searchFocused ? CFColor.elevated : CFColor.well)
                    .shadow(color: searchFocused ? CFColor.shadowSoft : Color.clear, radius: 4, x: 0, y: 2)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(CFColor.blueSoft, lineWidth: 3)
                    .padding(-3)
                    .opacity(searchFocused ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .animation(reduceMotion ? nil : DesignTokens.ease, value: searchFocused)

            IconChromeButton(systemName: "gearshape", help: "设置 ⌘,") {
                NotificationCenter.default.post(name: .cfOpenSettings, object: nil)
            }
            IconChromeButton(systemName: "questionmark.circle", help: "快捷键速查 ⌘/") {
                model.overlayHostOnCompanion = false
                model.showGroupPicker = false
                model.showShortcutHelp.toggle()
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }

    // MARK: - 标签快速筛选条

    private var filterItems: [SegmentItem] {
        let active = model.groupFilter
        var items = [
            SegmentItem(id: "all", title: "全部", count: nil),
            SegmentItem(id: "fav", title: "收藏", count: model.filterCount("fav")),
            SegmentItem(id: "code", title: "代码", count: active == "code" ? model.filterCount("code") : nil),
            SegmentItem(id: "link", title: "链接", count: active == "link" ? model.filterCount("link") : nil),
            SegmentItem(id: "text", title: "文本", count: active == "text" ? model.filterCount("text") : nil)
        ]
        items += model.visibleTagOptions.map { tag in
            let id = "tag:\(tag)"
            return SegmentItem(id: id, title: "#\(tag)", count: active == id ? model.filterCount(id) : nil)
        }
        items += model.groups.map { group in
            SegmentItem(
                id: group.id,
                title: group.name,
                count: active == group.id ? model.filterCount(group.id) : nil
            )
        }
        return items
    }

    private var filterBar: some View {
        HStack(spacing: 6) {
            SlidingSegmentTrack(
                items: filterItems,
                selection: Binding(get: { model.groupFilter }, set: { model.setGroupFilter($0) }),
                editingID: model.renamingGroupID,
                bumpID: model.bumpGroupID,
                onSelect: { model.setGroupFilter($0) },
                onDoubleClick: { model.beginRenameGroup($0) },
                onDropClip: { clipID, filterID in model.assignClip(clipID: clipID, toFilter: filterID) },
                onCommitEdit: { model.commitRenameGroup(name: $0) },
                onCancelEdit: { model.cancelRenameGroup() }
            )
            if model.isCreatingGroup {
                InlinePillEditor(
                    initialText: "",
                    placeholder: "新标签…",
                    width: 86,
                    height: 26,
                    onCommit: { name in
                        model.isCreatingGroup = false
                        model.createTagFilter(named: name)
                    },
                    onCancel: { model.isCreatingGroup = false }
                )
            } else {
                AddGroupCircleButton { model.isCreatingGroup = true }
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }

    // MARK: - 智能感知条

    @ViewBuilder
    private var senseBar: some View {
        Group {
            if let clip = model.currentClip, let sense = clip.sense {
                SenseBarView(sense: sense) { model.activateSense(sense) }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 4)
                    .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            }
        }
        .animation(reduceMotion ? nil : DesignTokens.ease, value: model.selectedClipID)
    }

    // MARK: - 列表

    private func clipList(_ items: [ClipItem]) -> some View {
        Group {
            if items.isEmpty {
                emptyState
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 2) {
                            ForEach(items) { clip in
                                ClipRowView(
                                    clip: clip,
                                    isActive: clip.id == model.selectedClipID,
                                    onTap: { model.selectClip(clip.id, openCompanion: false) },
                                    onPreview: { model.openPreview(clipID: clip.id) },
                                    onToggleFavorite: { model.toggleFavorite(clipID: clip.id) },
                                    onCopy: { model.copyClipAndToast(clip) },
                                    onDelete: { _ = model.deleteClip(clip.id) }
                                )
                                .id(clip.id)
                            }
                        }
                        .padding(.top, 4)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 8)
                    }
                    .onChange(of: model.selectedClipID) { _, newValue in
                        guard let newValue else { return }
                        withAnimation(reduceMotion ? nil : DesignTokens.easeFast) {
                            proxy.scrollTo(newValue)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "doc.on.clipboard")
                .font(.system(size: 22, weight: .regular))
                .foregroundStyle(CFColor.ink3)
            Text(model.query.isEmpty && model.groupFilter == "all" ? "暂无剪贴记录" : "没有匹配的条目")
                .font(.cfSans(12.5, .medium))
                .foregroundStyle(CFColor.ink2)
            Text("复制任意文本、链接或代码，即自动收录")
                .font(.cfSans(10.5))
                .foregroundStyle(CFColor.ink3)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 极简底栏

    private func footer(count: Int) -> some View {
        HStack(spacing: 0) {
            Text("\(count) 条")
                .font(.cfSans(10.5))
                .foregroundStyle(CFColor.ink3)
            Spacer()
            HStack(spacing: 10) {
                FooterHint(keys: "↵", label: "粘贴")
                FooterHint(keys: "Space", label: "预览")
                FooterHint(keys: "⌘/", label: "速查")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: DesignTokens.footHeight)
        .background(LinearGradient(colors: [CFColor.well, Color.clear], startPoint: .bottom, endPoint: .top))
    }
}

// MARK: - 子视图

private struct IconChromeButton: View {
    let systemName: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(hovering ? CFColor.ink : CFColor.ink2)
                .frame(width: DesignTokens.searchHeight, height: DesignTokens.searchHeight)
                .background {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(hovering ? CFColor.wellStrong : CFColor.well)
                }
        }
        .buttonStyle(PressScaleStyle(scale: 0.94))
        .onHover { hovering = $0 }
        .animation(DesignTokens.easeFast, value: hovering)
        .help(help)
    }
}

private struct FooterHint: View {
    let keys: String
    let label: String

    var body: some View {
        HStack(spacing: 3) {
            KeyCap(keys)
            Text(label)
        }
    }
}

private struct AddGroupCircleButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(hovering ? CFColor.ink : CFColor.ink2)
                .frame(width: 28, height: 28)
                .background(Circle().fill(hovering ? CFColor.wellStrong : CFColor.well))
        }
        .buttonStyle(PressScaleStyle(scale: 0.92))
        .onHover { hovering = $0 }
        .animation(DesignTokens.easeFast, value: hovering)
        .help("新建标签")
    }
}

private struct SenseBarView: View {
    let sense: SenseHint
    let onTap: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(sense.text)
                .font(.cfSans(11.5))
                .foregroundStyle(sense.warn ? CFColor.amber : CFColor.blueInk)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button(action: onTap) {
                Text(sense.cta)
                    .font(.cfSans(11, .semibold))
                    .foregroundStyle(sense.warn ? CFColor.amber : CFColor.blueInk)
                    .lineLimit(1)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(CFColor.elevated)
                            .shadow(color: CFColor.shadowSoft, radius: 4, x: 0, y: 2)
                    }
            }
            .buttonStyle(PressScaleStyle(scale: 0.95))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(sense.warn ? CFColor.amberSoft : CFColor.blueSoft)
        }
    }
}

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

private struct ClipRowView: View {
    let clip: ClipItem
    let isActive: Bool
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
        HStack(spacing: 10) {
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

    /// 干净元数据行：来源应用 · 时间 + 克制敏感点 + 最多一个自定义标签。
    private var metaLine: some View {
        HStack(spacing: 6) {
            Text("\(clip.app) · \(clip.time)")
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
        }
    }

    private var customTag: String? { clip.tags.first { !Self.builtinTagAliases.contains($0.lowercased()) } }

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
