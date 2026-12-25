import SwiftUI
import AppKit
import Combine
import ApplicationServices

/// 统一权限与入门引导窗：品牌图标 + 每秒刷新的权限红绿灯 + 辅助功能双轨引导（拖拽 App 图标 / 深链）。
struct OnboardingView: View {
    @EnvironmentObject private var model: AppModel
    let onClose: () -> Void
    @State private var accessibilityTrusted = AXIsProcessTrusted()
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        GlassWindowShell(blurRadius: model.blurPx) {
            VStack(spacing: 0) {
                header
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 12) {
                        accessibilityCard
                        remindersCard
                        localAICard
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                }
                footer
            }
        }
        .onAppear { refresh() }
        .onReceive(timer) { _ in refresh() }
    }

    private var header: some View {
        VStack(spacing: 8) {
            if let icon = AppAssets.appIcon() {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 64, height: 64)
            }
            Text("欢迎使用 ClipForge")
                .font(.cfSans(20, .semibold))
                .tracking(-0.4)
                .foregroundStyle(CFColor.ink)
            Text("三步完成权限与本机 AI 配置，随时可按 Esc 或 ⌘W 关闭。")
                .font(.cfSans(12))
                .foregroundStyle(CFColor.ink2)
        }
        .padding(.top, 22)
        .padding(.bottom, 8)
    }

    private var accessibilityCard: some View {
        PreferenceGroupCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    DotIndicator(ok: accessibilityTrusted)
                    Text("辅助功能（自动回贴）")
                        .font(.cfSans(13, .medium))
                        .foregroundStyle(CFColor.ink)
                    Spacer(minLength: 6)
                    StatusPill(
                        text: accessibilityTrusted ? "已授权" : "待授权",
                        fg: accessibilityTrusted ? CFColor.green : CFColor.amber,
                        bg: accessibilityTrusted ? CFColor.greenSoft : CFColor.amberSoft
                    )
                }
                Text("授权后可按 ↵ 自动粘贴回原应用；未授权仍可复制到剪贴板。")
                    .font(.cfSans(11.2))
                    .foregroundStyle(CFColor.ink2)
                HStack(alignment: .center, spacing: 12) {
                    VStack(spacing: 5) {
                        if let icon = AppAssets.appIcon() {
                            Image(nsImage: icon)
                                .resizable()
                                .frame(width: 44, height: 44)
                                .onDrag { NSItemProvider(object: Bundle.main.bundleURL as NSURL) }
                                .help("拖到系统设置「辅助功能」列表中")
                        }
                        Text("拖我到「辅助功能」列表")
                            .font(.cfSans(9.5, .medium))
                            .foregroundStyle(CFColor.ink2)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(CFColor.well)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        CFButton("在 Finder 中显示", height: 26) {
                            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                        }
                        CFButton("打开系统设置", kind: .primary, height: 26) {
                            openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
                        }
                        CFButton("重新检查", kind: .ghost, height: 24) {
                            accessibilityTrusted = AXIsProcessTrusted()
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(.vertical, 12)
        }
    }

    private var remindersCard: some View {
        PreferenceGroupCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    DotIndicator(ok: model.reminders.isAuthorized)
                    Text("提醒事项（EventKit）")
                        .font(.cfSans(13, .medium))
                        .foregroundStyle(CFColor.ink)
                    Spacer(minLength: 6)
                    StatusPill(
                        text: remindersBadge.text,
                        fg: remindersBadge.fg,
                        bg: remindersBadge.bg
                    )
                }
                Text("Todo 双向同步到 iCloud「ClipForge」专属列表 · 当前：\(model.reminders.statusText)")
                    .font(.cfSans(11.2))
                    .foregroundStyle(CFColor.ink2)
                HStack(spacing: 6) {
                    CFButton(remindersButtonTitle, kind: .primary, height: 26) { handleRemindersAction() }
                    Spacer(minLength: 0)
                }
            }
            .padding(.vertical, 12)
        }
    }

    private var localAICard: some View {
        PreferenceGroupCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    SectionLabel("本机 AI 与 OCR")
                    Spacer(minLength: 0)
                    StatusPill(
                        text: model.isProbingLocalCapabilities ? "探测中…" : "实时状态",
                        fg: CFColor.blueInk,
                        bg: CFColor.blueSoft
                    )
                }
                LocalCapabilityStatusView()
                Text("自动优先调用本机在线小模型（Ollama / LM Studio / Magpie）；未运行时降级到配置网关或 omp / pi。")
                    .font(.cfSans(11))
                    .foregroundStyle(CFColor.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 12)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text("首次启动仅温和提示一次 · 可在菜单栏「权限与入门引导…」重新打开")
                .font(.cfSans(10.5))
                .foregroundStyle(CFColor.ink3)
                .lineLimit(1)
            Spacer(minLength: 0)
            CFButton("开始使用", kind: .primary, height: 30) { onClose() }
        }
        .padding(.horizontal, 20)
        .frame(height: 50)
        .background(LinearGradient(colors: [CFColor.well, Color.clear], startPoint: .bottom, endPoint: .top))
    }

    private var remindersBadge: (text: String, fg: Color, bg: Color) {
        if model.reminders.isAuthorized { return ("已授权", CFColor.green, CFColor.greenSoft) }
        if model.reminders.isDeniedOrRestricted { return ("已拒绝", CFColor.red, CFColor.redSoft) }
        return ("待授权", CFColor.amber, CFColor.amberSoft)
    }

    private var remindersButtonTitle: String {
        if model.reminders.isAuthorized { return "重新检查" }
        if model.reminders.isDeniedOrRestricted { return "打开系统设置" }
        return "申请提醒事项权限"
    }

    private func handleRemindersAction() {
        if model.reminders.isAuthorized {
            model.refreshRemindersStatus()
        } else if model.reminders.isDeniedOrRestricted {
            openSystemSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders")
        } else {
            model.requestRemindersAccess()
        }
    }

    private func refresh() {
        accessibilityTrusted = AXIsProcessTrusted()
        model.reminders.refreshStatus()
        if !model.isProbingLocalCapabilities { model.refreshLocalCapabilities() }
    }

    private func openSystemSettings(_ path: String) {
        guard let url = URL(string: path) else { return }
        _ = NSWorkspace.shared.open(url)
    }
}
