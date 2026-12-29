import SwiftUI
import Foundation

/// 「Hosts 管理」设置页：SwitchHosts 式左右双栏，极简苹果风。
/// 左侧为系统 /etc/hosts 只读视图 + 方案列表（开关即热生效、人/MCP 来源角标、新建）；
/// 右侧为方案编辑（远程 URL 拉取、等宽编辑器、⌘/ 注释、实时校验、预览、保存并热应用、回滚）。
/// 全部数据经 `HostsService` 走单源 C ABI，与外部 Agent 的 `clipforge-mcp` 共用 hosts.json 与备份。
struct SettingsHostsSection: View {
    private enum Selection: Hashable { case system, profile(String), new }
    private struct Notice: Equatable { var text: String; var isError: Bool }
    @Environment(\.cfCopyToPasteboard) private var copyToPasteboard
    @State private var list: HostsListResponse?
    @State private var backups: [HostsBackupItem] = []
    @State private var selection: Selection = .system
    @State private var draftID = ""
    @State private var draftTitle = ""
    @State private var draftContent = ""
    @State private var draftRemoteURL = ""
    @State private var draftEnabled = true
    @State private var validation: HostsValidateResponse?
    @State private var notice: Notice?
    @State private var busy = false
    @State private var hostsOwner = "root"
    @State private var hostsWritable = false
    @State private var confirmDelete = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsTitleBlock(
                title: "Hosts 管理",
                subtitle: "像 SwitchHosts 一样管理 hosts 方案：开关热切换、一键回滚，本机 Agent 也可经 MCP 共管。"
            )
            toolbar
            if let notice { banner(notice) }
            HStack(alignment: .top, spacing: 12) { sidebar; detail }
            Text("Agent MCP 已接通（7 个 clipforge.hosts.* 工具）· 仅改动 ClipForge 托管区块，写入前自动备份")
                .font(.cfSans(10.5)).foregroundStyle(CFColor.ink3).frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { reload() }
        .alert("删除方案？", isPresented: $confirmDelete) {
            Button("删除", role: .destructive) { deleteCurrent() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除「\(draftTitle.isEmpty ? "未命名方案" : draftTitle)」，不会立即改动已写入的托管区块。")
        }
    }
    // MARK: - 顶部状态与工具条
    private var toolbar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(hostsWritable ? CFColor.green : CFColor.amber).frame(width: 7, height: 7)
                Text(hostsWritable ? "已免密授权 · \(hostsOwner)" : "需一次授权 · \(hostsOwner):wheel")
                    .font(.cfSans(11, .medium)).foregroundStyle(CFColor.ink).lineLimit(1)
            }
            .padding(.horizontal, 9).frame(height: 26)
            .background(Capsule(style: .continuous).fill(hostsWritable ? CFColor.greenSoft : CFColor.amberSoft))
            CFButton(hostsWritable ? "撤销授权" : "一次授权", height: 26) {
                hostsWritable ? revokeAuthorization() : authorizeOnce()
            }
            Spacer(minLength: 0)
            CFButton("刷新 DNS", height: 26) { flushDNS() }
            backupsMenu
            CFButton("刷新", height: 26) { reload() }.help("重新读取 hosts.json，同步 Agent MCP 的最新修改")
            CFButton("复制 MCP 说明", height: 26) { copyMCP() }
        }
    }
    private var backupsMenu: some View {
        Menu {
            if backups.isEmpty {
                Button("暂无备份") {}.disabled(true)
            } else {
                ForEach(backups) { backup in
                    Button("\(backup.createdAt) · \(backup.lines) 行") { rollback(backup) }
                }
            }
        } label: {
            Text("历史回滚 ▾").font(.cfSans(11.5, .medium)).foregroundStyle(CFColor.ink)
                .padding(.horizontal, 9).frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(CFColor.well))
        }
        .menuStyle(.borderlessButton).fixedSize().help("从自动快照一键恢复 /etc/hosts")
    }
    private func banner(_ item: Notice) -> some View {
        let tint = item.isError ? CFColor.red : CFColor.green
        let fill = item.isError ? CFColor.redSoft : CFColor.greenSoft
        return HStack(spacing: 6) {
            Image(systemName: item.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 10, weight: .semibold))
            Text(item.text).font(.cfSans(11)).lineLimit(2)
            Spacer(minLength: 0)
            Button { notice = nil } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
            }.buttonStyle(.plain)
        }
        .foregroundStyle(tint).padding(.horizontal, 10).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(fill))
    }
    // MARK: - 左栏
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("方案").font(.cfSans(11, .semibold)).foregroundStyle(CFColor.ink2)
                Spacer(minLength: 0)
                CFButton("+ 新建", kind: .ghost, height: 22) { newProfile() }
            }.padding(.horizontal, 2)
            VStack(spacing: 0) {
                systemRow
                if let profiles = list?.profiles, !profiles.isEmpty {
                    RowDivider()
                    ForEach(Array(profiles.enumerated()), id: \.element.id) { index, profile in
                        if index > 0 { RowDivider() }
                        profileRow(profile)
                    }
                }
            }
            .padding(.horizontal, 5).padding(.vertical, 4).background(cardBackground)
            if let warnings = list?.warnings, !warnings.isEmpty {
                Text(warnings.joined(separator: "\n"))
                    .font(.cfSans(10)).foregroundStyle(CFColor.amber).lineLimit(3).padding(.horizontal, 4)
            }
        }.frame(width: 210, alignment: .topLeading)
    }
    private var systemRow: some View {
        Button { selection = .system; validation = nil } label: {
            HStack(spacing: 7) {
                SquircleIconBadge(symbol: "gearshape.2", tint: CFColor.ink3, size: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text("系统 /etc/hosts").font(.cfSans(12, .medium)).foregroundStyle(CFColor.ink).lineLimit(1)
                    Text("只读查看").font(.cfSans(10)).foregroundStyle(CFColor.ink3)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7).padding(.vertical, 7).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(selection == .system ? CFColor.wellStrong : Color.clear))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    private func profileRow(_ profile: HostProfile) -> some View {
        let badge = actorBadge(profile.updatedBy)
        return HStack(spacing: 5) {
            Button { select(profile) } label: {
                HStack(spacing: 5) {
                    Text(profile.title.isEmpty ? "未命名方案" : profile.title)
                        .font(.cfSans(12, selection == .profile(profile.id) ? .semibold : .regular))
                        .foregroundStyle(CFColor.ink).lineLimit(1)
                    if let badge {
                        Text(badge).font(.cfMono(8.5, .semibold))
                            .foregroundStyle(badge == "MCP" ? CFColor.blueInk : CFColor.ink3)
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(Capsule().fill(badge == "MCP" ? CFColor.blueSoft : CFColor.well))
                    }
                    Spacer(minLength: 0)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Toggle("", isOn: Binding(get: { profile.enabled },
                                   set: { enabled in toggleProfile(profile, enabled: enabled) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                .help(profile.enabled ? "关闭并立即热应用" : "开启并立即热应用")
        }
        .padding(.horizontal, 7).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(selection == .profile(profile.id) ? CFColor.wellStrong : Color.clear))
    }
    // MARK: - 右栏
    @ViewBuilder
    private var detail: some View {
        if selection == .system { systemPane } else { editorPane }
    }
    private var systemPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("/etc/hosts（只读）").font(.cfSans(12.5, .semibold)).foregroundStyle(CFColor.ink)
                Spacer(minLength: 0)
                if let status = list?.status {
                    Text("活跃条目 \(status.activeEntriesCount) · 启用 \(status.enabledCount)/\(status.profileCount)")
                        .font(.cfMono(9.5)).foregroundStyle(CFColor.ink3).lineLimit(1)
                }
            }
            ScrollView(.vertical, showsIndicators: true) {
                Text(list?.systemHosts ?? "正在读取 /etc/hosts…")
                    .font(.cfMono(11)).foregroundStyle(CFColor.ink).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10).frame(minHeight: 250, maxHeight: 280)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(CFColor.well))
            if let block = list?.managedBlock, !block.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("当前托管区块").font(.cfSans(10.5, .semibold)).foregroundStyle(CFColor.ink2)
                    ScrollView(.vertical, showsIndicators: true) {
                        Text(block).font(.cfMono(10)).foregroundStyle(CFColor.ink2)
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 86)
                }.padding(8)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(CFColor.well))
            }
            Text("仅改动 # --- ClipForge Hosts START/END --- 之间的托管区块，区块外系统内容逐字节保留。")
                .font(.cfSans(10)).foregroundStyle(CFColor.ink3)
        }
        .padding(12).frame(maxWidth: .infinity, minHeight: 390, alignment: .topLeading)
        .background(cardBackground)
    }
    private var editorPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            inputField("方案名称", text: $draftTitle)
            HStack(spacing: 6) {
                inputField("远程 URL（可选，http/https）", text: $draftRemoteURL)
                CFButton(busy ? "拉取中…" : "拉取更新", height: 28) { fetchRemote() }
                    .disabled(busy || draftRemoteURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            HStack(spacing: 6) {
                Text("内容").font(.cfSans(11, .semibold)).foregroundStyle(CFColor.ink2)
                Spacer(minLength: 0)
                CFButton("注释切换 ⌘/", kind: .ghost, height: 22) { toggleComment() }
            }
            ZStack(alignment: .topLeading) {
                TextEditor(text: $draftContent)
                    .font(.cfMono(11)).scrollContentBackground(.hidden).padding(5)
                    .onChange(of: draftContent) { _, value in validateDraft(value) }
                if draftContent.isEmpty {
                    Text("例如：\n127.0.0.1 local.example.com\n::1 ipv6.example.com")
                        .font(.cfMono(11)).foregroundStyle(CFColor.ink3.opacity(0.75))
                        .padding(.horizontal, 10).padding(.vertical, 9).allowsHitTesting(false)
                }
            }
            .frame(minHeight: 190, maxHeight: 220)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(CFColor.well))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(CFColor.hairline, lineWidth: 0.5))
            .background {
                Button("") { toggleComment() }
                    .keyboardShortcut("/", modifiers: .command).frame(width: 0, height: 0).opacity(0)
            }
            validationStrip
            HStack(spacing: 8) {
                CFButton("删除", height: 28) {
                    if case .profile = selection { confirmDelete = true }
                }.disabled(!canDeleteCurrent)
                Spacer(minLength: 0)
                CFButton("预览变更", height: 28) { previewCurrent() }
                CFButton("保存并热应用", kind: .blue, height: 28) { saveCurrent() }
            }
        }
        .padding(12).frame(maxWidth: .infinity, minHeight: 390, alignment: .topLeading)
        .background(cardBackground)
    }
    @ViewBuilder
    private var validationStrip: some View {
        if let validation {
            if !validation.errors.isEmpty {
                messageLine(validation.errors.joined(separator: "；"),
                            tint: CFColor.red, fill: CFColor.redSoft, icon: "xmark.octagon.fill")
            } else if !validation.warnings.isEmpty {
                messageLine(validation.warnings.joined(separator: "；"),
                            tint: CFColor.amber, fill: CFColor.amberSoft, icon: "exclamationmark.triangle.fill")
            } else {
                Text("校验通过 · \(validation.entryCount) 条有效记录")
                    .font(.cfSans(10.5)).foregroundStyle(CFColor.green)
            }
        }
    }
    private func messageLine(_ text: String, tint: Color, fill: Color, icon: String) -> some View {
        HStack(alignment: .top, spacing: 5) {
            Image(systemName: icon).font(.system(size: 10, weight: .semibold))
            Text(text).font(.cfSans(10.5)).lineLimit(3)
            Spacer(minLength: 0)
        }.foregroundStyle(tint).padding(.horizontal, 8).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(fill))
    }
    private func inputField(_ placeholder: String, text: Binding<String>) -> some View {
        TextField("", text: text, prompt: Text(placeholder).foregroundColor(CFColor.ink3))
            .textFieldStyle(.plain).font(.cfSans(12)).foregroundStyle(CFColor.ink)
            .padding(.horizontal, 8).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(CFColor.well))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(CFColor.hairline, lineWidth: 0.5))
    }
    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: DesignTokens.rCard, style: .continuous)
            .fill(CFColor.elevated).shadow(color: CFColor.shadowSoft, radius: 5, x: 0, y: 2)
    }
    private var canDeleteCurrent: Bool {
        if case .profile = selection { return true }; return false
    }
    // MARK: - 数据加载与选择
    private func reload() {
        let auth = HostsAuthService.currentOwnerAndWritable()
        hostsOwner = auth.owner; hostsWritable = auth.writable
        do {
            let next = try HostsService.list()
            list = next
            backups = (try? HostsService.backups()) ?? []
            reconcileSelection(with: next.profiles)
        } catch {
            notice = Notice(text: "加载 Hosts 失败：\(error.localizedDescription)", isError: true)
        }
    }
    private func reconcileSelection(with profiles: [HostProfile]) {
        switch selection {
        case .system, .new: break
        case .profile(let id):
            if let profile = profiles.first(where: { $0.id == id }) { loadDraft(profile) }
            else if let first = profiles.first { selection = .profile(first.id); loadDraft(first) }
            else { selection = .system; validation = nil }
        }
    }
    private func select(_ profile: HostProfile) {
        selection = .profile(profile.id); loadDraft(profile)
    }
    private func loadDraft(_ profile: HostProfile) {
        draftID = profile.id; draftTitle = profile.title; draftContent = profile.content
        draftRemoteURL = profile.remoteUrl ?? ""; draftEnabled = profile.enabled
        validateDraft(profile.content)
    }
    private func newProfile() {
        selection = .new; draftID = UUID().uuidString.lowercased()
        draftTitle = ""; draftContent = ""; draftRemoteURL = ""; draftEnabled = true; validation = nil
    }
    private func currentProfile() -> HostProfile {
        let remote = draftRemoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return HostProfile(
            id: draftID, title: draftTitle.trimmingCharacters(in: .whitespacesAndNewlines),
            enabled: draftEnabled, kind: remote.isEmpty ? "local" : "remote", content: draftContent,
            remoteUrl: remote.isEmpty ? nil : remote,
            updatedAt: ISO8601DateFormatter().string(from: Date()), updatedBy: "human"
        )
    }
    private func actorBadge(_ raw: String) -> String? {
        let lower = raw.lowercased()
        return (lower == "mcp" || lower == "agent" || lower == "clipforge-mcp") ? "MCP" : "人"
    }
    private func ok(_ text: String) { notice = Notice(text: text, isError: false) }
    private func warn(_ prefix: String, _ error: Error) {
        notice = Notice(text: "\(prefix)：\(error.localizedDescription)", isError: true)
    }
    // MARK: - 操作
    private func authorizeOnce() {
        switch HostsAuthService.authorizeOnce() {
        case .success: notice = Notice(text: "已授权免密写入，后续开关热切换不再弹窗", isError: false)
        case .failure(let error): notice = Notice(text: error.localizedDescription, isError: true)
        }
        reload()
    }
    private func revokeAuthorization() {
        switch HostsAuthService.revokeAuthorization() {
        case .success: notice = Notice(text: "已恢复 root:wheel 644，免密写入已撤销", isError: false)
        case .failure(let error): notice = Notice(text: error.localizedDescription, isError: true)
        }
        reload()
    }
    private func flushDNS() {
        let ok = HostsAuthService.flushDNSCache()
        notice = Notice(text: ok ? "DNS 缓存已刷新" : "刷新 DNS 缓存失败", isError: !ok)
    }
    private func copyMCP() {
        notice = copyToPasteboard(HostsAuthService.mcpConfigSnippet())
            ? Notice(text: "已复制 Agent MCP Hosts 工具说明", isError: false)
            : Notice(text: "复制失败，请检查剪贴板权限", isError: true)
    }
    private func toggleProfile(_ profile: HostProfile, enabled: Bool) {
        do {
            let result = try HostsService.toggle(id: profile.id, enabled: enabled, apply: true)
            reload()
            let action = enabled ? "启用" : "停用"
            if result.applied == true {
                ok("已\(action)「\(profile.title)」并热应用")
            } else { ok("已\(action)「\(profile.title)」") }
        } catch {
            reload(); warn("切换失败", error)
        }
    }
    private func validateDraft(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { validation = nil; return }
        do {
            validation = try HostsService.validate(content: text)
        } catch {
            validation = HostsValidateResponse(
                ok: false, valid: false, errors: [error.localizedDescription], warnings: [], entryCount: 0
            )
        }
    }
    private func toggleComment() {
        draftContent = HostsAuthService.toggleCommentLines(draftContent)
        validateDraft(draftContent)
    }
    private func fetchRemote() {
        let raw = draftRemoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            notice = Notice(text: "请输入合法的 http/https 远程 URL", isError: true); return
        }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    notice = Notice(text: "拉取失败：远程地址返回非 2xx 状态", isError: true); return
                }
                guard let text = String(data: data, encoding: .utf8) else {
                    notice = Notice(text: "拉取失败：响应不是 UTF-8 文本", isError: true); return
                }
                draftContent = text; validateDraft(text)
                let lines = text.components(separatedBy: .newlines).count
                notice = Notice(text: "已拉取远程内容（\(lines) 行），保存后生效", isError: false)
            } catch {
                warn("拉取失败", error)
            }
        }
    }
    private func previewCurrent() {
        do {
            let result = try HostsService.preview()
            let suffix = result.warnings.isEmpty ? "" : " · " + result.warnings.joined(separator: "；")
            notice = Notice(text: "预览：应用后 +\(result.addedLines) / -\(result.removedLines) 行\(suffix)", isError: false)
        } catch {
            notice = Notice(text: "预览失败：\(error.localizedDescription)", isError: true)
        }
    }
    private func saveCurrent() {
        guard !draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            notice = Notice(text: "请先填写方案名称", isError: true); return
        }
        do {
            let checked = try HostsService.validate(content: draftContent)
            validation = checked
            guard checked.valid else {
                notice = Notice(text: "校验未通过，请修正后再保存", isError: true); return
            }
            let savedID = draftID
            let result = try HostsService.upsert(currentProfile(), apply: true)
            selection = .profile(savedID); reload()
            if result.applied == true {
                ok("已保存并热应用")
            } else { ok("已保存") }
        } catch {
            warn("保存失败", error)
        }
    }
    private func deleteCurrent() {
        guard case .profile(let id) = selection else { return }
        do {
            let deleted = try HostsService.delete(id: id)
            if deleted {
                selection = .system; validation = nil; reload()
                ok("方案已删除")
            } else {
                notice = Notice(text: "删除失败：核心未确认删除", isError: true)
            }
        } catch {
            warn("删除失败", error)
        }
    }
    private func rollback(_ backup: HostsBackupItem) {
        do {
            let result = try HostsService.rollback(id: backup.id)
            reload()
            notice = Notice(text: "已从快照 \(result.restoredBackupId) 恢复并刷新 DNS", isError: false)
        } catch {
            warn("回滚失败", error)
        }
    }
}
