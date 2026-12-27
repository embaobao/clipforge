import SwiftUI
import AppKit

/// 「通用与热键」底部版本与更新行：支持静态清单检查、下载进度、SHA-256 与签名校验、废纸篓回滚安装重启；
/// 零第三方依赖，且默认需用户主动点击才下载或替换，绝不静默覆盖当前应用。
struct SettingsUpdateRow: View {
    @EnvironmentObject private var model: AppModel
    @State private var checking = false
    @State private var statusText: String?
    @State private var availableRelease: UpdateRelease?
    @State private var stage: AutoUpdateStage = .idle
    @State private var activeTask: Task<Void, Never>?

    var body: some View {
        PreferenceGroupCard {
            VStack(alignment: .leading, spacing: 8) {
                PreferenceRow(title: "版本与更新", subtitle: subtitle) {
                    controls
                }
                if case .downloading(let progress, let received, let total) = stage {
                    VStack(alignment: .leading, spacing: 3) {
                        if let total, total > 0 {
                            ProgressView(value: progress)
                                .progressViewStyle(.linear)
                        } else {
                            ProgressView()
                                .progressViewStyle(.linear)
                        }
                        Text(downloadCaption(received: received, total: total))
                            .font(.cfSans(10.5))
                            .foregroundStyle(CFColor.ink3)
                    }
                    .padding(.bottom, 2)
                }
                if let notes = releaseNotesPreview {
                    Text(notes)
                        .font(.cfSans(10.5))
                        .foregroundStyle(CFColor.ink3)
                        .lineLimit(2)
                        .padding(.bottom, 2)
                }
            }
        }
    }

    @ViewBuilder
    private var controls: some View {
        HStack(spacing: 5) {
            switch stage {
            case .downloading, .verifying, .extracting:
                CFButton("取消", height: 25) {
                    cancelActiveUpdate()
                }
            case .readyToInstall(let stagedAppURL, _, let targetAppURL):
                CFButton("安装并重启", kind: .blue, height: 25) {
                    installReadyUpdate(stagedAppURL: stagedAppURL, targetAppURL: targetAppURL)
                }
                CFButton("取消", kind: .ghost, height: 25) {
                    try? FileManager.default.removeItem(at: stagedAppURL.deletingLastPathComponent().deletingLastPathComponent())
                    stage = .idle
                }
            case .installing:
                CFButton("正在重启…", height: 25) {}
                    .disabled(true)
                    .opacity(0.6)
            case .failed:
                if availableRelease?.preferredZipAsset() != nil {
                    CFButton("重试", kind: .blue, height: 25) {
                        startDownload()
                    }
                }
                CFButton("检查更新", height: 25) {
                    Task { await check() }
                }
                .disabled(checking)
            case .idle:
                if let release = availableRelease {
                    if release.preferredZipAsset() != nil {
                        CFButton("下载并更新", kind: .blue, height: 25) {
                            startDownload()
                        }
                    } else {
                        CFButton("前往下载", kind: .blue, height: 25) {
                            NSWorkspace.shared.open(release.releaseURL)
                        }
                    }
                }
                CFButton(checking ? "检查中…" : "检查更新", height: 25) {
                    Task { await check() }
                }
                .disabled(checking)
                .opacity(checking ? 0.6 : 1)
                CFButton("打开 Release 页", kind: .ghost, height: 25) {
                    let target = availableRelease?.releaseURL ?? UpdateChecker.releasePageURL
                    if let target { NSWorkspace.shared.open(target) }
                }
            }
        }
    }

    private var subtitle: String {
        switch stage {
        case .downloading(_, let received, let total):
            return "当前版本 \(UpdateChecker.currentVersion) · 正在下载 \(downloadCaption(received: received, total: total))"
        case .verifying:
            return "当前版本 \(UpdateChecker.currentVersion) · 正在校验 SHA-256 与代码签名…"
        case .extracting:
            return "当前版本 \(UpdateChecker.currentVersion) · 正在解压更新包…"
        case .readyToInstall(_, let version, _):
            return "新版本 \(version) 已通过校验，安装时旧版会移至废纸篓以便回滚"
        case .installing:
            return "正在替换应用并重新启动…"
        case .failed(let reason):
            return "更新失败：\(reason)"
        case .idle:
            if let statusText {
                return "当前版本 \(UpdateChecker.currentVersion) · \(statusText)"
            }
            return "当前版本 \(UpdateChecker.currentVersion) · 优先读静态清单（免 API 限流），更新前强制校验 SHA-256 与签名"
        }
    }

    private var releaseNotesPreview: String? {
        guard let release = availableRelease,
              let raw = release.notes?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        return raw.replacingOccurrences(of: "\n", with: " · ")
    }

    private func downloadCaption(received: Int64, total: Int64?) -> String {
        let got = AutoUpdater.formatBytes(received)
        if let total, total > 0 {
            return "\(got) / \(AutoUpdater.formatBytes(total))"
        }
        return got
    }

    @MainActor
    private func check() async {
        guard !checking else { return }
        checking = true
        stage = .idle
        statusText = "正在检查…"
        availableRelease = nil
        let result = await UpdateChecker.checkRelease(proxyURL: model.appConfig?.proxyUrl)
        checking = false
        switch result {
        case .upToDate(let current):
            statusText = "已是最新版本（\(current)）"
        case .updateAvailable(let release):
            availableRelease = release
            if let asset = release.preferredZipAsset(), let size = asset.size {
                statusText = "发现新版本 \(release.version)（\(AutoUpdater.formatBytes(size))）"
            } else {
                statusText = "发现新版本 \(release.version)"
            }
            model.showToast("发现新版本 \(release.version)")
        case .unavailable(let reason):
            statusText = "检查失败：\(reason)"
        }
    }

    @MainActor
    private func startDownload() {
        guard let release = availableRelease else { return }
        activeTask?.cancel()
        stage = .downloading(progress: 0, received: 0, total: release.preferredZipAsset()?.size)
        let proxyURL = model.appConfig?.proxyUrl
        activeTask = Task { @MainActor in
            do {
                _ = try await AutoUpdater.downloadAndPrepare(
                    release: release,
                    proxyURL: proxyURL,
                    onStage: { newStage in
                        stage = newStage
                    }
                )
            } catch AutoUpdateError.cancelled {
                stage = .idle
                statusText = "已取消下载"
            } catch {
                stage = .failed(reason: error.localizedDescription)
            }
            activeTask = nil
        }
    }

    @MainActor
    private func cancelActiveUpdate() {
        activeTask?.cancel()
        activeTask = nil
        stage = .idle
        statusText = "已取消更新"
    }

    @MainActor
    private func installReadyUpdate(stagedAppURL: URL, targetAppURL: URL) {
        stage = .installing
        do {
            try AutoUpdater.launchInstallerAndTerminate(
                stagedAppURL: stagedAppURL,
                targetAppURL: targetAppURL
            )
        } catch {
            stage = .failed(reason: error.localizedDescription)
        }
    }
}
