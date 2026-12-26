import AppKit
import SwiftUI

/// 可复用的辅助功能授权引导块（同时用于 Onboarding 引导窗与设置页「权限中心」）：
/// 提供「自动请求并添加」（触发 `AXIsProcessTrustedWithOptions` 让系统把 ClipForge 自动列入清单）、
/// 可拖拽 App 图标、「在 Finder 中显示」与「复制路径」（点 `+` 后 `⌘⇧G` 粘贴）。
struct AccessibilityGrantView: View {
    let trusted: Bool
    let onRefresh: () -> Void
    let onNotify: (String) -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(spacing: 5) {
                if let icon = AppAssets.appIcon() {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 44, height: 44)
                        .onDrag {
                            NSItemProvider(object: Bundle.main.bundleURL as NSURL)
                        }
                        .help("按住拖到系统设置「辅助功能」列表中")
                }
                Text("拖我进列表")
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
                HStack(spacing: 6) {
                    CFButton(trusted ? "重新检查" : "请求并自动添加", kind: trusted ? .standard : .primary, height: 26) {
                        if trusted {
                            onRefresh()
                        } else {
                            let ok = AccessibilityPermission.requestAndOpenSettings()
                            onRefresh()
                            if !ok {
                                onNotify("已向系统请求添加 ClipForge；若列表未出现，点「在 Finder 中显示」拖入或点「+」粘贴路径")
                            }
                        }
                    }
                    if !trusted {
                        CFButton("打开设置", height: 26) {
                            AccessibilityPermission.openSettingsPane()
                        }
                    }
                }
                HStack(spacing: 6) {
                    CFButton("在 Finder 中显示", height: 24) {
                        AccessibilityPermission.revealAppInFinder()
                    }
                    CFButton("复制路径", kind: .ghost, height: 24) {
                        let path = AccessibilityPermission.copyAppPath()
                        onNotify("已复制 \(path) · 点系统设置「+」后按 ⌘⇧G 粘贴")
                    }
                    if !trusted {
                        CFButton("重新检查", kind: .ghost, height: 24) {
                            onRefresh()
                        }
                    }
                }
                if !trusted {
                    Text("路径：\(Bundle.main.bundleURL.path)")
                        .font(.cfMono(9.5))
                        .foregroundStyle(CFColor.ink3)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
        }
    }
}
