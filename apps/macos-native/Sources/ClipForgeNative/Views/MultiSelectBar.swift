import SwiftUI

/// 多选操作条：主面板底栏上方浮出极简条（已选数量 · 拼接复制 ▾ · 收藏 · 删除 · 取消），不遮挡搜索栏。
struct MultiSelectBar: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: 7) {
            Text("已选 \(model.selectedClipIDs.count) 条")
                .font(.cfSans(11, .semibold))
                .foregroundStyle(CFColor.blueInk)
                .lineLimit(1)
            Spacer(minLength: 4)
            mergeMenu
            barButton(title: "收藏", help: "批量收藏所选条目") {
                model.batchFavoriteSelected()
            }
            barButton(title: "删除", help: "删除所选条目（收藏自动跳过并提示）", tint: CFColor.red) {
                model.batchDeleteSelected()
            }
            barButton(title: "取消", help: "退出多选 Esc") {
                model.clearSelection()
            }
        }
        .padding(.horizontal, 11)
        .frame(height: 34)
        .background {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(CFColor.elevated)
                .shadow(color: CFColor.shadowSoft, radius: 6, x: 0, y: 2)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(CFColor.blue.opacity(0.22), lineWidth: 0.6)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
    }

    /// 「拼接复制 ▾」菜单：按分隔符即时拼接并复制。
    private var mergeMenu: some View {
        Menu {
            ForEach(MergeSeparator.allCases) { separator in
                Button("拼接复制（\(separator.title)）") {
                    model.mergeSelectedAndCopy(separator: separator)
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text("拼接复制")
                    .font(.cfSans(11, .medium))
                Image(systemName: "chevron.down")
                    .font(.system(size: 7.5, weight: .semibold))
            }
            .foregroundStyle(CFColor.ink)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background {
                Capsule(style: .continuous).fill(CFColor.well)
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("按分隔符拼接所选条目并复制")
    }

    private func barButton(title: String, help: String, tint: Color = CFColor.ink2, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.cfSans(11, .medium))
                .foregroundStyle(tint)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background {
                    Capsule(style: .continuous).fill(CFColor.well)
                }
        }
        .buttonStyle(PressScaleStyle(scale: 0.95))
        .help(help)
    }
}
