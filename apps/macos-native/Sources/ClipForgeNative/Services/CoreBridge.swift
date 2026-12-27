import Foundation
import Combine

/// ClipForge 核心能力协议。
/// macOS 原生壳只依赖该协议；协调者链接 `libclipforge_core.a` 后，可提供基于 C ABI 的实现无缝替换 `InMemoryCoreStore`。
/// 预留接缝：`ClipForgeNativeCoreBridge`（见文件末尾注释）应实现本协议并转发到 `clipforge_core_*` JSON ABI。
protocol ClipForgeCoreProviding: AnyObject {
    var clips: [ClipItem] { get }
    var groups: [ClipGroup] { get }
    var notes: [NoteItem] { get }
    var gateways: [GatewayItem] { get }

    // 分组闭环（解散只置空 groupID，绝不删除条目）
    func assignGroup(clipID: String, groupID: String?) -> String?
    @discardableResult func createGroup(name: String, rule: String) -> ClipGroup
    @discardableResult func renameGroup(id: String, name: String) -> Bool
    @discardableResult func updateGroup(id: String, name: String, rule: String) -> Bool
    @discardableResult func dissolveGroup(id: String) -> ClipGroup?
    func restoreGroup(_ group: ClipGroup, clipIDs: [String])

    // 条目编辑 / 原子能力
    @discardableResult func updateClipContent(clipID: String, content: String) -> Bool
    func setClipFavorite(clipID: String, favorite: Bool)
    func redactSecrets(_ text: String) -> String
    func compactSingleLine(_ text: String) -> String
    func extractTodos(from text: String) -> [String]

    // 随记 / Todo
    @discardableResult func toggleTodo(noteID: String, todoID: UUID) -> TodoItem?
    func markTodoSynced(noteID: String, todoID: UUID, synced: Bool)
    @discardableResult func addNote(title: String, body: String, category: NoteCategory) -> NoteItem
    func setNoteSynced(id: String, synced: Bool)

    // 网关
    @discardableResult func addGateway(name: String, model: String, url: String, requiresKey: Bool) -> GatewayItem
    func setDefaultGateway(id: String)
    func setGatewayLatency(id: String, latency: String)
    /// 仅更新网关模型名（选模型后立即写回）。
    @discardableResult func updateGatewayModel(id: String, model: String) -> Bool
    /// 更新网关元数据（名称 / 模型 / 地址 / 是否需要 Key）。
    @discardableResult func updateGateway(id: String, name: String, model: String, url: String, requiresKey: Bool) -> Bool
    /// 删除网关元数据（API Key 由调用方另行从 Keychain 清理）。
    @discardableResult func deleteGateway(id: String) -> Bool
}

/// 内存核心实现：1:1 复刻 clipforge-native-final.html 的种子数据与闭环行为（含可撤销历史）。
/// 真实 Rust 核心链接后替换本实现即可；视图层无需改动。
final class InMemoryCoreStore: ObservableObject, ClipForgeCoreProviding {
    @Published private(set) var clips: [ClipItem]
    @Published private(set) var groups: [ClipGroup]
    @Published private(set) var notes: [NoteItem]
    @Published private(set) var gateways: [GatewayItem]

    private var groupSeq = 0
    private var gatewaySeq = 0

    init(
        clips: [ClipItem] = InMemoryCoreStore.seedClips,
        groups: [ClipGroup] = InMemoryCoreStore.seedGroups,
        notes: [NoteItem] = InMemoryCoreStore.seedNotes,
        gateways: [GatewayItem] = InMemoryCoreStore.seedGateways
    ) {
        self.clips = clips
        self.groups = groups
        self.notes = notes
        self.gateways = gateways
    }

    // MARK: - 分组

    /// 归组并返回旧分组 ID（用于撤销）；条目不存在或未变化时返回 nil。
    @discardableResult
    func assignGroup(clipID: String, groupID: String?) -> String? {
        guard let index = clips.firstIndex(where: { $0.id == clipID }) else { return nil }
        let old = clips[index].groupID
        guard old != groupID else { return nil }
        clips[index].groupID = groupID
        return old
    }

