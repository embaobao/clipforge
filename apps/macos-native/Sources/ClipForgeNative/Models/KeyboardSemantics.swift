import Foundation
import AppKit

/// 键盘焦点场景：区分主面板搜索框、行内分组输入、Companion 多行编辑器与派发输入框。
enum FocusKind: Equatable, Sendable {
    case none
    case searchField
    case inlineGroupEditor
    case multiLineEditor
    case dispatchInput

    /// 行内分组编辑、多行编辑器与派发输入框需要保留方向键 / 回车 / 空格 / ⌘C。
    var reservesTextKeys: Bool {
        self == .inlineGroupEditor || self == .multiLineEditor || self == .dispatchInput
    }
}

/// 键盘 Esc 的逐级退回结果。
enum EscapeAction: Equatable, Sendable {
    case closeShortcutHelp
    case closeGroupPicker
    case clearSearch
    case clearMultiSelection
    case closeInlineDiff
    case endInlineEditor
    case endNoteEditor
    case closeCompanion
    case hidePanels
}

/// 判断 Esc 行为所需的纯状态。
struct EscapeState: Equatable, Sendable {
    var focus: FocusKind = .none
    var searchQuery: String = ""
    var companionOpen: Bool = false
    var inlineDiffOpen: Bool = false
    var shortcutHelpOpen: Bool = false
    var groupPickerOpen: Bool = false
    /// 多选态：Esc 优先退出多选，再退回搜索词 / Companion / 主面板。
    var multiSelectionActive: Bool = false
}

/// 搜索框 Space 的语义：有文字时输入空格，空时开关 Companion 预览。
enum SpaceAction: Equatable, Sendable {
    case passThrough
    case togglePreview
}

/// ⌘C 的语义：搜索框有选区 / 多行编辑时保留原生复制，否则复制当前条目。
enum CommandCAction: Equatable, Sendable {
    case passThrough
    case copyCurrentClip
}

/// 「问 AI / 派发」输入框的键盘路由结果。
enum DispatchInputRoute: Equatable, Sendable {
    case cancelRun
    case clearPrompt
    case closeCompanion
    case submit
    case pasteResult
    case saveResult
    case copyResult
    case copyClip
    case passThrough
}

/// 感知条直达动作类别。
enum SenseActionKind: Equatable, Sendable {
    case structure
    case todo
    case redact
    case diagnose
}

/// 派发面板中的可选项：4 个原子动作 + 6 个外部 Agent（含真实 omp ACP / pi CLI）。
enum DispatchOption: Equatable, Sendable {
    case atomic(AtomicAction)
    case agent(ExternalAgent)

    static let all: [DispatchOption] =
        AtomicAction.allCases.map { .atomic($0) } +
        ExternalAgent.allCases.map { .agent($0) }
}

/// 纯键盘语义：焦点分类、Esc 状态机、循环索引与快捷键边界判定，便于单测覆盖。
enum KeyboardSemantics {
    /// 根据窗口与焦点状态判定文本输入场景。
    static func resolveFocus(
        windowIsMain: Bool,
        windowIsCompanion: Bool,
        responderIsTextView: Bool,
        responderIsEditable: Bool = true,
        isInlineGroupEditing: Bool,
        isNoteEditing: Bool,
        companionMode: CompanionMode
    ) -> FocusKind {
        if windowIsMain {
            if isInlineGroupEditing { return .inlineGroupEditor }
            return (responderIsTextView && responderIsEditable) ? .searchField : .none
        }
        if windowIsCompanion {
            if isNoteEditing { return .multiLineEditor }
            if responderIsTextView && responderIsEditable {
                if companionMode == .edit { return .multiLineEditor }
                if companionMode == .dispatch { return .dispatchInput }
            }
            return .none
        }
        return .none
    }

    /// 派发输入框按键路由：Esc 逐级取消/清空/关闭，↵ 发送，⌘↵/⌘S/⌘C 复用结果，
    /// Space / F / D / 方向键等普通按键一律 passThrough 交给文本框。
    static func resolveDispatchInputKey(
        keyCode: UInt16,
        key: String,
        command: Bool,
        shift: Bool,
        hasSelectedText: Bool,
        isRunning: Bool,
        hasPrompt: Bool,
        hasResult: Bool
    ) -> DispatchInputRoute {
        if command {
            guard !shift else { return .passThrough }
            if keyCode == 36 { return hasResult ? .pasteResult : .passThrough }
            if key == "s" { return hasResult ? .saveResult : .passThrough }
            if key == "c" {
                if hasSelectedText { return .passThrough }
                return hasResult ? .copyResult : .copyClip
            }
            return .passThrough
        }
        guard !shift else { return .passThrough }
        if keyCode == 53 {
            if isRunning { return .cancelRun }
            if hasPrompt { return .clearPrompt }
            return .closeCompanion
        }
        if keyCode == 36 { return .submit }
        return .passThrough
    }

