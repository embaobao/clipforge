import SwiftUI
import AppKit
import Foundation

/// 「Hosts 管理」设置页：只保留清爽授权 / 状态卡片与一键打开独立工作台，彻底移除嵌套滚动编辑器。
/// 全部数据经 `HostsService` 走单源 C ABI，与独立 Hosts 窗口及外部 Agent `clipforge-mcp` 共用 hosts.json 与备份。
struct SettingsHostsSection: View {
    @Environment(\.cfCopyToPasteboard) private var copyToPasteboard
    @State private var hostsWritable = false
    @State private var hostsOwner = "root"
    @State private var groupCount = 0
    @State private var profileCount = 0
    @State private var enabledCount = 0
    @State private var message = ""
    @State private var messageIsError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            SettingsTitleBlock(
                title: "Hosts 管理",
                subtitle: "Hosts 已升级为独立 SwitchHosts 级工作台：分组整组开关、改完即生效、菜单栏快捷切换，与 Agent 共用同一份 hosts.json。"
            )
            PreferenceGroupCard {
                PreferenceRow(
                    title: hostsWritable ? "已免密授权" : "需一次授权",
                    subtitle: hostsWritable ? "属主 \(hostsOwner)，后续热切换不再弹窗" : "点击一次授权，把 /etc/hosts 改为当前用户可写",
                    showsDot: true, dotOk: hostsWritable
                ) {
                    CFButton(hostsWritable ? "撤销授权" : "一次授权", height: 26) {
                        hostsWritable ? revokeAuthorization() : authorizeOnce()
                    }
                }
                RowDivider()
                PreferenceRow(
                    title: "独立 Hosts 工作台",
                    subtitle: "\(groupCount) 个分组 · \(profileCount) 个方案（\(enabledCount) 启用）"
                ) {
                    HStack(spacing: 6) {
                        CFButton("刷新 DNS", height: 26) { flushDNS() }
                        CFButton("打开 Hosts 管理窗口", kind: .blue, height: 26) { openWindow() }
                    }
                }
                RowDivider()
                PreferenceRow(
                    title: "Agent 共管（MCP）",
                    subtitle: "clipforge.hosts.* 共 7 个工具（list / upsert / toggle / apply / delete / backups / rollback），与本窗口共用同一份 hosts.json 与自动备份。"
                ) {
                    CFButton("复制 MCP 配置", height: 26) { copyMCP() }
                }
            }
            if !message.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: messageIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 10, weight: .semibold))
                    Text(message).font(.cfSans(11)).lineLimit(2)
                    Spacer(minLength: 0)
                }.foregroundStyle(messageIsError ? CFColor.red : CFColor.green)
            }
            Text("系统 /etc/hosts 仅通过 # --- ClipForge Hosts START/END --- 托管区块改动，写入前自动备份并刷新 DNS。")
                .font(.cfSans(10.5)).foregroundStyle(CFColor.ink3).frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { reload() }
        .onReceive(NotificationCenter.default.publisher(for: .cfHostsDidChange)) { _ in reload() }
    }

    // MARK: - 状态与操作

    private func reload() {
        let auth = HostsAuthService.currentOwnerAndWritable()
        hostsOwner = auth.owner
        hostsWritable = auth.writable
        if let response = try? HostsService.list() {
            profileCount = response.profiles.count
            enabledCount = response.profiles.filter(\.enabled).count
            groupCount = response.groups?.count ?? Set(response.profiles.map(\.effectiveGroupName)).count
        }
    }

    private func notify(_ text: String, error: Bool = false) {
        message = text
        messageIsError = error
    }

    private func openWindow() {
        if let delegate = NSApp.delegate as? AppDelegate { delegate.showHosts() }
        else { HostsWindowController.shared.show() }
    }

    private func authorizeOnce() {
        switch HostsAuthService.authorizeOnce() {
        case .success:
            reload()
            if hostsWritable {
                _ = try? HostsService.apply()
                reload()
                notify("已授权免密写入并热应用当前启用方案")
            } else {
                notify("授权完成但 /etc/hosts 仍不可写，请检查系统安全策略", error: true)
            }
        case .failure(let error):
            notify(error.localizedDescription, error: true)
        }
    }

    private func revokeAuthorization() {
        switch HostsAuthService.revokeAuthorization() {
        case .success:
            reload()
            notify("已恢复 root:wheel 644，免密写入已撤销")
        case .failure(let error):
            notify(error.localizedDescription, error: true)
        }
    }

    private func flushDNS() {
        let ok = HostsAuthService.flushDNSCache()
        notify(ok ? "DNS 缓存已刷新" : "刷新 DNS 缓存失败", error: !ok)
    }

    private func copyMCP() {
        let ok = copyToPasteboard(HostsAuthService.mcpConfigSnippet())
        notify(ok ? "已复制 Agent MCP Hosts 配置说明" : "复制失败，请检查剪贴板权限", error: !ok)
    }
}
