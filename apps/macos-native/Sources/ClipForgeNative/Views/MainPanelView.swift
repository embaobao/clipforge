import SwiftUI
import Foundation
import AppKit

/// 主面板（468×560）：搜索槽 + 用户分组筛选条 + 54pt 双行列表（LazyVStack）+ 极简翻页底栏。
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
                multiSelectBar
                footer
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
                    prompt: Text("搜索全部剪贴板，或输入 #标签 / #代码 / #图片…").foregroundColor(CFColor.ink3)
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
            }
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(searchFocused ? CFColor.blue.opacity(0.28) : CFColor.hairline, lineWidth: 1)
                    .allowsHitTesting(false)
            }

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

    // MARK: - 用户分组筛选条（全部 · 收藏 + 用户自定义分组；#标签 走搜索框高级筛选）

    private var filterItems: [SegmentItem] {
        let active = model.groupFilter
        var items = [
            SegmentItem(id: "all", title: "全部", count: model.nativeClipsMode ? nil : model.filterCount("all")),
            SegmentItem(id: "fav", title: "收藏", count: model.nativeClipsMode ? nil : model.filterCount("fav"))
        ]
        items += model.visibleGroups.map { group in
            SegmentItem(
                id: group.id,
                title: group.name,
                count: (!model.nativeClipsMode && active == group.id) ? model.filterCount(group.id) : nil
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
                    placeholder: "新分组…",
                    width: 86,
                    height: 26,
                    onCommit: { name in
                        model.isCreatingGroup = false
                        _ = model.createGroup(named: name)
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
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, clip in
                                ClipRowView(
                                    clip: clip,
                                    isActive: clip.id == model.selectedClipID,
                                    shortcutNumber: index < 9 ? index + 1 : nil,
                                    showsPriorityHint: model.isGlobalSearch
                                        && model.hasPriorityFilter
                                        && !model.isClipInPriorityGroup(clip),
                                    onTap: { handleRowTap(clip) },
                                    onPreview: {
                                        model.clearSelection()
                                        model.openPreview(clipID: clip.id)
                                    },
                                    onToggleFavorite: { model.toggleFavorite(clipID: clip.id) },
                                    onCopy: { model.copyClipAndToast(clip) },
                                    onDelete: { _ = model.deleteClip(clip.id) },
                                    onPastePlainText: { model.requestPasteClip(clip, plainText: true) },
                                    isMultiSelected: model.selectedClipIDs.contains(clip.id),
                                    density: model.listDensity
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

    /// 行点击：⌘Click 切换多选、⇧Click 从锚点扩展区间，普通点击退出多选并选中单条。
    private func handleRowTap(_ clip: ClipItem) {
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            model.toggleSelection(id: clip.id)
        } else if flags.contains(.shift) {
            model.extendSelection(to: clip.id)
        } else {
            model.clearSelection()
            model.selectClip(clip.id, openCompanion: false)
        }
    }

    /// 多选操作条：仅在有选中条目时浮出，不遮挡搜索栏。
    @ViewBuilder
    private var multiSelectBar: some View {
        Group {
            if !model.selectedClipIDs.isEmpty {
                MultiSelectBar()
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(reduceMotion ? nil : DesignTokens.easeFast, value: model.selectedClipIDs.isEmpty)
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "doc.on.clipboard")
                .font(.system(size: 22, weight: .regular))
                .foregroundStyle(CFColor.ink3)
            Text(emptyTitle)
                .font(.cfSans(12.5, .medium))
                .foregroundStyle(CFColor.ink2)
            Text("复制任意文本、链接或代码，即自动收录")
                .font(.cfSans(10.5))
                .foregroundStyle(CFColor.ink3)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyTitle: String {
        if !model.query.isEmpty { return "没有匹配的条目" }
        return model.groupFilter == "all" ? "暂无剪贴记录" : "该分组暂无条目"
    }

    // MARK: - 极简底栏

    private var footer: some View {
        HStack(spacing: 0) {
            Text("\(model.totalClips) 条")
                .font(.cfSans(10.5))
                .foregroundStyle(CFColor.ink3)
            Spacer(minLength: 6)
            PagerControl(
                page: model.currentPage + 1,
                totalPages: model.totalPages,
                canPrev: model.currentPage > 0,
                canNext: model.currentPage + 1 < model.totalPages,
                onPrev: { model.prevPage() },
                onNext: { model.nextPage() }
            )
            Spacer(minLength: 6)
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

/// 极简翻页控件：`‹ 1 / 27 ›`，边界置灰不可点。
private struct PagerControl: View {
    let page: Int
    let totalPages: Int
    let canPrev: Bool
    let canNext: Bool
    let onPrev: () -> Void
    let onNext: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            Button(action: onPrev) {
                Text("‹")
                    .font(.cfSans(15, .medium))
                    .foregroundStyle(canPrev ? CFColor.ink2 : CFColor.ink3.opacity(0.4))
                    .frame(width: 18, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(NoChromeButtonStyle())
            .disabled(!canPrev)
            .help("上一页 PgUp / ←")
            Text("\(page) / \(totalPages)")
                .font(.cfMono(10.5, .medium))
                .foregroundStyle(CFColor.ink2)
                .lineLimit(1)
                .fixedSize()
            Button(action: onNext) {
                Text("›")
                    .font(.cfSans(15, .medium))
                    .foregroundStyle(canNext ? CFColor.ink2 : CFColor.ink3.opacity(0.4))
                    .frame(width: 18, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(NoChromeButtonStyle())
            .disabled(!canNext)
            .help("下一页 PgDn / →")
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
        .help("新建分组")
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

