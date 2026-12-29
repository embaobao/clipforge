import SwiftUI
import Foundation
import AppKit

/// 主面板（468×560）：分组筛选条（`全部` + 用户分组，收藏收敛为 ★ 星标筛选）+ 可读小 Tag 动作条（⌥1–⌥4 + 原生「更多 ▾」菜单）
/// + 感知条 + 54pt 双行列表（LazyVStack，真实模式滚动懒加载）+ 极简底栏。
/// 搜索输入在紧贴面板上方的悬浮搜索胶囊（见 FloatingActionBarView），列表独占剩余垂直空间。
struct MainPanelView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var wheelPageTask: DispatchWorkItem?
    /// 「更多 ▾」菜单选中、含运行时变量待填值的模板；由 `PromptPaletteOverlay` 弹填值 popover。
    @State private var templateToFill: PromptTemplateSpec?

    var body: some View {
        let items = model.filteredClips
        GlassWindowShell(blurRadius: model.blurPx) {
            VStack(spacing: 0) {
                WindowDragHandle()
                    .frame(height: 12)
                filterBar
                actionBarTags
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
                    // 动画只挂在吐司这一棵小子树上：路由切换淡入淡出，不把整块 MainPanelView（含列表）拖进隐式动画重排。
                    .animation(reduceMotion ? nil : DesignTokens.ease, value: model.toastOnCompanion)
            }
        }
        .overlay {
            if model.showGroupPicker && !model.overlayHostOnCompanion {
                GroupPickerOverlay()
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
                    .zIndex(30)
                    // 覆盖层显隐动画就地挂载，不再扩散到整棵主面板。
                    .animation(reduceMotion ? nil : DesignTokens.ease, value: model.showGroupPicker)
            }
        }
        .overlay {
            if model.showShortcutHelp && !model.overlayHostOnCompanion {
                ShortcutHelpOverlay()
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
                    .zIndex(31)
                    .animation(reduceMotion ? nil : DesignTokens.ease, value: model.showShortcutHelp)
            }
        }
        // 快捷提示词：胶囊 `/` 前缀的紧凑列表 + 「更多 ▾」菜单的填值 popover；可见性由覆盖层自己按 `/` 前缀 / 待填值判定，不占布局。
        .overlay { PromptPaletteOverlay(filling: $templateToFill).zIndex(32) }
        .onDisappear { wheelPageTask?.cancel() }
    }

    // MARK: - 分组 / 筛选条（`全部` 系统内置 + 用户自定义分组 ≤ 4；收藏收敛为右侧 ★ 星标筛选）+ 速查 / 设置入口

    private var filterItems: [SegmentItem] {
        let active = model.groupFilter
        var items = [
            SegmentItem(id: "all", title: "全部", count: model.nativeClipsMode ? nil : model.filterCount("all"))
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
        let favOnly = model.groupFilter == "fav"
        return HStack(spacing: 6) {
            GroupFilterTrack(
                items: filterItems,
                selection: Binding(get: { model.groupFilter }, set: { model.setGroupFilter($0) }),
                editingID: model.renamingGroupID,
                bumpID: model.bumpGroupID,
                onSelect: { model.setGroupFilter($0) },
                onRename: { model.beginRenameGroup($0) },
                onDelete: { model.dissolveGroup($0) },
                onManage: openGroupSettings,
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
                IconChromeButton(systemName: "plus", help: "新建分组", size: 28) {
                    withAnimation(reduceMotion ? nil : DesignTokens.easeSnappy) { model.isCreatingGroup = true }
                }
            }
            // 星标筛选：未激活极淡线框星；只看收藏时常驻柔和琥珀底 + 实心星，再点回到全部。
            IconChromeButton(
                systemName: favOnly ? "star.fill" : "star",
                help: favOnly ? "取消只看收藏 · 回到全部" : "只看收藏 · ⌃2",
                size: 28,
                tint: favOnly ? CFColor.star : CFColor.ink3,
                hoverTint: favOnly ? CFColor.star : CFColor.ink2,
                fill: favOnly ? CFColor.amberSoft : nil
            ) {
                model.setGroupFilter(favOnly ? "all" : "fav")
            }
            // 细分隔 + 呼吸间距：左侧「分组」区（分组行 + 新建）与右侧「系统」区（速查 / 设置）各归其位，更有秩序。
            Rectangle()
                .fill(CFColor.hairline)
                .frame(width: 1, height: 14)
                .padding(.horizontal, 4)
            IconChromeButton(systemName: "questionmark.circle", help: "快捷键速查 ⌘/", size: 28) {
                model.overlayHostOnCompanion = false
                model.showGroupPicker = false
                model.showShortcutHelp.toggle()
            }
            IconChromeButton(systemName: "gearshape", help: "设置 ⌘,", size: 28) {
                NotificationCenter.default.post(name: .cfOpenSettings, object: nil)
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }

    /// 右键「管理分组与规则…」：打开设置中心并定位到「分组与规则」页。
    private func openGroupSettings() {
        model.prefsTab = .groups
        NotificationCenter.default.post(name: .cfOpenSettings, object: nil)
    }

    // MARK: - 可读小 Tag 动作条（搜索 / 筛选条正下方）

    /// ⌥1–⌥4 槽位 Tag + 原生「更多 ▾」菜单；菜单分组只在菜单出现 / 鼠标靠近时按当前选中条目的内容类型计算。
    private var actionBarTags: some View {
        SpotlightTagBar(
            slots: model.spotlightSlots,
            runningActionID: model.spotlightRunningActionID,
            loadSections: {
                let kind = model.currentClip.map { model.smartKind(for: $0) } ?? .text
                return SpotlightTagBar.menuSections(templates: model.promptTemplates, contentKind: kind)
            },
            onTriggerSlot: { model.triggerSpotlightSlot($0) },
            onSelectTemplate: { PromptPaletteOverlay.run($0, in: model, filling: $templateToFill) },
            onOpenManager: { PromptPaletteOverlay.openTemplateManager(in: model) }
        )
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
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
                    // 显隐走 easeFast（无过度滞后）；动画就挂在感知条本身，不扩散到兄弟视图。
                    .animation(reduceMotion ? nil : DesignTokens.easeFast, value: model.selectedClipID)
            }
        }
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
                                    onSaveAsPrompt: { model.saveClipAsPromptTemplate(clip) },
                                    onOpenDefault: { model.openSubject($0, with: nil) },
                                    onOCR: { model.performSmartAction(.ocr, clip: clip) },
                                    isMultiSelected: model.selectedClipIDs.contains(clip.id),
                                    density: model.listDensity
                                )
                                .id(clip.id)
                            }
                            // 触底哨兵：作为懒加载子项仅在滚入视口时实例化、滚离即销毁，
                            // 不再经 GeometryReader / preference 逐像素冒泡触发整页 body 重算。
                            ClipBottomSentinel(onVisible: startWheelPageTask, onHidden: cancelWheelPageTask)
                        }
                        .padding(.top, 4)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 6) // 6 + 行距 2 + 哨兵 1 = 原底部 8 + 哨兵 1，内容高度不变
                    }
                    .onChange(of: model.selectedClipID) { _, newValue in
                        guard let newValue else { return }
                        // 无动画即时滚到选中行（键盘连按 ↑/↓ 零动画事务、零滞后）：首条置顶（紧贴筛选条下方、不被遮挡），其余最小滚动到可见。
                        let anchor: UnitPoint? = newValue == model.filteredClips.first?.id ? .top : nil
                        proxy.scrollTo(newValue, anchor: anchor)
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 滚动到当前页首项并置顶（无动画，避免翻页跳动）。
    private func scrollToPageTop(_ proxy: ScrollViewProxy) {
        guard let first = model.filteredClips.first?.id else { return }
        proxy.scrollTo(first, anchor: .top)
    }

    /// 触底：真实模式有未加载行就追加下一批（单飞锁由 ClipFeedState 保护，哨兵连发无害；只追加到底部，绝不整页替换回顶）；
    /// 内存模式仅在还有下一页时，哨兵滚入视口后停留 220ms 才翻页并锚定新页第 1 条（快速滚过不误跳）。
    private func startWheelPageTask() {
        let native = model.nativeClipsMode
        guard (native ? model.clipFeed.hasMore : model.currentPage + 1 < model.totalPages) else { return }
        wheelPageTask?.cancel()
        let task = DispatchWorkItem { [model] in
            wheelPageTask = nil
            if native { model.loadMoreNativeClips() } else if model.currentPage + 1 < model.totalPages { model.nextPage() }
        }
        wheelPageTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + (native ? 0.0 : 0.22), execute: task)
    }

    /// 取消触底翻页（哨兵滚离视口 / 翻页后调用）。
    private func cancelWheelPageTask() {
        wheelPageTask?.cancel()
        wheelPageTask = nil
    }

    /// 行点击：⌘Click 切换多选、⇧Click 从锚点扩展区间（均不误开详情）；普通点击零延迟退出多选、选中并直接展开 / 更新右侧详情预览
    /// （首次展开落到预览态）；点击会把 key 交还主面板，故随后请求把键盘焦点归还悬浮搜索胶囊，保证点完即可直接键入筛选 / ↵ 回贴 / Space 收起。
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
        NotificationCenter.default.post(
            name: .cfFocusSearchRequest, object: nil,
            userInfo: [FocusSearchRequest.selectAllKey: false]
        )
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
        switch model.groupFilter {
        case "all": return "暂无剪贴记录"
        case "fav": return "还没有收藏的条目"
        default: return "该分组暂无条目"
        }
    }

    // MARK: - 极简底栏

    /// 当前选中条目的可打开对象（与 ⌘O 同一判定：链接 / 附件 / 正文本地路径），有则底栏亮显「⌘O 打开」。
    /// 仅在底栏求值一次：`OpenTargets.subject` 含首行拆解与 http 正则，不进 `body` 顶层，避免列表滚动 / 行选择 / 打字筛选时随整棵视图重算。
    private var footerOpenSubject: OpenSubject? {
        guard let clip = model.currentClip else { return nil }
        // O(1) 快速特征预筛：既无附件 / 元数据链接，正文又不含 http、`/`、`~` 的纯文本行直接跳过路径与正则解析。
        guard clip.filePaths.isEmpty == false || clip.imageFile != nil || clip.url != nil
            || clip.content.contains("http") || clip.content.contains("/") || clip.content.contains("~") else { return nil }
        return OpenTargets.subject(for: clip)
    }

    private var footer: some View {
        let subject = footerOpenSubject
        return HStack(spacing: 0) {
            if model.nativeClipsMode {
                // 无限窗口：未全部加载时显示「已加载 N / 总数」，否则只显示总数；追加中轻显「加载中…」。
                Text(model.nativeClips.count < model.totalClips ? "已加载 \(model.nativeClips.count) / \(model.totalClips)" : "\(model.totalClips) 条")
                    .font(.cfSans(10.5))
                    .foregroundStyle(CFColor.ink3)
                if model.clipFeed.isLoadingMore {
                    Text("加载中…")
                        .font(.cfSans(10.5))
                        .foregroundStyle(CFColor.ink3.opacity(0.75))
                        .padding(.leading, 6)
                }
            } else {
                Text("\(model.totalClips) 条")
                    .font(.cfSans(10.5))
                    .foregroundStyle(CFColor.ink3)
                if model.currentPage > 0 {
                    Text("第 \(model.currentPage + 1) 页")
                        .font(.cfMono(10))
                        .foregroundStyle(CFColor.ink3.opacity(0.75))
                        .padding(.leading, 6)
                }
            }
            Spacer(minLength: 6)
            HStack(spacing: 10) {
                // 当前条目可打开（链接 / 文件）时亮显「⌘O 打开」：不必背快捷键，一眼知道这条能直接打开。
                if subject != nil {
                    FooterHint(keys: "⌘O", label: "打开", highlighted: true)
                }
                FooterHint(keys: "↵", label: "粘贴")
                FooterHint(keys: "Space", label: "预览")
                FooterHint(keys: "⌘/", label: "速查")
            }
            .animation(reduceMotion ? nil : DesignTokens.easeFast, value: subject != nil)
        }
        .padding(.horizontal, 14)
        .frame(height: DesignTokens.footHeight)
        .background(LinearGradient(colors: [CFColor.well, Color.clear], startPoint: .bottom, endPoint: .top))
    }
}

