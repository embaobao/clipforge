import SwiftUI

/// 设置页折叠项「智能快捷按钮配置」：开关顶部智能条，并按内容类别勾选最多 4 个高频按钮。
struct SettingsSmartActionsSection: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false

    var body: some View {
        PreferenceGroupCard {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Button {
                        withAnimation(reduceMotion ? nil : DesignTokens.ease) { expanded.toggle() }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(CFColor.ink3)
                            Text("智能快捷按钮配置")
                                .font(.cfSans(12.5, .semibold))
                                .foregroundStyle(CFColor.ink)
                            Text("顶部内容感知快捷条 · ⌥1–⌥4")
                                .font(.cfSans(10.5))
                                .foregroundStyle(CFColor.ink3)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(NoChromeButtonStyle())
                    Spacer(minLength: 8)
                    TogglePill(isOn: Binding(
                        get: { model.smartActionsConfig.isEnabled },
                        set: { model.setSmartActionsEnabled($0) }
                    ))
                    .help(model.smartActionsConfig.isEnabled ? "顶部智能快捷条已开启" : "顶部智能快捷条已关闭")
                }
                .padding(.vertical, 10)

                if expanded {
                    RowDivider()
                    VStack(alignment: .leading, spacing: 11) {
                        HStack(spacing: 8) {
                            Text("每类最多 4 个按钮，顺序对应 ⌥1–⌥4；脱敏与标签 / 分组均实时生效。")
                                .font(.cfSans(10.5))
                                .foregroundStyle(CFColor.ink3)
                            Spacer(minLength: 8)
                            CFButton("恢复默认", height: 22, action: model.resetSmartActions)
                        }
                        ForEach(SmartContentKind.allCases) { kind in
                            kindRow(kind)
                        }
                    }
                    .padding(.vertical, 10)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
    }

    private func kindRow(_ kind: SmartContentKind) -> some View {
        let enabled = model.smartActionsConfig.enabledActions(for: kind)
        return VStack(alignment: .leading, spacing: 5) {
            Text(kind.title)
                .font(.cfMono(9.5, .semibold))
                .foregroundStyle(CFColor.ink3)
            HStack(spacing: 6) {
                ForEach(SmartActionsConfig.allActions(for: kind)) { action in
                    actionChip(action, kind: kind, isOn: enabled.contains(action))
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func actionChip(_ action: SmartActionKind, kind: SmartContentKind, isOn: Bool) -> some View {
        Button {
            _ = model.toggleSmartAction(action, for: kind)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 9.5, weight: .semibold))
                Text(action.title(for: kind))
                    .font(.cfSans(10.5, isOn ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(isOn ? CFColor.blueInk : CFColor.ink2)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(Capsule(style: .continuous).fill(isOn ? CFColor.blueSoft : CFColor.well))
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(isOn ? CFColor.blue.opacity(0.18) : CFColor.hairline, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
        }
        .buttonStyle(PressScaleStyle(scale: 0.95))
        .help(isOn ? "已启用，点击停用" : "点击启用（每类最多 4 个）")
    }
}
