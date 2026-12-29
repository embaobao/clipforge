import AppKit
import SwiftUI
import Foundation
import Combine

extension Notification.Name {
    /// 请求打开独立 Hosts 管理窗口（设置卡片 / 菜单栏统一入口）。
    static let cfOpenHostsWindow = Notification.Name("dev.clipforge.openHostsWindow")
    /// Hosts 方案或分组发生变更，通知菜单栏与设置卡片刷新精简快照。
    static let cfHostsDidChange = Notification.Name("dev.clipforge.hostsDidChange")
    /// Hosts 窗口可见性变化（userInfo["visible"]: Bool），用于启停窗口期 1.5s mtime 监听。
    static let cfHostsWindowVisibilityChanged = Notification.Name("dev.clipforge.hostsWindowVisibilityChanged")
}

/// 独立 Hosts 管理工作台窗口控制器（单例复用）：标准原生可缩放窗口，记忆位置与尺寸，关闭不销毁内容状态。
final class HostsWindowController: NSObject, NSWindowDelegate {
    static let shared = HostsWindowController()
    /// 默认窗口尺寸 860×560，最小 680×440。
    static let defaultSize = NSSize(width: 860, height: 560)
    static let minSize = NSSize(width: 680, height: 440)
    private static let autosaveName = "ClipForgeHostsWindow"
    private var window: NSWindow?

    /// 窗口当前是否可见（供工作台 mtime 监听自检，关闭窗口立即 0% CPU）。
    var isVisible: Bool { window?.isVisible ?? false }

    /// 显示并置前窗口（首次创建时恢复记忆位置，无记忆则居中）。
    func show() {
        if window == nil { window = makeWindow() }
        guard let window else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        postVisibility(true)
    }

    /// 已可见且 App 在前台时收起，否则显示置前。
    func toggle() {
        guard let window, window.isVisible, NSApp.isActive else { show(); return }
        window.orderOut(nil)
        postVisibility(false)
    }

    func windowWillClose(_ notification: Notification) { postVisibility(false) }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.title = "Hosts 管理"
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.isOpaque = true
        window.backgroundColor = .windowBackgroundColor
        window.minSize = Self.minSize
        window.delegate = self
        let hosting = NSHostingView(rootView: HostsManagerView())
        hosting.frame = NSRect(origin: .zero, size: Self.defaultSize)
        hosting.autoresizingMask = [.width, .height]
        window.contentView = hosting
        window.setFrameAutosaveName(Self.autosaveName)
        if !window.setFrameUsingName(Self.autosaveName) {
            window.setContentSize(Self.defaultSize)
            window.center()
        }
        return window
    }

    private func postVisibility(_ visible: Bool) {
        NotificationCenter.default.post(
            name: .cfHostsWindowVisibilityChanged, object: nil, userInfo: ["visible": visible]
        )
    }
}

/// Hosts 工作台状态模型：承接方案加载、300ms 防抖自动校验热应用、整组/单方案切换、远程拉取与窗口可见期 mtime 监听；
/// 与 `HostsManagerView` 分离以保持视图文件纯粹且不超 500 行。
final class HostsWorkbenchModel: ObservableObject {
    enum Selection: Hashable {
        case system, profile(String), new
        var isEditor: Bool { if case .profile = self { return true }; return self == .new }
    }
    struct Notice: Equatable { let text: String; let isError: Bool }
    struct GroupSection: Identifiable { let summary: HostsGroupSummary; let profiles: [HostProfile]; var id: String { summary.name } }
    struct Draft { var id = ""; var title = ""; var group = ""; var content = ""; var remoteURL = ""; var enabled = true }
    enum StatusBadge {
        case applied, applying, invalid, synced, needsAuth, idle
        var style: (title: String, color: Color, bg: Color) {
            switch self {
            case .applied: return ("已生效", CFColor.green, CFColor.greenSoft)
            case .applying: return ("应用中…", CFColor.blue, CFColor.blueSoft)
            case .invalid: return ("校验有误", CFColor.red, CFColor.redSoft)
            case .synced: return ("已同步 Agent", CFColor.blue, CFColor.blueSoft)
            case .needsAuth: return ("需一次授权", CFColor.amber, CFColor.amberSoft)
            case .idle: return ("未保存", CFColor.ink3, CFColor.well)
            }
        }
    }
    enum NewGroupMode: Equatable { case createProfile, assignDraft }