// MARK: - 子视图

/// 筛选栏右侧的轻量工具图标钮：默认 ink2 → ink、well → wellStrong；可指定常态 / hover 图标色与常驻底色（星标激活态）。
private struct IconChromeButton: View {
    let systemName: String
    let help: String
    /// 边长：默认与原搜索槽等高（38），筛选栏内用 28 与分组胶囊行齐平。
    var size: CGFloat = DesignTokens.searchHeight
    /// 常态图标色 / hover 图标色：缺省 ink2 → ink；星标未激活用更淡的 ink3 → ink2，激活时常驻琥珀 star。
    var tint: Color = CFColor.ink2
    var hoverTint: Color = CFColor.ink
    /// 常驻底色（星标激活态的柔和琥珀底）；缺省跟随 hover 取 well / wellStrong。
    var fill: Color? = nil
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(hovering ? hoverTint : tint)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: size, height: size)
                .background {
                    let shape = RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                    ZStack {
                        shape.fill(fill ?? (hovering ? CFColor.wellStrong : CFColor.well))
                        if hovering, fill != nil { shape.fill(CFColor.hover) }
                    }
                }
        }
        .buttonStyle(PressScaleStyle(scale: 0.94))
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : DesignTokens.easeSnappy, value: hovering)
        // 图标色 / 常驻底色切换（星标激活 ⇄ 未激活）用无过冲弹簧过渡，同时驱动 SF Symbol replace 动画。
        .animation(reduceMotion ? nil : .spring(duration: 0.24, bounce: 0), value: tint)
        .help(help)
    }
}

private struct FooterHint: View {
    let keys: String
    let label: String
    /// 亮显（当前条目可直接执行的动作）：苹果蓝加粗，与常驻提示拉开层级。
    var highlighted = false

    var body: some View {
        HStack(spacing: 3) {
            KeyCap(keys)
            if highlighted {
                Text(label)
                    .fontWeight(.semibold)
                    .foregroundStyle(CFColor.blueInk)
            } else {
                Text(label)
            }
        }
    }
}

/// 列表触底哨兵（LazyVStack 末项）：滚入视口即上报可见、滚离即上报隐藏，替代逐像素 preference 冒泡。
private struct ClipBottomSentinel: View {
    let onVisible: () -> Void
    let onHidden: () -> Void

    var body: some View {
        Color.clear
            .frame(height: 1)
            .onAppear(perform: onVisible)
            .onDisappear(perform: onHidden)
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
