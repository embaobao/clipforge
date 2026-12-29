import SwiftUI
import AppKit
import Foundation

/// Hosts 独立工作台视图（SwitchHosts 风格双栏）：左栏搜索 + 可折叠分组与整组开关 + 人/MCP 角标，
/// 右栏原生流畅编辑器（顶栏 44pt + 全高 NSTextView + 底栏 32pt）；状态与防抖保存逻辑见 `HostsWorkbenchModel`。
struct HostsManagerView: View {
    @StateObject private var model = HostsWorkbenchModel()

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(CFColor.hairline).frame(width: 0.5)
            detail
        }
        .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
        .overlay(alignment: .bottom) { noticeOverlay }
        .alert("新建分组", isPresented: Binding(get: { model.newGroupMode != nil }, set: { if !$0 { model.newGroupMode = nil } })) {
            TextField("分组名称", text: $model.newGroupName)
            Button("创建") { model.confirmNewGroup() }
            Button("取消", role: .cancel) { model.newGroupMode = nil }
        } message: {
            Text(model.newGroupMode == .assignDraft ? "把当前方案移入新分组并立即保存" : "新分组会创建一个空白方案，便于继续编辑")
        }
        .alert("删除方案？", isPresented: Binding(get: { model.pendingDelete != nil }, set: { if !$0 { model.pendingDelete = nil } })) {
            Button("删除", role: .destructive) { model.confirmDelete() }
            Button("取消", role: .cancel) { model.pendingDelete = nil }
        } message: { Text("将删除「\(model.pendingDelete?.title ?? "未命名方案")」并从托管区块热应用移除。") }
        .onAppear { model.onAppear() }
        .onDisappear { model.onDisappear() }
        .onReceive(NotificationCenter.default.publisher(for: .cfHostsWindowVisibilityChanged)) { note in
            model.handleVisibility((note.userInfo?["visible"] as? Bool) ?? false)
        }
    }

    // MARK: - 左栏（240pt：搜索 / 置顶系统 hosts / 折叠分组 / 授权状态）

    private var sidebar: some View {
        VStack(spacing: 0) {
            sidebarHeader
            fixedRow("系统 /etc/hosts", "只读 · 区块外内容", "gearshape.2", .system).padding(.horizontal, 6).padding(.bottom, 4)
            Rectangle().fill(CFColor.hairline).frame(height: 0.5)
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 2) { groupsList }.padding(.horizontal, 6).padding(.vertical, 6)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Rectangle().fill(CFColor.hairline).frame(height: 0.5)
            authBar
        }.frame(width: 240).background(Color(nsColor: .controlBackgroundColor))
    }

    private var sidebarHeader: some View {
        HStack(spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").font(.system(size: 10.5, weight: .medium)).foregroundStyle(CFColor.ink3)
                TextField("", text: $model.searchText, prompt: Text("搜索方案 / 域名 / 分组").foregroundColor(CFColor.ink3))
                    .textFieldStyle(.plain).font(.cfSans(11.5)).foregroundStyle(CFColor.ink)
                if !model.searchText.isEmpty {
                    Button { model.searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 10)).foregroundStyle(CFColor.ink3)
                    }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(CFColor.well))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(CFColor.hairline, lineWidth: 0.5))
            Menu {
                Button("新建方案") { model.newProfile(inGroup: model.currentGroupForNew) }
                Button("新建分组…") { model.newGroupMode = .createProfile; model.newGroupName = "" }
            } label: {
                Image(systemName: "plus").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(CFColor.ink)
                    .frame(width: 28, height: 28).background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(CFColor.well))
            }.menuStyle(.borderlessButton).fixedSize().help("新建方案或分组")
        }.padding(.horizontal, 8).padding(.vertical, 6)
    }

    @ViewBuilder
    private var groupsList: some View {
        if model.list == nil {
            Text("正在读取 hosts.json…").font(.cfSans(11)).foregroundStyle(CFColor.ink3).padding(8)
        } else if model.displayedGroups.isEmpty {
            Text(model.searchText.isEmpty ? "暂无方案，点右上角 + 新建" : "没有匹配的方案")
                .font(.cfSans(11)).foregroundStyle(CFColor.ink3).padding(8)
        } else {
            ForEach(model.displayedGroups) { section in
                groupHeader(section.summary)
                if !model.collapsedGroups.contains(section.summary.name) {
                    ForEach(section.profiles, id: \.id) { profileRow($0) }
                }
            }
        }
    }

    private func fixedRow(_ title: String, _ subtitle: String, _ symbol: String, _ target: HostsWorkbenchModel.Selection) -> some View {
        let active = model.selection == target
        return Button { model.select(target) } label: {
            HStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 10.5, weight: .medium)).foregroundStyle(CFColor.ink3).frame(width: 16)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(.cfSans(11.5, active ? .semibold : .medium)).foregroundStyle(CFColor.ink).lineLimit(1)
                    Text(subtitle).font(.cfSans(9)).foregroundStyle(CFColor.ink3).lineLimit(1)
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 7).padding(.vertical, 4).contentShape(Rectangle())
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(active ? CFColor.wellStrong : Color.clear))
        }.buttonStyle(.plain)
    }

    private func groupHeader(_ group: HostsGroupSummary) -> some View {
        let collapsed = model.collapsedGroups.contains(group.name)
        return HStack(spacing: 5) {
            Button {
                if collapsed { model.collapsedGroups.remove(group.name) } else { model.collapsedGroups.insert(group.name) }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: collapsed ? "chevron.right" : "chevron.down").font(.system(size: 8.5, weight: .bold)).foregroundStyle(CFColor.ink3).frame(width: 10)
                    Text(group.name).font(.cfSans(10.5, .semibold)).foregroundStyle(CFColor.ink2).lineLimit(1)
                    Text("\(group.enabledCount)/\(group.profileCount)").font(.cfMono(9)).foregroundStyle(CFColor.ink3)
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Toggle("", isOn: Binding(get: { group.allEnabled }, set: { model.toggleGroup(group, enabled: $0) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.mini).help(group.allEnabled ? "关闭整组并热应用" : "启用整组并热应用")
        }.padding(.horizontal, 6).padding(.top, 6).padding(.bottom, 2)
    }

    private func profileRow(_ profile: HostProfile) -> some View {
        let active = model.selection == .profile(profile.id)
        return HStack(spacing: 5) {
            Button { model.select(.profile(profile.id)) } label: {
                HStack(spacing: 5) {
                    Text(profile.title.isEmpty ? "未命名方案" : profile.title)
                        .font(.cfSans(11.5, active ? .semibold : .regular)).foregroundStyle(CFColor.ink).lineLimit(1)
                    if model.isAgentActor(profile.updatedBy) {
                        Text("MCP").font(.cfMono(8, .semibold)).foregroundStyle(CFColor.blueInk)
                            .padding(.horizontal, 3.5).padding(.vertical, 0.5).background(Capsule().fill(CFColor.blueSoft))
                    }
                    Spacer(minLength: 0)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Toggle("", isOn: Binding(get: { profile.enabled }, set: { model.toggleProfile(profile, enabled: $0) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.mini).help(profile.enabled ? "关闭并立即热应用" : "开启并立即热应用")
        }
        .padding(.horizontal, 7).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(active ? CFColor.wellStrong : Color.clear))
        .contextMenu {
            Menu("移到分组…") {
                Button("默认") { model.moveProfile(profile, toGroup: "") }
                ForEach(model.knownGroupNames, id: \.self) { name in Button(name) { model.moveProfile(profile, toGroup: name) } }
            }
            Button("复制方案") { model.duplicateProfile(profile) }
            Divider()
            Button("删除", role: .destructive) { model.pendingDelete = profile }
        }
    }

    private var authBar: some View {
        Button { model.hostsWritable ? model.revokeAuthorization() : model.authorizeOnce() } label: {
            HStack(spacing: 6) {
                Circle().fill(model.hostsWritable ? CFColor.green : CFColor.amber).frame(width: 7, height: 7)
                Text(model.hostsWritable ? "已免密授权" : "一次授权").font(.cfSans(11, .medium)).foregroundStyle(model.hostsWritable ? CFColor.ink2 : CFColor.ink)
                if model.hostsWritable { Text("点击撤销").font(.cfSans(9.5)).foregroundStyle(CFColor.ink3) }
                Spacer(minLength: 0)
            }.padding(.horizontal, 12).frame(height: 32).contentShape(Rectangle())
        }.buttonStyle(.plain)
        .help(model.hostsWritable ? "点击恢复 root:wheel 644 撤销免密写入" : "点击完成一次系统授权，后续热切换不再弹窗")
    }

    // MARK: - 右栏（顶栏 44pt + 全高编辑器 + 底栏 32pt）

    private var detail: some View {
        VStack(spacing: 0) {
            rightTopBar
            Rectangle().fill(CFColor.hairline).frame(height: 0.5)
            if model.selection.isEditor {
                HostsCodeEditor(text: contentBinding, isEditable: true, onSaveShortcut: { model.saveDraftImmediately() })
            } else {
                HostsCodeEditor(text: .constant(model.readOnlyText), isEditable: false)
            }
            Rectangle().fill(CFColor.hairline).frame(height: 0.5)
            rightFooter
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var rightTopBar: some View {
        HStack(spacing: 8) {
            if model.selection.isEditor {
                TextField("", text: titleBinding, prompt: Text("方案名称").foregroundColor(CFColor.ink3))
                    .textFieldStyle(.plain).font(.cfSans(14, .semibold)).foregroundStyle(CFColor.ink).frame(maxWidth: 200)
                groupMenu; remoteButton; Spacer(minLength: 0); badgeView(model.liveBadge)
            } else {
                Text("系统 /etc/hosts").font(.cfSans(13.5, .semibold)).foregroundStyle(CFColor.ink)
                Text("只读 · 区块外系统内容").font(.cfSans(10.5)).foregroundStyle(CFColor.ink3)
                Spacer(minLength: 0)
            }
        }.padding(.horizontal, 12).frame(height: 44)
    }

    private var groupMenu: some View {
        Menu {
            Button("默认") { model.setDraftGroup("") }
            ForEach(model.knownGroupNames, id: \.self) { name in Button(name) { model.setDraftGroup(name) } }
            Divider()
            Button("新建分组…") { model.newGroupMode = .assignDraft; model.newGroupName = "" }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "folder").font(.system(size: 10, weight: .medium))
                Text(model.draft.group.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "默认" : model.draft.group)
                    .font(.cfSans(11.5, .medium)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 7.5, weight: .semibold))
            }.foregroundStyle(CFColor.ink2).padding(.horizontal, 8).frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(CFColor.well))
        }.menuStyle(.borderlessButton).fixedSize().help("选择已有分组或新建分组")
    }

    private var remoteButton: some View {
        Button { model.showRemotePopover.toggle() } label: {
            Image(systemName: model.draft.remoteURL.isEmpty ? "link" : "link.circle.fill")
                .font(.system(size: 11, weight: .medium)).foregroundStyle(model.draft.remoteURL.isEmpty ? CFColor.ink3 : CFColor.blue)
                .frame(width: 24, height: 24).background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(CFColor.well))
        }.buttonStyle(.plain).help("远程 URL 拉取方案内容")
        .popover(isPresented: $model.showRemotePopover, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Text("远程 URL").font(.cfSans(11.5, .semibold)).foregroundStyle(CFColor.ink)
                TextField("", text: remoteURLBinding, prompt: Text("https://example.com/hosts.txt").foregroundColor(CFColor.ink3))
                    .textFieldStyle(.plain).font(.cfSans(11.5)).foregroundStyle(CFColor.ink)
                    .padding(.horizontal, 8).frame(width: 260, height: 28)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(CFColor.well))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(CFColor.hairline, lineWidth: 0.5))
                HStack {
                    Spacer()
                    CFButton(model.busy ? "拉取中…" : "拉取更新", kind: .blue, height: 26) { model.fetchRemote() }
                        .disabled(model.busy || model.draft.remoteURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }.padding(12)
        }
    }

    private var rightFooter: some View {
        let status = model.footerStatus
        return HStack(spacing: 8) {
            Text("有效条目 \(model.entryCount)").font(.cfMono(10)).foregroundStyle(CFColor.ink2).lineLimit(1)
            if let hint = status.hint { Text(hint).font(.cfSans(10.5)).foregroundStyle(status.color).lineLimit(1).truncationMode(.tail) }
            Spacer(minLength: 4)
            backupsMenu
            CFButton("刷新 DNS", kind: .ghost, height: 22) { model.flushDNS() }
            CFButton("复制 MCP", kind: .ghost, height: 22) { model.copyMCP() }
        }.padding(.horizontal, 10).frame(height: 32).background(CFColor.elevated)
    }

    private var backupsMenu: some View {
        Menu {
            if model.backups.isEmpty { Button("暂无备份") {}.disabled(true) }
            else { ForEach(model.backups) { backup in Button("\(backup.createdAt) · \(backup.lines) 行") { model.rollback(backup) } } }
        } label: {
            Text("历史回滚 ▾").font(.cfSans(10.5, .medium)).foregroundStyle(CFColor.ink2).padding(.horizontal, 6).frame(height: 22)
        }.menuStyle(.borderlessButton).fixedSize().help("从自动快照一键恢复 /etc/hosts")
    }

    private func badgeView(_ badge: HostsWorkbenchModel.StatusBadge) -> some View {
        let style = badge.style
        return HStack(spacing: 5) { Circle().fill(style.color).frame(width: 6, height: 6); Text(style.title).font(.cfSans(10.5, .medium)) }
            .foregroundStyle(style.color).padding(.horizontal, 8).frame(height: 24).background(Capsule(style: .continuous).fill(style.bg))
    }

    @ViewBuilder
    private var noticeOverlay: some View {
        if let notice = model.notice {
            HStack(spacing: 6) {
                Image(systemName: notice.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill").font(.system(size: 10, weight: .semibold))
                Text(notice.text).font(.cfSans(11, .medium)).lineLimit(2)
            }.foregroundStyle(notice.isError ? CFColor.red : CFColor.green).padding(.horizontal, 12).padding(.vertical, 6.5)
                .background(Capsule(style: .continuous).fill(CFColor.elevated).shadow(color: CFColor.shadowWinAmbient, radius: 10, x: 0, y: 4))
                .overlay(Capsule(style: .continuous).strokeBorder(CFColor.hairline, lineWidth: 0.5)).padding(.bottom, 42).transition(.opacity)
        }
    }

    // MARK: - 双向绑定（仅用户编辑时触发 markEdited 防抖保存）

    private var titleBinding: Binding<String> {
        Binding(get: { model.draft.title }, set: { model.draft.title = $0; model.markEdited() })
    }
    private var contentBinding: Binding<String> {
        Binding(get: { model.draft.content }, set: { model.draft.content = $0; model.markEdited() })
    }
    private var remoteURLBinding: Binding<String> {
        Binding(get: { model.draft.remoteURL }, set: { model.draft.remoteURL = $0; model.markEdited() })
    }
}
