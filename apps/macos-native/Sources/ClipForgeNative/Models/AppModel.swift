import Foundation
import SwiftUI
import AppKit
import Combine

/// 应用状态中枢：聚合核心协议、窗口几何语义、原子动作、派发与 Apple 系统同步。
/// 系统同步 / 外观 / Toast 见 `AppModel+System.swift`；网关与 Keychain 见 `AppModel+Gateway.swift`。
final class AppModel: ObservableObject {
    let core: any ClipForgeCoreProviding
    let reminders: RemindersSync
    let notesSync: NotesSync
    let keychain: KeychainStore
    let dispatcher: ExternalDispatcher

    // 窗口联动回调（由 PanelManager 注入）
    var onCompanionLayout: (() -> Void)?
    var onClipSwitch: ((String) -> Void)?
    var onThemeChanged: ((ThemeMode) -> Void)?

    // MARK: - UI 状态

    @Published var query: String = "" {
        didSet {
            guard oldValue != query else { return }
            ensureSelectionVisible()
            scheduleNativeClipsSearch()
        }
    }
    @Published var groupFilter: String = "all"
    @Published var selectedClipID: String? = "1"
    /// 默认关闭详情：热键唤起只开主列表，需要预览时再按 Space 或点预览。
    @Published var companionOpen: Bool = false {
        didSet { if oldValue != companionOpen { onCompanionLayout?() } }
    }
    @Published var companionMode: CompanionMode = .preview {
        didSet { if oldValue != companionMode { onCompanionLayout?() } }
    }
    @Published var pinnedRef: Bool = false
    /// 锚定时刻的详情快照：切条后 Companion 仍展示该条内容，直到取消锚定。
    @Published var pinnedClipSnapshot: ClipItem?
    @Published var anchorFlipped: Bool = false
    @Published var fieldIndex: Int = 0
    @Published var showInlineDiff: Bool = false
    @Published var diffSource: String = "结构化提示词"
    @Published var dispatchResult: DispatchResult?
    @Published var activeKey: String?
    @Published var selectedActionIndex: Int = 0
    @Published var renamingGroupID: String?
    @Published var isCreatingGroup: Bool = false
    @Published var isNoteEditing: Bool = false
    @Published var bumpGroupID: String?
    @Published var showGroupPicker: Bool = false
    @Published var groupPickerIndex: Int = 0
    @Published var showShortcutHelp: Bool = false
    @Published var overlayHostOnCompanion: Bool = false
    @Published var noteFilter: NoteFilter = .all
    @Published var selectedNoteID: String = "n1"
    @Published var prefsTab: PrefsTab = .gateway
    @Published var themeMode: ThemeMode
    @Published var blurPx: Double
    /// 主面板唤起位置（`cf.placement` 持久化，默认跟随鼠标）。
    @Published var panelPlacement: PanelPlacement
    /// Rust SQLite 剪贴板库当前列表（仅在 nativeClipsMode 生效）。
    @Published var nativeClips: [ClipItem] = [] {
        didSet { invalidateFilterCache() }
    }
    /// 是否已成功接入 Rust 剪贴板库；false 时回退内存种子。
    @Published var nativeClipsMode: Bool = false
    /// 自定义标签筛选名（空标签也保留在筛选条中）。
    @Published var customTags: [String] = []
    @Published var toast: ToastState?
    @Published var revision: Int = 0
    @Published var detectedAgents: [DetectedAgentInfo] = []
    @Published var promptPresets: [PromptPresetModel] = []
    @Published var customPresetIDs: Set<String> = []
    @Published var promptConfigWarning: String?
    @Published var runningAgent: ExternalAgent?
    /// 「问 AI / 派发」面板输入与实时流式状态。
    @Published var dispatchPrompt: String = ""
    @Published var selectedPresetID: String?
    @Published var selectedDispatchAgent: ExternalAgent = .ompACP
    @Published var dispatchRedactEnabled: Bool = true
    @Published var dispatchPhaseText: String?
    @Published var dispatchTTFTMs: UInt64?
    @Published var dispatchElapsedMs: UInt64 = 0
    @Published var dispatchStreamingText: String = ""
    @Published var activeRunID: String?
    @Published var dispatchInputFocused: Bool = false

    // MARK: - Agent Onboard / 输出校验（实现见 AppModel+Onboard.swift）

