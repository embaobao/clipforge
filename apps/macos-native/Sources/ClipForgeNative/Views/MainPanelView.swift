import SwiftUI
import Foundation
import AppKit

/// 主面板（468×560）：搜索槽 + 用户分组筛选条 + 54pt 双行列表（LazyVStack）+ 极简翻页底栏。
struct MainPanelView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searchFocused: Bool
    @State private var wheelPageTask: DispatchWorkItem?
    @State private var isAtBottom = false

    var body: some View {
        let items = model.filteredClips
        GlassWindowShell(blurRadius: model.blurPx) {
            VStack(spacing: 0) {
                WindowDragHandle()
                    .frame(height: 12)
                searchArea
                filterBar
                SmartActionStrip()
                senseBar
                clipList(items)
                multiSelectBar
                footer
            }
        }
        .overlay(alignment: .bottom) {
            // 吐司单面板路由：仅当 Companion 不是 key 窗口时在主面板渲染（与 Companion 互斥，绝不重复）
            if !model.toastOnCompanion {
                UndoToastBanner()
                    .padding(.horizontal, 16)
                    .padding(.bottom, DesignTokens.footHeight + 10)
            }
        }
        .animation(reduceMotion ? nil : DesignTokens.ease, value: model.toastOnCompanion)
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
        .onDisappear { wheelPageTask?.cancel() }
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
                GeometryReader { geo in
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
                                        onDoubleTap: { model.requestPasteClip(clip) },
                                        onPreview: {
                                            model.clearSelection()
                                            model.openPreview(clipID: clip.id)
                                        },
                                        onToggleFavorite: { model.toggleFavorite(clipID: clip.id) },
                                        onCopy: { model.copyClipAndToast(clip) },
                                        onDelete: { _ = model.deleteClip(clip.id) },
                                        onPastePlainText: { model.requestPasteClip(clip, plainText: true) },
                                        onCopyFilePaths: { model.copyFilePaths(clip) },
                                        onCopyImage: { model.copyClip(clip, form: .image) },
                                        onRevealInFinder: { model.revealClipInFinder(clip) },
                                        isMultiSelected: model.selectedClipIDs.contains(clip.id),
                                        density: model.listDensity
                                    )
                                    .id(clip.id)
                                }
                            }
                            .padding(.top, 4)
                            .padding(.horizontal, 8)
                            .padding(.bottom, 8)
                            // 触底哨兵：滚到底部停留 220ms 才触发翻页，避免快速滚动误跳。
                            Color.clear
                                .frame(height: 1)
                                .background {
                                    GeometryReader { inner in
                                        Color.clear.preference(
                                            key: ClipBottomOffsetKey.self,
                                            value: inner.frame(in: .named("cfClipScroll")).maxY
                                        )
                                    }
                                }
                        }
                        .coordinateSpace(name: "cfClipScroll")
                        .onPreferenceChange(ClipBottomOffsetKey.self) { bottom in
                            handleBottomOffset(bottom, viewport: geo.size.height, items: items)
                        }
                        .onChange(of: model.selectedClipID) { _, newValue in
                            guard let newValue else { return }
                            if newValue == model.filteredClips.first?.id {
                                proxy.scrollTo(newValue, anchor: .top)
                            } else {
                                withAnimation(reduceMotion ? nil : DesignTokens.easeFast) {
                                    proxy.scrollTo(newValue)
                                }
                            }
                        }
                        .onChange(of: model.currentPage) { _, _ in
                            cancelWheelPageTask()
                            scrollToPageTop(proxy)
                        }
                        .onReceive(NotificationCenter.default.publisher(for: .cfScrollToTop)) { _ in
                            scrollToPageTop(proxy)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 滚动到当前页首项并置顶（无动画，避免翻页跳动）。
    private func scrollToPageTop(_ proxy: ScrollViewProxy) {
        guard let first = model.filteredClips.first?.id else { return }
        proxy.scrollTo(first, anchor: .top)
    }

    /// 列表触底检测：仅在满页且还有下一页时，停留 220ms 后翻页并锚定新页第 1 条。
    private func handleBottomOffset(_ bottom: CGFloat, viewport: CGFloat, items: [ClipItem]) {
        guard items.count == model.pageSize,
              model.currentPage + 1 < model.totalPages,
              viewport > 0 else {
            cancelWheelPageTask()
            return
        }
        guard bottom > 0 && bottom <= viewport + 2 else {
            cancelWheelPageTask()
            return
        }
        guard !isAtBottom else { return }
        isAtBottom = true
        wheelPageTask?.cancel()
        let task = DispatchWorkItem { [model] in
            wheelPageTask = nil
            guard model.currentPage + 1 < model.totalPages else { return }
            model.nextPage()
        }
        wheelPageTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: task)
    }

    /// 取消触底翻页并解除锁定（离底 / 翻页后调用）。
    private func cancelWheelPageTask() {
        wheelPageTask?.cancel()
        wheelPageTask = nil
        isAtBottom = false
    }

    /// 行点击：⌘Click 切换多选、⇧Click 从锚点扩展区间（均不误开详情）；普通点击零延迟退出多选、选中并直接展开 / 更新右侧详情预览
    /// （首次展开落到预览态）；点击若意外夺走搜索框焦点则立即还给搜索框，保证点完即可直接键入筛选 / ↵ 回贴 / Space 收起。
    private func handleRowTap(_ clip: ClipItem) {
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            model.toggleSelection(id: clip.id)
        } else if flags.contains(.shift) {
            model.extendSelection(to: clip.id)
        } else {
            let wasOpen = model.companionOpen
            model.clearSelection()
            model.selectClip(clip.id, openCompanion: true)
            if !wasOpen { model.companionMode = .preview }
        }
        if !searchFocused { searchFocused = true }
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
            if model.currentPage > 0 {
                Text("第 \(model.currentPage + 1) 页")
                    .font(.cfMono(10))
                    .foregroundStyle(CFColor.ink3.opacity(0.75))
                    .padding(.leading, 6)
            }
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

/// 列表底部偏移 preference：判断滚动容器是否真正触底。
private struct ClipBottomOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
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