    /// Esc 逐级退回：浮层 → 行内 Diff / 编辑 → 搜索词 → Companion → 主面板。
    static func resolveEscape(_ state: EscapeState) -> EscapeAction {
        if state.shortcutHelpOpen { return .closeShortcutHelp }
        if state.groupPickerOpen { return .closeGroupPicker }
        if state.inlineDiffOpen { return .closeInlineDiff }
        if state.focus == .inlineGroupEditor { return .endInlineEditor }
        if state.focus == .multiLineEditor { return .endNoteEditor }
        if state.multiSelectionActive { return .clearMultiSelection }
        if !state.searchQuery.isEmpty { return .clearSearch }
        if state.companionOpen { return .closeCompanion }
        return .hidePanels
    }

    /// Space：多行编辑 / 搜索框已有文字时交给原生输入，否则开关预览。
    static func resolveSpace(
        isMultiLineEditor: Bool,
        isSearchField: Bool,
        searchQuery: String
    ) -> SpaceAction {
        if isMultiLineEditor { return .passThrough }
        if isSearchField && !searchQuery.isEmpty { return .passThrough }
        return .togglePreview
    }

    /// ⌘C：多行编辑或搜索框有选区时保留原生复制，否则复制当前条目。
    static func resolveCommandC(
        isMultiLineEditor: Bool,
        isSearchField: Bool,
        hasSelectedText: Bool
    ) -> CommandCAction {
        if isMultiLineEditor { return .passThrough }
        if isSearchField && hasSelectedText { return .passThrough }
        return .copyCurrentClip
    }

    /// 归一化循环索引，支持负方向并安全处理空集合。
    static func cycledIndex(_ current: Int, delta: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let normalized = ((current % count) + count) % count
        let step = ((delta % count) + count) % count
        return (normalized + step) % count
    }

    /// Tab / Shift+Tab 在「全部」与各分组之间循环。
    static func cycledFilter(current: String, ids: [String], step: Int) -> String {
        guard !ids.isEmpty else { return current }
        guard let index = ids.firstIndex(of: current) else { return ids[0] }
        return ids[cycledIndex(index, delta: step, count: ids.count)]
    }

    /// ⌘1–⌘9 映射到当前过滤列表下标；越界、空列表或非数字均返回 nil。
    static func clipIndex(forNumberKey key: String, count: Int) -> Int? {
        guard count > 0, key.count == 1, let number = Int(key), (1...9).contains(number) else {
            return nil
        }
        let index = number - 1
        return index < count ? index : nil
    }

    /// 归组浮层 1–9 数字键映射；越界返回 nil。
    static func groupIndex(forNumberKey key: String, count: Int) -> Int? {
        clipIndex(forNumberKey: key, count: count)
    }

    /// 根据感知条文案推断 ⌘⇧O 直达动作。
    static func resolveSense(_ sense: SenseHint?) -> SenseActionKind? {
        guard let sense else { return nil }
        let text = "\(sense.text) \(sense.cta)"
        if sense.warn || text.contains("脱敏") { return .redact }
        if text.contains("待办") || text.lowercased().contains("todo") { return .todo }
        if text.contains("崩溃") || text.contains("诊断") { return .diagnose }
        if text.contains("提示词") || text.contains("优化") { return .structure }
        return nil
    }
}

/// 搜索框聚焦请求的通知 userInfo 键。
enum FocusSearchRequest {
    static let selectAllKey = "selectAll"
}

extension Notification.Name {
    static let cfFocusSearchRequest = Notification.Name("dev.clipforge.focusSearch")
    /// 翻页 / 主面板唤起后请求列表滚动回顶部首项。
    static let cfScrollToTop = Notification.Name("dev.clipforge.scrollToTop")
    static let cfSaveNoteEditor = Notification.Name("dev.clipforge.saveNoteEditor")
    static let cfExitNoteEditor = Notification.Name("dev.clipforge.exitNoteEditor")
    static let cfBeginNoteEditing = Notification.Name("dev.clipforge.beginNoteEditing")
    static let cfTriggerInlineDiff = Notification.Name("dev.clipforge.triggerInlineDiff")
    static let cfCommitInlineEditor = Notification.Name("dev.clipforge.commitInlineEditor")
    static let cfFocusDispatchInput = Notification.Name("dev.clipforge.focusDispatchInput")
    static let cfOpenSettingsAgents = Notification.Name("dev.clipforge.openSettingsAgents")
    static let cfOpenSettings = Notification.Name("dev.clipforge.openSettings")
}