    @Published var appConfig: AppConfigModel?
    @Published var availableSkills: [SkillInfoModel] = []
    @Published var mcpToolCount: Int = 0
    @Published var selectedChannel: DispatchChannel = .agent(.ompACP)
    @Published var outputValidation: OutputValidationModel?
    @Published var editingResult: Bool = false
    @Published var editingResultDraft: String = ""
    @Published var lastExecutedInstruction: String = ""
    @Published var lastExecutedOriginal: String = ""
    @Published var lastExecutedSystemPrompt: String?
    @Published var isScanningSkills: Bool = false
    @Published var autoCopyStatus: String?

    private var cancellables = Set<AnyCancellable>()
    var toastWorkItem: DispatchWorkItem?
    /// 每次发起真实 Agent 运行或切换条目时刷新，用于忽略过期回调。
    var agentRunToken = UUID()
    var dispatchTimerTask: Task<Void, Never>?
    var dispatchStartAt: Date?
    var appConfigWatcher: AppConfigWatcher?
    var gatewayStreamTask: Task<Void, Never>?
    /// 实时系统剪贴板监听器（0.25s 轮询 changeCount）。
    var clipboardWatcher: ClipboardWatcher?
    /// 搜索输入 40ms 防抖任务。
    var searchWorkItem: DispatchWorkItem?
    /// 列表筛选缓存：query / groupFilter / revision / nativeClipsMode 不变时复用过滤结果。
    private var filteredClipsCache: (query: String, filter: String, revision: Int, nativeMode: Bool, items: [ClipItem])?
    /// 筛选条计数缓存（按 revision 失效，单次遍历统计内置 / 标签 / 分组）。
    var cachedFilterCounts: [String: Int] = [:]
    var cachedFilterCountsRevision: Int = -1

    init(
        core: any ClipForgeCoreProviding = InMemoryCoreStore(),
        keychain: KeychainStore = KeychainStore(),
        dispatcher: ExternalDispatcher? = nil
    ) {
        self.core = core
        self.reminders = RemindersSync()
        self.notesSync = NotesSync()
        self.keychain = keychain
        self.dispatcher = dispatcher ?? ExternalDispatcher()
        self.themeMode = ThemeMode(rawValue: UserDefaults.standard.string(forKey: "cf.theme") ?? "") ?? .light
        self.blurPx = (UserDefaults.standard.object(forKey: "cf.blurPx") as? Double) ?? 42
        self.panelPlacement = PanelPlacement(rawValue: UserDefaults.standard.string(forKey: "cf.placement") ?? "") ?? .followMouse

        // 核心状态变化或提醒事项授权变化时统一刷新 SwiftUI
        if let store = core as? InMemoryCoreStore {
            store.objectWillChange.sink { [weak self] _ in self?.bump() }.store(in: &cancellables)
        }
        reminders.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)

