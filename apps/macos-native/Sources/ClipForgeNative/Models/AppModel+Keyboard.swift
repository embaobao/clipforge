import Foundation

// MARK: - 键盘优先工作流（分组循环、派发选择、归组浮层、感知直达）

extension AppModel {
    /// 过滤结果变化时保证当前选中条目仍在可见列表中。
    func ensureSelectionVisible() {
        let list = filteredClips
        pruneSelectionToVisible()
        guard !list.isEmpty else { return }
        if let selectedClipID, list.contains(where: { $0.id == selectedClipID }) { return }
        selectedClipID = list[0].id
        fieldIndex = 0
        companionFocusIndex = -1
        showInlineDiff = false
        if activeRunID == nil {
            dispatchResult = nil
            agentRunToken = UUID()
            runningAgent = nil
        }
        activeKey = nil
    }

    /// Tab / Shift+Tab：在「全部 / 收藏 / 用户分组」之间循环切换。
    func cycleGroupFilter(step: Int) {
        let ids = filterIDs
        setGroupFilter(KeyboardSemantics.cycledFilter(current: groupFilter, ids: ids, step: step))
    }

    /// ⌘E：展开 Companion 并进入 MD 随记编辑态。
    func openEdit() {
        companionOpen = true
        showInlineDiff = false
        companionMode = .edit
    }

    /// ⌘[ / ⌘] 或 Companion 内 ←/→：三态循环，关闭时先打开预览态。
    func cycleCompanionMode(_ delta: Int) {
        guard companionOpen else {
            companionMode = .preview
            companionOpen = true
            return
        }
        let modes = CompanionMode.allCases
        guard let index = modes.firstIndex(of: companionMode) else {
            companionMode = .preview
            return
        }
        companionMode = modes[KeyboardSemantics.cycledIndex(index, delta: delta, count: modes.count)]
    }

    /// ⌘K：打开 / 收起派发面板。
    func toggleDispatch() {
        if companionOpen && companionMode == .dispatch {
            companionOpen = false
            return
        }
        openDispatch()
    }

    /// 派发面板高亮下标越界保护。
    func clampDispatchSelection() {
        let count = DispatchOption.all.count
        selectedActionIndex = count > 0 ? min(max(selectedActionIndex, 0), count - 1) : 0
    }

    /// 派发面板 ↑/↓ 循环移动高亮动作卡片。
    func moveDispatchSelection(_ delta: Int) {
        let count = DispatchOption.all.count
        selectedActionIndex = KeyboardSemantics.cycledIndex(selectedActionIndex, delta: delta, count: count)
    }

    /// 执行派发面板当前高亮项（原子动作或外部 Agent）。
    func executeDispatchOption(at index: Int) {
        let options = DispatchOption.all
        guard options.indices.contains(index) else { return }
        selectedActionIndex = index
        switch options[index] {
        case .atomic(let action):
            runAtomicAction(action)
        case .agent(let agent):
            dispatch(to: agent)
        }
    }

    func executeSelectedDispatchOption() {
        executeDispatchOption(at: selectedActionIndex)
    }

    /// ⌘G：打开 / 关闭快速打标签 / 归组浮层；无分组时引导新建。
    func toggleGroupPicker() {
        if showGroupPicker {
            showGroupPicker = false
            return
        }
        let options = pickerOptions
        guard !options.isEmpty else {
            showToast("暂无分组 · 点筛选条右侧 + 新建")
            return
        }
        showShortcutHelp = false
        if let clip = currentClip,
           let index = options.firstIndex(where: { option in
               option.isTag
                   ? clip.tags.contains { $0.caseInsensitiveCompare(option.title) == .orderedSame }
                   : clip.groupID == option.id
           }) {
            groupPickerIndex = index
        } else {
            groupPickerIndex = 0
        }
        showGroupPicker = true
    }

    /// 归组浮层 ↑/↓ 移动选中项。
    func moveGroupPicker(_ delta: Int) {
        let count = pickerOptions.count
        guard count > 0 else { return }
        groupPickerIndex = KeyboardSemantics.cycledIndex(groupPickerIndex, delta: delta, count: count)
    }