    @discardableResult
    func createGroup(name: String, rule: String) -> ClipGroup {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        groupSeq += 1
        let id = "g_\(Int(Date().timeIntervalSince1970 * 1000))_\(groupSeq)"
        let group = ClipGroup(id: id, name: trimmed.isEmpty ? "新分组" : trimmed, rule: rule)
        groups.append(group)
        return group
    }

    @discardableResult
    func renameGroup(id: String, name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = groups.firstIndex(where: { $0.id == id }) else { return false }
        groups[index].name = trimmed
        return true
    }

    @discardableResult
    func updateGroup(id: String, name: String, rule: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = groups.firstIndex(where: { $0.id == id }) else { return false }
        groups[index].name = trimmed
        groups[index].rule = rule
        return true
    }

    /// 解散分组：只移除分组并清空成员 groupID，条目不删除。
    @discardableResult
    func dissolveGroup(id: String) -> ClipGroup? {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = groups.remove(at: index)
        for clipIndex in clips.indices where clips[clipIndex].groupID == id {
            clips[clipIndex].groupID = nil
        }
        return removed
    }

    /// 撤销解散：恢复分组并把原先成员重新归组。
    func restoreGroup(_ group: ClipGroup, clipIDs: [String]) {
        if !groups.contains(where: { $0.id == group.id }) {
            groups.append(group)
        }
        let ids = Set(clipIDs)
        for index in clips.indices where ids.contains(clips[index].id) {
            clips[index].groupID = group.id
        }
    }

    /// 整体替换用户分组列表（供设置页增删改与排序持久化同步）。
    func replaceGroups(_ next: [ClipGroup]) {
        groups = next
    }

    // MARK: - 条目与原子文本能力

    @discardableResult
    func updateClipContent(clipID: String, content: String) -> Bool {
        guard let index = clips.firstIndex(where: { $0.id == clipID }) else { return false }
        clips[index].content = content
        clips[index].title = ClipStyle.firstLine(content)
        clips[index].fields = ClipStyle.extractFields(content: content, url: clips[index].url)
        clips[index].isSensitive = ClipboardPrivacy.isSensitive(content)
        return true
    }

    func setClipFavorite(clipID: String, favorite: Bool) {
        guard let index = clips.firstIndex(where: { $0.id == clipID }) else { return }
        clips[index].isFavorite = favorite
    }

    /// 更新指定条目的标签（内存回退模式用，真实模式走 Rust SQLite）。
    func setClipTags(clipID: String, tags: [String]) {
        guard let index = clips.firstIndex(where: { $0.id == clipID }) else { return }
        clips[index].tags = tags
    }

    /// 删除指定条目（收藏保护由调用方判断）。
    @discardableResult
    func deleteClip(clipID: String) -> Bool {
        guard let index = clips.firstIndex(where: { $0.id == clipID }) else { return false }
        clips.remove(at: index)
        return true
    }

    /// 把实时监听捕获的新条目插到内存列表顶部（无 DB 环境回退）。
    func insertClip(_ clip: ClipItem) {
        clips.removeAll { $0.id == clip.id }
        clips.insert(clip, at: 0)
    }