        // 启动即读取统一配置单源、启动目录热同步并异步探测本机 Agent CLI。
        installOnboard()
        installClipsSync()
        refreshDetectedAgents()
    }

    func bump() {
        revision &+= 1
        invalidateFilterCache()
    }

    private func invalidateFilterCache() {
        filteredClipsCache = nil
        cachedFilterCountsRevision = -1
    }

    // MARK: - 派生数据

    var clips: [ClipItem] { nativeClipsMode ? nativeClips : core.clips }
    var groups: [ClipGroup] { core.groups }
    var notes: [NoteItem] { core.notes }
    var gateways: [GatewayItem] { core.gateways }

    var currentClip: ClipItem? {
        let visible = filteredClips
        if let selectedClipID, let match = visible.first(where: { $0.id == selectedClipID }) {
            return match
        }
        return visible.first
    }

    /// 行内新建 / 重命名分组时，键盘路由需要保留文本输入按键。
    var isInlineGroupEditing: Bool {
        renamingGroupID != nil || isCreatingGroup
    }

    /// 当前查询 + 筛选条命中的条目（按查询条件与数据版本缓存，滚动 / hover 零重算）。
    var filteredClips: [ClipItem] {
        if let cache = filteredClipsCache,
           cache.query == query,
           cache.filter == groupFilter,
           cache.revision == revision,
           cache.nativeMode == nativeClipsMode {
            return cache.items
        }
        let parsed = ClipSearchQuery.parse(query)
        let result = clips.filter { matchesFilter($0) && parsed.matches($0) }
        filteredClipsCache = (query, groupFilter, revision, nativeClipsMode, result)
        return result
    }

    var filteredNotes: [NoteItem] {
        switch noteFilter {
        case .all: return notes
        case .todo: return notes.filter { !$0.todos.isEmpty }
        case .prompt: return notes.filter { $0.category == .prompt }
        }
    }

    var currentNote: NoteItem? {
        let shown = filteredNotes
        if let found = shown.first(where: { $0.id == selectedNoteID }) { return found }
        return shown.first
    }

    var undoneTodoCount: Int {
        notes.reduce(0) { $0 + $1.todos.filter { !$0.done }.count }
    }

    var defaultGateway: GatewayItem? {
        gateways.first(where: { $0.isDefault }) ?? gateways.first
    }

    func groupName(_ id: String?) -> String {
        guard let id else { return "未分组" }
        return groups.first(where: { $0.id == id })?.name ?? "未分组"
    }

    func groupCount(_ id: String) -> Int {
        clips.filter { $0.groupID == id }.count
    }

    // MARK: - 选择 / 搜索 / 分组

    func setGroupFilter(_ id: String) {
        groupFilter = id
        ensureSelectionVisible()
    }

    /// 切换主面板唤起位置并实时持久化到 `cf.placement`。
    func setPanelPlacement(_ placement: PanelPlacement) {
        panelPlacement = placement
        UserDefaults.standard.set(placement.rawValue, forKey: "cf.placement")
    }

    func selectClip(_ id: String, openCompanion: Bool = true, anchor: Bool = false) {
        selectedClipID = id
        fieldIndex = 0
        showInlineDiff = false
        if activeRunID == nil {
            dispatchResult = nil
            agentRunToken = UUID()
            runningAgent = nil
        }
        activeKey = nil
        if anchor, let clip = clips.first(where: { $0.id == id }) {
            pinnedRef = true
            pinnedClipSnapshot = clip
            companionOpen = true
        } else if openCompanion {
            companionOpen = true
        }
        onClipSwitch?(id)
    }

    /// 键盘 ↑ / ↓ 循环切条（按当前过滤结果）。
    func moveSelection(_ delta: Int) {
        let list = filteredClips
        guard !list.isEmpty else { return }
        let current = list.firstIndex(where: { $0.id == selectedClipID }) ?? (delta > 0 ? -1 : 0)
        let next = list[(current + delta + list.count * 2) % list.count]
        selectClip(next.id, openCompanion: false)
    }

    func assignGroup(clipID: String, groupID: String?) {
        guard let clip = clips.first(where: { $0.id == clipID }), clip.groupID != groupID else { return }
        let old = core.assignGroup(clipID: clipID, groupID: groupID)
        bump()
        ensureSelectionVisible()
        if let groupID { bumpGroup(groupID) }
        let message = groupID == nil ? "已移出分组" : "已归入「\(groupName(groupID))」"
        showToast(message) { [weak self] in
            guard let self else { return }
            _ = self.core.assignGroup(clipID: clipID, groupID: old)
            self.bump()
        }
    }

    func cycleGroupForCurrentClip() {
        guard let clip = currentClip, !groups.isEmpty else { return }
        let index = groups.firstIndex(where: { $0.id == clip.groupID }) ?? -1
        let next = groups[(index + 1) % groups.count]
        assignGroup(clipID: clip.id, groupID: next.id)
    }

    @discardableResult
    func createGroup(named name: String) -> ClipGroup? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let group = core.createGroup(name: trimmed, rule: "手动归组")
        groupFilter = group.id
        bump()
        showToast("已新建「\(group.name)」")
        return group
    }

    func beginRenameGroup(_ id: String) {
        guard id != "all", !id.hasPrefix("builtin:"), !["fav", "code", "link", "text"].contains(id) else { return }
        guard id.hasPrefix("tag:") || groups.contains(where: { $0.id == id }) else { return }
        renamingGroupID = id
    }

    func commitRenameGroup(name: String) {
        guard let id = renamingGroupID else { return }
        renamingGroupID = nil
        if id.hasPrefix("tag:") {
            renameTagFilter(from: String(id.dropFirst(4)), to: name)
        } else if core.renameGroup(id: id, name: name) {
            bump()
        }
    }

    func cancelRenameGroup() {
        renamingGroupID = nil
    }

    func updateGroup(id: String, name: String, rule: String) {
        if core.updateGroup(id: id, name: name, rule: rule) {
            bump()
            showToast("已更新「\(name)」规则")
        }
    }

    /// 解散分组：只移除分组并保留所有条目，可撤销恢复。
    func dissolveGroup(_ id: String) {
        guard let group = groups.first(where: { $0.id == id }) else { return }
        let memberIDs = clips.filter { $0.groupID == id }.map(\.id)
        _ = core.dissolveGroup(id: id)
        if groupFilter == id { groupFilter = "all" }
        if renamingGroupID == id { renamingGroupID = nil }
        bump()
        showToast("已解散「\(group.name)」· 条目已保留") { [weak self] in
            guard let self else { return }
            self.core.restoreGroup(group, clipIDs: memberIDs)
            self.bump()
        }
    }

    private func bumpGroup(_ gid: String) {
        bumpGroupID = gid
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) { [weak self] in
            guard let self, self.bumpGroupID == gid else { return }
            self.bumpGroupID = nil
        }
    }

    // MARK: - Companion / 预览 / 字段

    func activateSense(_ sense: SenseHint) {
        companionOpen = true
        companionMode = sense.mode
    }

    func openDispatch() {
        companionOpen = true
        companionMode = .dispatch
        dispatchInputFocused = true
        clampDispatchSelection()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .cfFocusDispatchInput, object: nil)
        }
    }

    func togglePreviewWithSpace() {
        if companionOpen {
            companionOpen = false
        } else {
            companionMode = .preview
            companionOpen = true
        }
    }

    func copyCurrentClip() {
        guard let clip = currentClip else { return }
        _ = copyToPasteboardMarked(clip.content)
        showToast("已复制 ⌘C")
    }

    func copyField(at index: Int) {
        guard let fields = currentClip?.fields, fields.indices.contains(index) else { return }
        fieldIndex = index
        let field = fields[index]
        _ = copyToPasteboardMarked(field.v)
        showToast("已单贴：\(field.v)")
    }

    func copyActiveField() {
        guard let fields = currentClip?.fields, !fields.isEmpty else { return }
        copyField(at: min(max(fieldIndex, 0), fields.count - 1))
    }

    /// D 键：在预览态循环高亮字段卡片（不代贴，点击 / ↵ 才复制）。
    func cycleField() {
        guard let clip = currentClip else { return }
        let wasPreview = companionOpen && companionMode == .preview
        companionOpen = true
        if !wasPreview {
            companionMode = .preview
            fieldIndex = 0
            return
        }
        guard !clip.fields.isEmpty else { return }
        fieldIndex = (fieldIndex + 1) % clip.fields.count
    }

    // MARK: - 随记编辑 / 行内 Diff

    func triggerInlineDiff() {
        showInlineDiff = true
    }

    func applyInlineDiff(keepBelow: Bool) {
        guard let clip = currentClip else { return }
        let updated = keepBelow ? clip.content + "\n\n" + clip.diffAfter : clip.diffAfter
        persistClipContent(clipID: clip.id, content: updated)
        syncPinnedSnapshotIfNeeded(clipID: clip.id, content: updated)
        showInlineDiff = false
        bump()
        showToast(keepBelow ? "已保留在下方" : "已替换正文")
    }

    func updateCurrentClipContent(_ content: String) {
        guard let clip = currentClip, clip.content != content else { return }
        persistClipContent(clipID: clip.id, content: content)
        syncPinnedSnapshotIfNeeded(clipID: clip.id, content: content)
        bump()
    }

    // MARK: - 单次原子动作 / 外部派发

    func runAtomicAction(_ action: AtomicAction) {
        guard let clip = currentClip else { return }
        let result: DispatchResult
        switch action {
        case .structure:
            result = DispatchResult(
                head: "结构化结果 · 变量完整",
                body: clip.diffAfter.isEmpty ? clip.content : clip.diffAfter
            )
        case .todo:
            let source = clip.diffAfter.isEmpty ? clip.content : clip.diffAfter
            let titles = core.extractTodos(from: source)
            let body = titles.isEmpty ? source : titles.map { "- [ ] \($0)" }.joined(separator: "\n")
            result = DispatchResult(head: "已提炼 TODO · 可直写提醒事项", body: body)
        case .compact:
            result = DispatchResult(head: "单行紧凑", body: core.compactSingleLine(clip.content))
        case .redact:
            result = DispatchResult(head: "脱敏结果", body: core.redactSecrets(clip.content))
        }
        outputValidation = nil; autoCopyStatus = nil; editingResult = false
        dispatchResult = result
        activeKey = action.rawValue
        bump()
    }

    // MARK: - 随记筛选

    func setNoteFilter(_ filter: NoteFilter) {
        noteFilter = filter
        let shown = filteredNotes
        if !shown.contains(where: { $0.id == selectedNoteID }) {
            selectedNoteID = shown.first?.id ?? selectedNoteID
        }
    }

    func selectNote(_ id: String) {
        selectedNoteID = id
    }
}
