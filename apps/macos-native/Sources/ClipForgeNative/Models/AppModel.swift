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
    var onHotKeyChanged: ((HotKeyPreset) -> Void)?
    /// 监听暂停态变化回调（菜单栏图标 / 标题同步）。
    var onListenPausedChanged: ((Bool) -> Void)?
    /// 列表右键 / 快捷回贴回调（由 PanelManager 注入，Bool 表示纯文本回贴）。
    var onPasteClip: ((ClipItem, Bool) -> Void)?

    // MARK: - UI 状态

    @Published var query: String = "" {
        didSet {
            guard oldValue != query else { return }
            currentPage = 0
            refreshTotalForMemoryMode()
            ensureSelectionVisible()
            scheduleNativeClipsSearch(previous: oldValue)
        }
    }
    @Published var groupFilter: String = "all"
    @Published var selectedClipID: String? = "1"
    /// 默认关闭详情：热键唤起只开主列表，需要预览时再按 Space 或点预览。
    @Published var companionOpen: Bool = false {
        didSet {
            guard oldValue != companionOpen else { return }
            if !companionOpen { companionFocusIndex = -1 }
            onCompanionLayout?()
        }
    }
    /// 详情三态；切换即复位预览态键盘焦点环（重新进入预览从无高亮开始）。
    @Published var companionMode: CompanionMode = .preview {
        didSet {
            guard oldValue != companionMode else { return }
            companionFocusIndex = -1
            onCompanionLayout?()
        }
    }
    @Published var pinnedRef: Bool = false
    /// 锚定时刻的详情快照：切条后 Companion 仍展示该条内容，直到取消锚定。
    @Published var pinnedClipSnapshot: ClipItem?
    @Published var anchorFlipped: Bool = false
    @Published var fieldIndex: Int = 0
    /// 详情预览态键盘焦点下标：-1 无高亮；0..<字段数 为提取字段；其后依次为底部快捷动作胶囊（见 companionFocusTarget）。
    @Published var companionFocusIndex: Int = -1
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
    /// 全局唤起快捷键预设（`cf.hotkey` 持久化，默认 ⌃V）。
    @Published var hotKeyPreset: HotKeyPreset
    /// 自定义全局快捷键（`cf.customHotkey` 持久化；nil 表示尚未录制）。
    @Published var customHotKey: CustomHotKey?
    /// 快捷键录制 / 注册失败提示（设置页就地展示）。
    @Published var hotKeyError: String?
    /// 多选中的条目 ID 集合；列表变化时裁剪到当前可见页。
    @Published var selectedClipIDs: Set<String> = []
    /// 多选区间扩展锚点（⌘Click / ⇧↑↓ 的起始条目）。
    @Published var lastSelectionAnchorID: String?
    /// 列表密度（`cf.density` 持久化，默认舒适 54pt）。
    @Published var listDensity: ListDensity
    /// 轻量音效开关（`cf.soundEffects` 持久化，默认关闭）。
    @Published var soundEffectsEnabled: Bool
    /// 图片 OCR 引擎（`cf.ocr.mode` 持久化，默认离线 Vision）。
    @Published var ocrMode: OCRMode
    /// 顶部内容感知智能快捷按钮配置（`cf.smartActions.config` 持久化）。
    @Published var smartActionsConfig: SmartActionsConfig
    /// Rust SQLite 剪贴板库当前列表（仅在 nativeClipsMode 生效）；真实模式下恒等于 clipFeed.items，didSet 把其余路径的本地改动（原地编辑 / 置顶 / 删除）收编进窗口、避免被回写冲掉。
    @Published var nativeClips: [ClipItem] = [] {
        didSet {
            invalidateFilterCache()
            guard nativeClipsMode, nativeClips != clipFeed.items else { return }
            clipFeed.applyFirstPage(nativeClips, total: totalClips, generation: clipFeed.beginReset())
        }
    }
    /// 当前页（0-based）与全库命中总数；固定每页 20 条，翻页覆盖全库。
    @Published var currentPage: Int = 0
    @Published var totalClips: Int = 0
    let pageSize: Int = 20
    /// 滚动懒加载窗口（首批 + 追加页，见 ClipFeedState）：单飞锁、hasMore、代际隔离；@Published 驱动底栏「加载中…」。
    @Published var clipFeed = ClipFeedState(pageSize: 20, maxItems: 400)
    /// 搜索代际号：每次输入 / 翻页 / 切分组递增，用于丢弃过期 Rust 回调。
    var searchGeneration: UInt64 = 0
    /// 是否已成功接入 Rust 剪贴板库；false 时回退内存种子。
    @Published var nativeClipsMode: Bool = false
    /// 自定义标签筛选名（空标签也保留在筛选条中）。
    @Published var customTags: [String] = []
    @Published var toast: ToastState?
    /// 吐司宿主：true 时仅在 Companion 渲染吐司，false 时仅在主面板渲染；由 PanelManager 按窗口 key 状态同步
    /// （见 PanelToastHost.swift），保证任意时刻同一个吐司只出现在一个面板上。
    @Published var toastOnCompanion: Bool = false
    @Published var revision: Int = 0
    @Published var detectedAgents: [DetectedAgentInfo] = []
    @Published var promptPresets: [PromptPresetModel] = []
    @Published var customPresetIDs: Set<String> = []
    @Published var promptConfigWarning: String?
    @Published var runningAgent: ExternalAgent?
    /// 悬浮动作条正在执行的槽位动作标识（`SpotlightActionSlot.actionID`）；nil 表示空闲，驱动圆钮运行态。
    @Published var spotlightRunningActionID: String?
    /// 最近一次悬浮条直达生成请求（运行中据此接管收尾；结束后保留供「重试」/ ⌘R 再生成）。
    var spotlightRequest: SpotlightRunRequest?
    /// 唤起前的前台应用名（⌥2 优化 Agent 提示词的来源应用上下文，由 PanelManager.recordPreviousAppIfNeeded 写入）。
    var spotlightSourceApp: String?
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
    /// 生成版本栈：每次生成 / 重来都压入，支持上一版 / 下一版无损切换。
    @Published var dispatchHistory: [DispatchDraftVersion] = []
    /// 当前展示的版本下标；空栈为 -1。
    @Published var dispatchHistoryIndex: Int = -1
    /// 本次生成使用的模板名称（结果卡三段预览用）。
    @Published var lastTemplateLabel: String = ""
    /// 本次发送的提示词脱敏预览（不保存明文密钥）。
    @Published var lastPromptPreview: String = ""
    /// 本次输入内容的紧凑脱敏预览。
    @Published var lastInputPreview: String = ""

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
    /// 本机能力探测结果：Ollama / LM Studio / Magpie。
    @Published var localGatewayStatuses: [LocalGatewayStatus] = []
    @Published var isProbingLocalCapabilities: Bool = false
    /// 已拉取的在线网关模型缓存（gatewayID → 排序去重模型列表）。
    @Published var availableModelsByGateway: [String: [String]] = [:]
    /// 本机模型缓存（本机网关 baseURL → 排序去重模型列表）。
    @Published var localModelsByEndpoint: [String: [String]] = [:]
    /// 本地模型默认网关 id（`cf.localModel.endpoint`，默认 `ollama`）。
    @Published var localModelEndpointID: String =
        UserDefaults.standard.string(forKey: GatewayPreferences.localEndpointKey) ?? "ollama"
    /// 本地模型默认模型名（`cf.localModel.model`）。
    @Published var localModelName: String =
        UserDefaults.standard.string(forKey: GatewayPreferences.localModelKey) ?? ""
    /// 派发默认路由（`cf.dispatch.route`，默认自动：本地优先，失败回退在线）。
    @Published var dispatchRouteMode: DispatchRouteMode = DispatchRouteMode.load()
    /// 翻译通道配置（顺序 + 启停，持久化到 `cf.translate.channels`）。
    @Published var translateChannels: [TranslateChannelConfig] = TranslateChannelStore.load()
    /// 翻译并发上限（1...16，持久化到 `cf.translate.maxConcurrency`）。
    @Published var translateMaxConcurrency: Int = TranslateScheduler.configuredMaxConcurrency()
    /// 系统状态与日志摘要：插件体检 + 最近审计日志 / 统计。
    @Published var pluginDoctor: PluginDoctorReportModel?
    @Published var capabilityPlugins: [CapabilityPluginSpecModel] = []
    @Published var auditEntries: [AuditEntryModel] = []
    @Published var auditStats: AuditStatsModel?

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
    /// 搜索输入 70ms 防抖任务。
    var searchWorkItem: DispatchWorkItem?
    /// 列表筛选缓存：query / groupFilter / revision / nativeClipsMode / page 不变时复用结果。
    private var filteredClipsCache: (query: String, filter: String, revision: Int, nativeMode: Bool, page: Int, items: [ClipItem])?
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
        self.hotKeyPreset = HotKeyPreset.load()
        self.customHotKey = CustomHotKey.load()
        self.listDensity = ListDensity.load()
        self.soundEffectsEnabled = UserDefaults.standard.bool(forKey: "cf.soundEffects")
        self.ocrMode = OCRMode.load()
        self.smartActionsConfig = SmartActionsConfig.load()

        // 核心状态变化或提醒事项授权变化时统一刷新 SwiftUI
        if let store = core as? InMemoryCoreStore {
            store.objectWillChange.sink { [weak self] _ in self?.bump() }.store(in: &cancellables)
        }
        reminders.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)

        // 启动即读取统一配置单源、启动目录热同步并异步探测本机 Agent CLI。
        restorePersistedGroups()
        installOnboard()
        installPlatformServices()
        installClipsSync()
        refreshTotalForMemoryMode()
        refreshDetectedAgents()
    }

    func bump() {
        revision &+= 1
        invalidateFilterCache()
        if !nativeClipsMode { refreshTotalForMemoryMode() }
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

    /// 当前页条目（内存模式按查询/分组缓存切片；真实模式直接使用 Rust 返回的当前页）。
    var filteredClips: [ClipItem] {
        if nativeClipsMode { return nativeClips }
        if let cache = filteredClipsCache,
           cache.query == query,
           cache.filter == groupFilter,
           cache.revision == revision,
           cache.nativeMode == nativeClipsMode,
           cache.page == currentPage {
            return cache.items
        }
        let full = memorySearchResult()
        let start = currentPage * pageSize
        let result = start < full.count ? Array(full[start..<min(start + pageSize, full.count)]) : []
        filteredClipsCache = (query, groupFilter, revision, nativeClipsMode, currentPage, result)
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

    // MARK: - 选择 / 搜索 / 分组

    func setGroupFilter(_ id: String) {
        groupFilter = id
        currentPage = 0
        refreshTotalForMemoryMode()
        ensureSelectionVisible()
        if nativeClipsMode { reloadNativeClips(keepingWindow: false) }
    }

    /// 切换主面板唤起位置并实时持久化到 `cf.placement`。
    func setPanelPlacement(_ placement: PanelPlacement) {
        panelPlacement = placement
        UserDefaults.standard.set(placement.rawValue, forKey: "cf.placement")
    }

    /// 切换并持久化全局唤起快捷键；PanelManager 监听后热切换 Carbon 热键。
    func setHotKeyPreset(_ preset: HotKeyPreset) {
        if preset == .custom {
            guard customHotKey != nil else {
                hotKeyError = "请先点击「录制」设置自定义组合键"
                showToast(hotKeyError ?? "尚未录制自定义快捷键")
                return
            }
        }
        guard hotKeyPreset != preset else { return }
        hotKeyPreset = preset
        hotKeyError = nil
        preset.save()
        onHotKeyChanged?(preset)
        let label = preset == .custom ? (customHotKey?.display ?? preset.title) : preset.title
        showToast("唤起快捷键已切换为 \(label)")
    }

    func selectClip(_ id: String, openCompanion: Bool = true, anchor: Bool = false) {
        selectedClipID = id
        fieldIndex = 0
        companionFocusIndex = -1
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

    /// 键盘 ↑ / ↓ 切条；内存模式中间页在页末继续向下 / 页首继续向上时自动翻页并锚定新页第 1 条。
    /// 第 1 页首条按 ↑ / 末页末条按 ↓ 稳稳停住（不隐身回绕到另一端）；首条时发滚动回顶信号确保第 1 条完全可见。
    /// 真实模式为无限窗口：靠近已加载末尾 3 条内即预拉下一批，末尾再按 ↓ 只触发追加、不整页替换。
    func moveSelection(_ delta: Int) {
        if !selectedClipIDs.isEmpty { clearSelection() }
        let list = filteredClips
        guard !list.isEmpty else { return }
        let current = list.firstIndex(where: { $0.id == selectedClipID }) ?? (delta > 0 ? -1 : 0)
        let target = current + delta
        if target >= list.count {
            if nativeClipsMode { loadMoreNativeClips() } else if currentPage + 1 < totalPages { nextPage() }
            return
        }
        if target < 0 {
            if currentPage > 0 {
                prevPage()
            } else {
                // 已在首条则不动选中（不重置 Companion 状态），只发滚动回顶信号让第 1 条完全可见。
                if selectedClipID != list[0].id { selectClip(list[0].id, openCompanion: false) }
                NotificationCenter.default.post(name: .cfScrollToTop, object: nil)
            }
            return
        }
        if nativeClipsMode, target + 3 >= list.count { loadMoreNativeClips() }
        selectClip(list[target].id, openCompanion: false)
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

    /// ⌘C：按原格式复制当前条（图片 / 文件写真实附件），提示按写入形态给出。
    func copyCurrentClip() {
        guard let clip = currentClip else { return }
        copyClip(clip)
    }

    /// 复制详情窗当前展示条目的第 N 个提取字段（悬浮参考时以快照为准，与所见一致）。
    func copyField(at index: Int) {
        guard let fields = (displayedCompanionClip ?? currentClip)?.fields, fields.indices.contains(index) else { return }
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
        guard let clip = displayedCompanionClip ?? currentClip else { return }
        let wasPreview = companionOpen && companionMode == .preview
        companionOpen = true
        if !wasPreview {
            companionMode = .preview
            fieldIndex = 0
        } else {
            guard !clip.fields.isEmpty else { return }
            fieldIndex = (fieldIndex + 1) % clip.fields.count
        }
        // 高亮同步详情页键盘焦点环（切换三态会先复位焦点下标，故最后写回）
        companionFocusIndex = clip.fields.isEmpty ? -1 : fieldIndex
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
