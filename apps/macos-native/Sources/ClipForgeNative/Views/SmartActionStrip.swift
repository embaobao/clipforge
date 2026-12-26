import SwiftUI

/// 主面板顶部内容感知智能快捷按钮组：紧凑单行胶囊 + ⌥1–⌥4 超短快捷键 + 密钥脱敏预览。
struct SmartActionStrip: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let clip = model.currentClip {
                let kind = model.smartKind(for: clip)
                let actions = model.smartActions(for: clip)
                if !actions.isEmpty {
                    strip(clip: clip, kind: kind, actions: actions)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 6)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
        .animation(reduceMotion ? nil : DesignTokens.easeSnappy, value: model.selectedClipID)
        .animation(reduceMotion ? nil : DesignTokens.easeSnappy, value: model.smartActionsConfig)
    }

    private func strip(clip: ClipItem, kind: SmartContentKind, actions: [SmartActionKind]) -> some View {
        HStack(spacing: 5) {
            if kind == .secretToken, let preview = model.smartSecretPreview(for: clip) {
                secretPreview(preview)
            }
            ForEach(Array(actions.prefix(SmartActionsConfig.maxButtonsPerKind).enumerated()), id: \.element) { index, action in
                actionButton(action, kind: kind, shortcut: index + 1, clip: clip)
            }
            // 「打开」：链接条目主按钮「在浏览器打开 ⌘O」；文件 / 文件夹仅保留下拉（Finder / VS Code / Cursor / iTerm2 / Terminal）
            if let subject = OpenTargets.subject(for: clip) {
                OpenWithControl(subject: subject, showsPrimary: subject.scope == .url, height: 25)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 7)
        .frame(height: 34)
        .background {
            RoundedRectangle(cornerRadius: 11, style: .continuous).fill(CFColor.well.opacity(0.72))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(CFColor.hairline, lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .contextMenu { OpenWithMenuItems(clip: clip) }
    }

    /// Token 条目的琥珀脱敏提示：只展示首尾保留的预览，绝不展示原始密钥。
    private func secretPreview(_ preview: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 9, weight: .semibold))
            Text(preview)
                .font(.cfMono(9.5, .semibold))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 110, alignment: .leading)
        }
        .foregroundStyle(CFColor.amber)
        .padding(.horizontal, 7)
        .frame(height: 24)
        .background(Capsule(style: .continuous).fill(CFColor.amberSoft))
        .help("已前后脱敏预览：\(preview)")
    }

    private func actionButton(
        _ action: SmartActionKind,
        kind: SmartContentKind,
        shortcut: Int,
        clip: ClipItem
    ) -> some View {
        let style = tint(for: action)
        return Button {
            withAnimation(reduceMotion ? nil : DesignTokens.ease) {
                model.performSmartAction(action, clip: clip)
            }
        } label: {
            HStack(spacing: 3) {
                Text("⌥\(shortcut)")
                    .font(.cfMono(8.5, .semibold))
                    .foregroundStyle(CFColor.ink3)
                Text(action.title(for: kind))
                    .font(.cfSans(10.5, .semibold))
                    .foregroundStyle(style.fg)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .frame(height: 25)
            .background(Capsule(style: .continuous).fill(style.bg))
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(style.fg.opacity(0.14), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(PressScaleStyle(scale: 0.95))
        .help("\(action.title(for: kind))（⌥\(shortcut)）")
    }

    private func tint(for action: SmartActionKind) -> (fg: Color, bg: Color) {
        switch action {
        case .redactCopy:
            return (CFColor.amber, CFColor.amberSoft)
        case .delete:
            return (CFColor.red, CFColor.redSoft)
        case .diagnose, .explainCode, .translateExplain, .translate, .polish, .summarize, .extractTodos:
            return (CFColor.blueInk, CFColor.blueSoft)
        default:
            return (CFColor.ink2, CFColor.wellStrong.opacity(0.85))
        }
    }
}
