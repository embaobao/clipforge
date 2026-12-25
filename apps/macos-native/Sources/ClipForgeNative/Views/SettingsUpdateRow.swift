import SwiftUI
import AppKit

/// 「通用与热键」底部版本与更新行：显示当前版本、手动检查 GitHub Releases、打开 Release 页；绝不自动下载或覆盖。
struct SettingsUpdateRow: View {
    @EnvironmentObject private var model: AppModel
    @State private var checking = false
    @State private var statusText: String?
    @State private var availableURL: URL?

    var body: some View {
        PreferenceGroupCard {
            PreferenceRow(title: "版本与更新", subtitle: subtitle) {
                HStack(spacing: 5) {
                    if let availableURL {
                        CFButton("前往更新", kind: .blue, height: 25) {
                            NSWorkspace.shared.open(availableURL)
                        }
                    }
                    CFButton(checking ? "检查中…" : "检查更新", height: 25) {
                        Task { await check() }
                    }
                    .disabled(checking)
                    .opacity(checking ? 0.6 : 1)
                    CFButton("打开 Release 页", kind: .ghost, height: 25) {
                        if let url = UpdateChecker.releasePageURL { NSWorkspace.shared.open(url) }
                    }
                }
            }
        }
    }

    /// 当前版本与最近一次检查结果组成的一行克制说明。
    private var subtitle: String {
        if let statusText {
            return "当前版本 \(UpdateChecker.currentVersion) · \(statusText)"
        }
        return "当前版本 \(UpdateChecker.currentVersion) · 仅检查 GitHub Releases，不自动下载或覆盖"
    }

    /// 手动触发检查（可走配置代理）；成功后给出明确状态与前往更新入口。
    @MainActor
    private func check() async {
        guard !checking else { return }
        checking = true
        statusText = "正在检查…"
        availableURL = nil
        let result = await UpdateChecker.check(proxyURL: model.appConfig?.proxyUrl)
        checking = false
        switch result {
        case .upToDate(let current):
            statusText = "已是最新版本（\(current)）"
        case .updateAvailable(let version, let url):
            statusText = "发现新版本 \(version)"
            availableURL = url
            model.showToast("发现新版本 \(version)")
        case .unavailable(let reason):
            statusText = "检查失败：\(reason)"
        }
    }
}