    @Published var list: HostsListResponse?
    @Published var backups: [HostsBackupItem] = []
    @Published var selection: Selection = .system
    @Published var draft = Draft()
    @Published var validation: HostsValidateResponse?
    @Published var notice: Notice?
    @Published var isDirty = false
    @Published var syncedFlash = false
    @Published var busy = false
    @Published var hostsWritable = false
    @Published var searchText = ""
    @Published var collapsedGroups: Set<String> = []
    @Published var showRemotePopover = false
    @Published var newGroupMode: NewGroupMode?
    @Published var newGroupName = ""
    @Published var pendingDelete: HostProfile?
    private var saveDebounceTask: Task<Void, Never>?
    private var watchTask: Task<Void, Never>?
    private var lastStoreModDate: Date?
    private var isInitialized = false

    // MARK: - 派生状态

    var displayedGroups: [GroupSection] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matched = (list?.profiles ?? []).filter { query.isEmpty || $0.title.lowercased().contains(query)
            || $0.effectiveGroupName.lowercased().contains(query) || $0.content.lowercased().contains(query) }
        return groupSections.compactMap { summary in
            let profiles = matched.filter { $0.effectiveGroupName == summary.name }
            return query.isEmpty || !profiles.isEmpty ? GroupSection(summary: summary, profiles: profiles) : nil
        }
    }

    var groupSections: [HostsGroupSummary] {
        if let groups = list?.groups, !groups.isEmpty { return groups }
        let grouped = Dictionary(grouping: list?.profiles ?? []) { $0.effectiveGroupName }
        return grouped.map { name, profiles in
            HostsGroupSummary(name: name, profileCount: profiles.count, enabledCount: profiles.filter(\.enabled).count,
                              allEnabled: !profiles.isEmpty && profiles.allSatisfy(\.enabled))
        }.sorted { left, right in
            if left.name == "默认" { return right.name != "默认" }
            if right.name == "默认" { return false }
            return left.name.localizedCompare(right.name) == .orderedAscending
        }
    }

    var knownGroupNames: [String] {
        var names = Set((list?.groups ?? []).map(\.name))
        for profile in list?.profiles ?? [] { names.insert(profile.effectiveGroupName) }
        let draft = draft.group.trimmingCharacters(in: .whitespacesAndNewlines)
        if !draft.isEmpty { names.insert(draft) }
        names.remove("默认")
        return names.sorted { $0.localizedCompare($1) == .orderedAscending }
    }

    var currentGroupForNew: String { if case .profile = selection { return draft.group }; return "" }
    var readOnlyText: String { list?.systemHosts ?? "正在读取 /etc/hosts…" }
    var entryCount: Int { selection.isEditor ? (validation?.entryCount ?? 0) : (list?.status.activeEntriesCount ?? 0) }
    var footerStatus: (hint: String?, color: Color) {
        guard selection.isEditor else { return (nil, CFColor.ink3) }
        if let error = validation?.errors.first { return (error, CFColor.red) }
        if let warning = validation?.warnings.first { return (warning, CFColor.amber) }
        return (isDirty ? "正在校验并热应用…" : nil, CFColor.ink3)
    }
    var liveBadge: StatusBadge {
        guard validation?.valid != false else { return .invalid }
        if isDirty { return .applying }
        return !hostsWritable ? .needsAuth : (syncedFlash ? .synced : .applied)
    }

    // MARK: - 生命周期

    func onAppear() { if !isInitialized { isInitialized = true; loadInitial() }; startWatching() }
    func onDisappear() { stopWatching() }
    func handleVisibility(_ visible: Bool) { if visible { startWatching() } else { stopWatching(); flushPendingAutoSave() } }
    func showNotice(_ text: String, error: Bool = false) {
        notice = Notice(text: text, isError: error)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(2600))
            if self?.notice?.text == text { self?.notice = nil }
        }
    }

    // MARK: - 加载、选择与草稿

    private func loadInitial() {
        hostsWritable = HostsAuthService.currentOwnerAndWritable().writable
        do {
            let next = try HostsService.list(); list = next; backups = (try? HostsService.backups()) ?? []; refreshStoreBaseline()
            if let first = next.profiles.first { selection = .profile(first.id); loadDraft(first) } else { selection = .system }
        } catch { showNotice("加载 Hosts 失败：\(error.localizedDescription)", error: true) }
    }

    func reloadList(keepDraft: Bool) {
        hostsWritable = HostsAuthService.currentOwnerAndWritable().writable
        do {
            let next = try HostsService.list()
            list = next; backups = (try? HostsService.backups()) ?? []; refreshStoreBaseline()
            if keepDraft {
                if !isDirty, case .profile(let id) = selection, let profile = next.profiles.first(where: { $0.id == id }),
                   draft.enabled != profile.enabled { draft.enabled = profile.enabled }
            } else { reconcileSelection(with: next) }
        } catch { showNotice("加载 Hosts 失败：\(error.localizedDescription)", error: true) }
    }

    private func reconcileSelection(with response: HostsListResponse) {
        switch selection {
        case .system, .new: break
        case .profile(let id):
            if let profile = response.profiles.first(where: { $0.id == id }) { loadDraft(profile) }
            else if let first = response.profiles.first { selection = .profile(first.id); loadDraft(first) }
            else { selection = .system; validation = nil; isDirty = false }
        }
    }

    func select(_ target: Selection) {
        guard target != selection else { return }
        flushPendingAutoSave()
        selection = target; syncedFlash = false
        switch target {
        case .system: validation = nil; isDirty = false
        case .new: break
        case .profile(let id): if let profile = list?.profiles.first(where: { $0.id == id }) { loadDraft(profile) }
        }
    }

    private func loadDraft(_ profile: HostProfile) {
        saveDebounceTask?.cancel(); saveDebounceTask = nil
        draft = Draft(id: profile.id, title: profile.title, group: profile.group ?? "", content: profile.content,
                      remoteURL: profile.remoteUrl ?? "", enabled: profile.enabled)
        isDirty = false
        validateDraft(profile.content)
    }

    private func validateDraft(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { validation = nil; return }
        do { validation = try HostsService.validate(content: text) }
        catch { validation = HostsValidateResponse(ok: false, valid: false, errors: [error.localizedDescription], warnings: [], entryCount: 0) }
    }

    // MARK: - 改完即生效：300ms 防抖校验 + 自动热应用

    func markEdited() {
        guard selection.isEditor else { return }
        isDirty = true; syncedFlash = false
        saveDebounceTask?.cancel()
        saveDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.autoSaveDraft(force: false, announce: false)
        }
    }

    func flushPendingAutoSave() {
        guard selection.isEditor, isDirty else { return }
        saveDebounceTask?.cancel(); saveDebounceTask = nil
        autoSaveDraft(force: true, announce: false)
    }

    func saveDraftImmediately() {
        guard selection.isEditor else { return }
        saveDebounceTask?.cancel(); saveDebounceTask = nil
        autoSaveDraft(force: true, announce: true)
    }

    private func autoSaveDraft(force: Bool, announce: Bool) {
        guard selection.isEditor, force || isDirty else { return }
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            validation = HostsValidateResponse(ok: false, valid: false, errors: ["方案名称不能为空"], warnings: [], entryCount: 0)
            return
        }
        do {
            let checked = try HostsService.validate(content: draft.content)
            validation = checked
            guard checked.valid else { return } // 校验有误时只保留草稿与红点提示，绝不写 /etc/hosts
            let group = draft.group.trimmingCharacters(in: .whitespacesAndNewlines)
            let remote = draft.remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let profile = HostProfile(
                id: draft.id, title: title, enabled: draft.enabled, kind: remote.isEmpty ? "local" : "remote",
                content: draft.content, remoteUrl: remote.isEmpty ? nil : remote,
                updatedAt: ISO8601DateFormatter().string(from: Date()), updatedBy: "human", group: group.isEmpty ? nil : group
            )
            let apply = hostsWritable
            let result = try HostsService.upsert(profile, apply: apply)
            isDirty = false
            if case .new = selection { selection = .profile(profile.id) }
            reloadList(keepDraft: true)
            if !apply { showNotice("已保存，点一次授权即自动生效") }
            else if announce, result.applied == true { showNotice("已保存并热应用") }
            NotificationCenter.default.post(name: .cfHostsDidChange, object: nil)
        } catch {
            isDirty = true
            showNotice("保存失败：\(error.localizedDescription)", error: true)
            reloadList(keepDraft: true)
        }
    }

    // MARK: - 方案与分组操作

    func newProfile(inGroup group: String) {
        flushPendingAutoSave()
        selection = .new; validation = nil; isDirty = true; syncedFlash = false
        draft = Draft(id: UUID().uuidString.lowercased(), title: "新方案", group: group == "默认" ? "" : group, content: "")
        autoSaveDraft(force: true, announce: false)
    }
    func setDraftGroup(_ name: String) { draft.group = name == "默认" ? "" : name; markEdited() }

    func confirmNewGroup() {
        let name = newGroupName.trimmingCharacters(in: .whitespacesAndNewlines)
        let mode = newGroupMode
        newGroupMode = nil; newGroupName = ""
        guard !name.isEmpty else { return }
        if mode == .assignDraft, selection.isEditor { setDraftGroup(name) } else { newProfile(inGroup: name) }
    }

    func toggleProfile(_ profile: HostProfile, enabled: Bool) {
        if selection == .profile(profile.id) { flushPendingAutoSave() }
        do {
            let result = try HostsService.toggle(id: profile.id, enabled: enabled, apply: true)
            reloadList(keepDraft: true)
            if selection == .profile(profile.id), !isDirty { draft.enabled = enabled }
            let action = enabled ? "开启" : "关闭"
            showNotice(result.applied == true ? "已\(action)「\(profile.title)」并热应用" : "已\(action)「\(profile.title)」")
            NotificationCenter.default.post(name: .cfHostsDidChange, object: nil)
        } catch { reloadList(keepDraft: true); showNotice("切换失败：\(error.localizedDescription)", error: true) }
    }

    func toggleGroup(_ group: HostsGroupSummary, enabled: Bool) {
        flushPendingAutoSave()
        do {
            let result = try HostsService.toggleGroup(name: group.name, enabled: enabled, apply: true)
            reloadList(keepDraft: true)
            let count = result.affectedIds?.count ?? group.profileCount
            let action = enabled ? "启用" : "关闭"
            showNotice(result.applied == true ? "已整组\(action)「\(group.name)」· \(count) 个方案并热应用" : "已整组\(action)「\(group.name)」")
            NotificationCenter.default.post(name: .cfHostsDidChange, object: nil)
        } catch { reloadList(keepDraft: true); showNotice("整组切换失败：\(error.localizedDescription)", error: true) }
    }

    func moveProfile(_ profile: HostProfile, toGroup group: String) {
        let target = group.isEmpty ? "默认" : group
        guard profile.effectiveGroupName != target else { return }
        flushPendingAutoSave()
        var updated = profile
        updated.group = group.isEmpty ? nil : group
        updated.updatedAt = ISO8601DateFormatter().string(from: Date()); updated.updatedBy = "human"
        do {
            _ = try HostsService.upsert(updated, apply: false)
            reloadList(keepDraft: true)
            if selection == .profile(profile.id), !isDirty { draft.group = updated.group ?? "" }
            showNotice("已移至「\(updated.effectiveGroupName)」")
            NotificationCenter.default.post(name: .cfHostsDidChange, object: nil)
        } catch { showNotice("移动分组失败：\(error.localizedDescription)", error: true) }
    }

    func duplicateProfile(_ profile: HostProfile) {
        flushPendingAutoSave()
        var copy = profile
        copy.id = UUID().uuidString.lowercased()
        copy.title = (profile.title.isEmpty ? "未命名方案" : profile.title) + " 副本"
        copy.enabled = false
        copy.updatedAt = ISO8601DateFormatter().string(from: Date()); copy.updatedBy = "human"
        do {
            _ = try HostsService.upsert(copy, apply: false)
            reloadList(keepDraft: true)
            selection = .profile(copy.id); loadDraft(copy)
            showNotice("已复制方案「\(copy.title)」")
            NotificationCenter.default.post(name: .cfHostsDidChange, object: nil)
        } catch { showNotice("复制失败：\(error.localizedDescription)", error: true) }
    }

    func confirmDelete() {
        guard let target = pendingDelete else { return }
        pendingDelete = nil
        let deletingSelected = selection == .profile(target.id)
        if deletingSelected { saveDebounceTask?.cancel(); saveDebounceTask = nil; isDirty = false } else { flushPendingAutoSave() }
        let keepDraft = isDirty
        do {
            if try HostsService.delete(id: target.id, apply: true) {
                if deletingSelected { selection = .system; validation = nil }
                reloadList(keepDraft: keepDraft)
                showNotice("方案已删除并热应用")
                NotificationCenter.default.post(name: .cfHostsDidChange, object: nil)
            } else { showNotice("删除失败：核心未确认删除", error: true) }
        } catch { reloadList(keepDraft: true); showNotice("删除失败：\(error.localizedDescription)", error: true) }
    }

    // MARK: - 授权、远程拉取、回滚与轻量同步

    func authorizeOnce() {
        switch HostsAuthService.authorizeOnce() {
        case .success:
            reloadList(keepDraft: true)
            if hostsWritable {
                _ = try? HostsService.apply(); reloadList(keepDraft: true)
                showNotice("已授权并热应用当前启用方案")
                NotificationCenter.default.post(name: .cfHostsDidChange, object: nil)
            } else { showNotice("授权完成但 /etc/hosts 仍不可写，请检查系统安全策略", error: true) }
        case .failure(let error): showNotice(error.localizedDescription, error: true)
        }
    }

    func revokeAuthorization() {
        switch HostsAuthService.revokeAuthorization() {
        case .success: reloadList(keepDraft: true); showNotice("已恢复 root:wheel 644，免密写入已撤销")
        case .failure(let error): showNotice(error.localizedDescription, error: true)
        }
    }

    func fetchRemote() {
        let raw = draft.remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            showNotice("请输入合法的 http/https 远程 URL", error: true); return
        }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    showNotice("拉取失败：远程地址返回非 2xx 状态", error: true); return
                }
                guard let text = String(data: data, encoding: .utf8) else {
                    showNotice("拉取失败：响应不是 UTF-8 文本", error: true); return
                }
                draft.content = text; draft.remoteURL = url.absoluteString; showRemotePopover = false
                markEdited()
                showNotice("已拉取远程内容（\(text.components(separatedBy: .newlines).count) 行），稍后自动保存生效")
            } catch { showNotice("拉取失败：\(error.localizedDescription)", error: true) }
        }
    }

    func rollback(_ backup: HostsBackupItem) {
        flushPendingAutoSave()
        do {
            let result = try HostsService.rollback(id: backup.id)
            reloadList(keepDraft: true)
            showNotice("已从快照 \(result.restoredBackupId) 恢复并刷新 DNS")
            NotificationCenter.default.post(name: .cfHostsDidChange, object: nil)
        } catch { showNotice("回滚失败：\(error.localizedDescription)", error: true) }
    }

    func flushDNS() { let ok = HostsAuthService.flushDNSCache(); showNotice(ok ? "DNS 缓存已刷新" : "刷新 DNS 缓存失败", error: !ok) }

    func copyMCP() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let ok = pasteboard.setString(HostsAuthService.mcpConfigSnippet(), forType: .string)
        showNotice(ok ? "已复制 Agent MCP Hosts 说明" : "复制失败，请检查剪贴板权限", error: !ok)
    }

    func isAgentActor(_ raw: String) -> Bool {
        let lower = raw.lowercased(); return lower == "mcp" || lower == "agent" || lower == "clipforge-mcp"
    }

    /// 仅在窗口可见期间每 1.5s 检查 hosts.json modificationDate；关闭窗口立即停止监听（0% CPU）。
    private func refreshStoreBaseline() {
        let attrs = try? FileManager.default.attributesOfItem(atPath: HostsService.defaultStorePath)
        lastStoreModDate = attrs?[.modificationDate] as? Date
    }

    private func startWatching() {
        guard watchTask == nil else { return }
        refreshStoreBaseline()
        watchTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1500))
                guard let self, !Task.isCancelled else { break }
                guard HostsWindowController.shared.isVisible else { self.stopWatching(); break }
                self.checkExternalStoreChange()
            }
        }
    }

    private func stopWatching() { watchTask?.cancel(); watchTask = nil }

    private func checkExternalStoreChange() {
        let attrs = try? FileManager.default.attributesOfItem(atPath: HostsService.defaultStorePath)
        guard let date = attrs?[.modificationDate] as? Date else { return }
        if let last = lastStoreModDate, date <= last { return }
        lastStoreModDate = date
        let dirty = isDirty
        reloadList(keepDraft: dirty) // 有未保存修改时只刷新侧栏，绝不冲掉用户正在输入的内容
        if !dirty { showSyncedFlash() }
    }

    private func showSyncedFlash() {
        syncedFlash = true
        showNotice("已同步 Agent 变更")
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(2400))
            self?.syncedFlash = false
        }
    }
}