    /// 将当前条目打标 / 归入浮层指定下标选项。
    @discardableResult
    func assignCurrentClipToPickerIndex(_ index: Int) -> Bool {
        let options = pickerOptions
        guard let clip = currentClip, options.indices.contains(index) else { return false }
        let option = options[index]
        showGroupPicker = false
        if option.isTag {
            addTag(option.title, to: clip.id)
        } else {
            assignGroup(clipID: clip.id, groupID: option.id)
        }
        return true
    }

    /// 归组浮层 1–9 数字键直达；越界不归组。
    @discardableResult
    func assignCurrentClipByShortcutKey(_ key: String) -> Bool {
        guard let index = KeyboardSemantics.groupIndex(forNumberKey: key, count: pickerOptions.count) else {
            return false
        }
        return assignCurrentClipToPickerIndex(index)
    }

    /// ⌘⇧O：直接执行当前感知条对应的动作。
    func triggerCurrentSenseAction() {
        guard let clip = currentClip, let action = KeyboardSemantics.resolveSense(clip.sense) else {
            showToast("当前条目没有可执行的感知动作")
            return
        }
        companionOpen = true
        companionMode = .dispatch
        switch action {
        case .structure:
            runAtomicAction(.structure)
            showToast("已优化提示词结构")
        case .todo:
            runAtomicAction(.todo)
            showToast("已提炼 Todo")
        case .redact:
            runAtomicAction(.redact)
            showToast("已脱敏密钥")
        case .diagnose:
            dispatch(to: .codexCLI)
        }
    }

    /// 当前高亮字段值（⇧↵ 单贴字段使用）。
    var activeFieldValue: String? {
        guard let clip = displayedCompanionClip ?? currentClip, clip.fields.indices.contains(fieldIndex) else { return nil }
        return clip.fields[fieldIndex].v
    }

    // MARK: - 详情预览态键盘焦点（提取字段 + 快捷动作连续循环）

    /// 预览态可循环高亮的项数：提取字段在前，底部快捷动作胶囊在后；无展示条目时为 0。
    var companionFocusCount: Int {
        guard let clip = displayedCompanionClip else { return 0 }
        return clip.fields.count + ClipQuickAction.allCases.count
    }

    /// 当前键盘焦点落点；下标越界（切条后字段变少）按无焦点处理。
    var companionFocusTarget: CompanionFocusTarget {
        guard companionFocusIndex >= 0, companionFocusIndex < companionFocusCount else { return .none }
        let fieldCount = displayedCompanionClip?.fields.count ?? 0
        if companionFocusIndex < fieldCount { return .field(companionFocusIndex) }
        return .action(ClipQuickAction.allCases[companionFocusIndex - fieldCount])
    }

    /// ↑↓ / JK：在提取字段与快捷动作之间连续循环高亮；落在字段上时同步 D / ⇧↵ 使用的 fieldIndex。
    func moveCompanionFocus(_ delta: Int) {
        let count = companionFocusCount
        if count == 0 || companionFocusIndex < 0 || companionFocusIndex >= count {
            // 尚未进入导航：向下从首项进入，向上从末项进入
            companionFocusIndex = count > 0 ? (delta > 0 ? 0 : count - 1) : -1
        } else {
            companionFocusIndex = KeyboardSemantics.cycledIndex(companionFocusIndex, delta: delta, count: count)
        }
        if case .field(let index) = companionFocusTarget { fieldIndex = index }
    }

    /// ⌥1–⌥4：直跑第 N 个模板胶囊（与点击胶囊同语义：一键执行，或按配置填入输入框微调）；越界返回 false。
    @discardableResult
    func runTemplateShortcut(_ number: Int) -> Bool {
        guard promptPresets.indices.contains(number - 1) else { return false }
        handlePresetClick(promptPresets[number - 1], shiftHeld: false)
        return true
    }

    /// ⌃← / ⌃→：在生成草稿版本栈间撤回 / 前进（生成中由版本栈自身拦截并提示）。
    func stepDispatchDraft(_ delta: Int) {
        if delta < 0 { previousDraft() } else { nextDraft() }
    }
}