    /// 敏感凭据脱敏：拦截 sk- / Bearer / ghp_ / AWS AKIA，输出稳定占位符。
    func redactSecrets(_ text: String) -> String {
        var result = text
        result = replace(#"sk-[A-Za-z0-9_-]+"#, in: result, with: "[REDACTED:sk]")
        result = replace(#"(?i)Bearer\s+[A-Za-z0-9._\-]+"#, in: result, with: "Bearer [REDACTED]")
        result = replace(#"ghp_[A-Za-z0-9]+"#, in: result, with: "[REDACTED:ghp]")
        result = replace(#"AKIA[0-9A-Z]{16}"#, in: result, with: "[REDACTED:aws]")
        return result
    }

    func compactSingleLine(_ text: String) -> String {
        text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 从 Markdown `- [ ]` / 有序列表 `1)` / `1.` 中提取 Todo 文本。
    func extractTodos(from text: String) -> [String] {
        var result: [String] = []
        for raw in text.components(separatedBy: .newlines) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("- [ ] ") || line.hasPrefix("- [x] ") || line.hasPrefix("- [X] ") {
                line = String(line.dropFirst(6))
            } else if line.hasPrefix("- ") {
                line = String(line.dropFirst(2))
            } else if let range = line.range(of: #"^\d+[\).]\s+"#, options: .regularExpression) {
                line = String(line[range.upperBound...])
            } else {
                continue
            }
            line = line.trimmingCharacters(in: .whitespaces)
            if !line.isEmpty { result.append(line) }
        }
        return result
    }

    // MARK: - 随记 / Todo

    @discardableResult
    func toggleTodo(noteID: String, todoID: UUID) -> TodoItem? {
        guard let noteIndex = notes.firstIndex(where: { $0.id == noteID }),
              let todoIndex = notes[noteIndex].todos.firstIndex(where: { $0.id == todoID }) else {
            return nil
        }
        notes[noteIndex].todos[todoIndex].done.toggle()
        return notes[noteIndex].todos[todoIndex]
    }

    func markTodoSynced(noteID: String, todoID: UUID, synced: Bool) {
        guard let noteIndex = notes.firstIndex(where: { $0.id == noteID }),
              let todoIndex = notes[noteIndex].todos.firstIndex(where: { $0.id == todoID }) else {
            return
        }
        notes[noteIndex].todos[todoIndex].synced = synced
    }

    @discardableResult
    func addNote(title: String, body: String, category: NoteCategory) -> NoteItem {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let previewText = cleanBody.split(separator: "\n").joined(separator: " ")
        let todos = extractTodos(from: cleanBody).map { TodoItem(text: $0) }
        let note = NoteItem(
            id: "n_\(UUID().uuidString.prefix(8))",
            category: category,
            title: trimmedTitle.isEmpty ? "未命名随记" : trimmedTitle,
            updated: "刚刚",
            syncedNotes: false,
            preview: String(previewText.prefix(48)),
            body: cleanBody,
            todos: todos
        )
        notes.insert(note, at: 0)
        return note
    }

    func setNoteSynced(id: String, synced: Bool) {
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return }
        notes[index].syncedNotes = synced
    }

    // MARK: - 网关

    @discardableResult
    func addGateway(name: String, model: String, url: String, requiresKey: Bool) -> GatewayItem {
        gatewaySeq += 1
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let gateway = GatewayItem(
            id: "gw_\(Int(Date().timeIntervalSince1970 * 1000))_\(gatewaySeq)",
            name: trimmed.isEmpty ? "自定义网关" : trimmed,
            model: model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "custom" : model,
            url: url,
            isDefault: false,
            requiresKey: requiresKey,
            latency: "未测速"
        )
        gateways.append(gateway)
        return gateway
    }

    func setDefaultGateway(id: String) {
        guard gateways.contains(where: { $0.id == id }) else { return }
        for index in gateways.indices {
            gateways[index].isDefault = gateways[index].id == id
        }
    }

    func setGatewayLatency(id: String, latency: String) {
        guard let index = gateways.firstIndex(where: { $0.id == id }) else { return }
        gateways[index].latency = latency
    }

    @discardableResult
    func updateGatewayModel(id: String, model: String) -> Bool {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = gateways.firstIndex(where: { $0.id == id }) else { return false }
        gateways[index].model = trimmed
        return true
    }

    @discardableResult
    func updateGateway(id: String, name: String, model: String, url: String, requiresKey: Bool) -> Bool {
        guard let index = gateways.firstIndex(where: { $0.id == id }) else { return false }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty { gateways[index].name = trimmedName }
        if !trimmedModel.isEmpty { gateways[index].model = trimmedModel }
        if !trimmedURL.isEmpty { gateways[index].url = trimmedURL }
        gateways[index].requiresKey = requiresKey
        return true
    }

    @discardableResult
    func deleteGateway(id: String) -> Bool {
        guard let index = gateways.firstIndex(where: { $0.id == id }) else { return false }
        gateways.remove(at: index)
        return true
    }

    // MARK: - 内部工具

    private func replace(_ pattern: String, in text: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: replacement)
    }

    // MARK: - 种子数据（1:1 复刻 clipforge-native-final.html）

    /// 「Todo」默认分组已下线（用户要求单独维护）：不再种子化；历史库里残留的 todo 分组由 `visibleGroups` 过滤隐藏。
    static let seedGroups: [ClipGroup] = [
        ClipGroup(id: "work", name: "工作", rule: "来源 Cursor / Slack / Mail"),
        ClipGroup(id: "prompt", name: "提示词", rule: "含 {{变量}} 或指令句式")
    ]

    static let seedClips: [ClipItem] = [
        ClipItem(
            id: "1", kind: "PROMPT", groupID: "prompt", app: "Cursor", time: "刚刚", isFavorite: true,
            title: "帮我写个周报，简洁专业，突出 {{project}} 量化结果",
            content: "帮我写个周报，要简洁专业，突出 {{project}} 的量化结果，面向 $TEAM_LEAD，不要废话。",
            sense: SenseHint(text: "感知到提示词 · 可一键结构化优化", cta: "派发优化", mode: .dispatch, warn: false),
            fields: [ClipField(k: "VAR", v: "{{project}}"), ClipField(k: "AUDIENCE", v: "$TEAM_LEAD")],
            diffAfter: "角色：技术周报助手\n任务：面向 $TEAM_LEAD 撰写周报，突出 {{project}} 量化结果\n约束：只用事实，每项一句话\n输出：本周完成 / 风险 / 下周计划"
        ),
        ClipItem(
            id: "2", kind: "INVOICE", groupID: "work", app: "Mail", time: "3 分钟前", isFavorite: false,
            title: "Invoice INV-2291 · $1,240.00 · Due Sep 14",
            content: "Invoice: INV-2291\nTotal: $1,240.00\nDue Date: Sep 14, 2026\nBilling: billing@acme.dev",
            sense: SenseHint(text: "识别到账单字段 · 点击单独复制", cta: "看字段", mode: .preview, warn: false),
            fields: [ClipField(k: "NO", v: "INV-2291"), ClipField(k: "TOTAL", v: "$1,240.00"), ClipField(k: "DUE", v: "Sep 14, 2026")],
            diffAfter: "- [ ] 2026-09-14 前完成 INV-2291 付款（$1,240.00）"
        ),
        ClipItem(
            id: "3", kind: "TODO", groupID: "todo", app: "Slack", time: "8 分钟前", isFavorite: true,
            title: "发布前确认：Keychain 托管、提醒事项同步、测速验收",
            content: "发布前确认三件事：\n1) API Key 迁入 macOS Keychain\n2) Todo 双向打通 Apple 提醒事项 (EventKit)\n3) 网关测速与超时降级验收",
            sense: SenseHint(text: "识别到待办 · 可直接写入 Apple 提醒事项", cta: "同步 Todo", mode: .dispatch, warn: false),
            fields: [ClipField(k: "ITEM 1", v: "Keychain 托管"), ClipField(k: "ITEM 2", v: "EventKit 提醒事项")],
            diffAfter: "- [ ] API Key 迁入 macOS Keychain\n- [ ] Todo 双向打通 Apple 提醒事项\n- [ ] 网关测速与降级验收"
        ),
        ClipItem(
            id: "4", kind: "ENV", groupID: nil, app: "iTerm2", time: "19 分钟前", isFavorite: false,
            title: "OPENAI_API_KEY=sk-proj-clipforge-demo-key",
            content: "export OPENAI_API_KEY=sk-proj-clipforge-demo-key\n请帮我写一个 {{env}} 启动脚本。",
            sense: SenseHint(text: "检测到疑似密钥 · 派发前建议先脱敏", cta: "去脱敏", mode: .dispatch, warn: true),
            fields: [ClipField(k: "SECRET", v: "sk-proj…(已脱敏)"), ClipField(k: "ENV", v: "{{env}}")],
            diffAfter: "export OPENAI_API_KEY=[REDACTED:sk]\n请帮我写一个 {{env}} 启动脚本。"
        ),
        ClipItem(
            id: "5", kind: "LOG", groupID: "work", app: "Terminal", time: "41 分钟前", isFavorite: true,
            title: "SIGTRAP: AXUIElementCreateSystemWide off main thread",
            content: "Exception Type: EXC_BREAKPOINT (SIGTRAP)\nCalled AXUIElementCreateSystemWide() off main thread.\nFix: Query frontmostApplication() first.",
            sense: SenseHint(text: "感知到崩溃日志 · 可派发 Codex / Claude 诊断", cta: "派发诊断", mode: .dispatch, warn: false),
            fields: [ClipField(k: "SIGNAL", v: "SIGTRAP"), ClipField(k: "API", v: "AXUIElementCreateSystemWide")],
            diffAfter: "根因：后台线程调用 AXUIElementCreateSystemWide 触发主线程隔离。\n修复：改用 frontmostApplication() + AXUIElementCreateApplication(pid)。"
        ),
        ClipItem(
            id: "6", kind: "CODE", groupID: "work", app: "Xcode", time: "1 小时前", isFavorite: false,
            title: "anchor_companion_frame(main, visible, width)",
            content: "pub fn anchor_companion_frame(main: NSRect, visible: NSRect, width: f64) -> NSRect {\n    let right = main.max_x() + 10.0;\n    if right + width <= visible.max_x() { /* right */ } else { /* flip left */ }\n}",
            sense: nil,
            fields: [ClipField(k: "FN", v: "anchor_companion_frame")],
            diffAfter: "// 优先停靠主面板右侧 +10pt；溢出自动左翻 -10pt。"
        )
    ]

    static let seedNotes: [NoteItem] = [
        NoteItem(
            id: "n1", category: .todo, title: "ClipForge 原生 v2 里程碑", updated: "今天 15:25", syncedNotes: false,
            preview: "基于 v3 质感：去冗余按钮 + 拖拽分组 + 外部 Agent 派发 + 提醒事项打通…",
            body: "以剪贴板感知为入口，把随记、Todo 与外部 Agent 派发收束在一套克制流畅的原生界面里。",
            todos: [
                TodoItem(text: "敲定 v3 精修终稿原型", done: true, synced: true),
                TodoItem(text: "抽离 crates/clipforge-core + UniFFI", done: false, synced: true),
                TodoItem(text: "接入 EventKit 双向同步 Apple 提醒事项", done: false, synced: true),
                TodoItem(text: "Keychain 接管全部网关 API Key", done: false, synced: false)
            ]
        ),
        NoteItem(
            id: "n2", category: .prompt, title: "技术周报结构化模板", updated: "昨天", syncedNotes: true,
            preview: "角色：技术周报助手。突出 {{project}} 量化结果…",
            body: "角色：你是研发团队的技术周报助手。\n任务：基于本周记录撰写简洁周报，突出 {{project}} 量化结果。\n输出：本周完成 / 阻塞风险 / 下周计划。",
            todos: []
        ),
        NoteItem(
            id: "n3", category: .prompt, title: "版本更新文案草稿", updated: "12 月 22 日", syncedNotes: true,
            preview: "≤8ms 唤起、~32MB 常驻、原生提醒事项打通…",
            body: "ClipForge 原生版：≤8ms 唤起、~32MB 内存、无框锚定预览、Bear 式随记与外部 Agent 一键派发。",
            todos: []
        )
    ]

    static let seedGateways: [GatewayItem] = [
        GatewayItem(id: "ds", name: "DeepSeek · Flash", model: "deepseek-v4.1-flash", url: "https://api.deepseek.com/v1", isDefault: true, requiresKey: true, latency: "190 ms"),
        GatewayItem(id: "ol", name: "Ollama · 本地", model: "qwen3:8b", url: "http://127.0.0.1:11434/v1", isDefault: false, requiresKey: false, latency: "38 ms"),
        GatewayItem(id: "oa", name: "OpenAI 兼容", model: "gpt-4.1-mini", url: "https://api.openai.com/v1", isDefault: false, requiresKey: true, latency: "412 ms")
    ]
}

// MARK: - 真实 Rust 核心接缝（协调者验收后启用）
//
// 链接 `libclipforge_core.a` 后新增：
//   final class ClipForgeNativeCoreBridge: ClipForgeCoreProviding { ... }
// 约定 C ABI（与 crates/clipforge-core/src/ffi.rs 对齐）：
//   - clipforge_core_create(config_json) -> opaque handle
//   - clipforge_core_dispatch(handle, command_json) -> malloc JSON (由 clipforge_core_free 释放)
//   - 命令：groups.* / clips.* / notes.* / gateways.* / guard.redact / anchor.compute
// 然后把 `AppModel.init(core:)` 默认实现从 `InMemoryCoreStore()` 换成 `ClipForgeNativeCoreBridge()` 即可。
